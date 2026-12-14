
#include "ansi/w65c02.h"
#include "comm.h"
#include "state.h"
#include <cassert>
#include <cstdio>
#include "nand.h"
#include "cpu.h"
#include "flash_overlay.h"
uint8_t & Peek16(uint16_t addr);
extern uint8_t* memmap[8];
extern WqxRom nc2k_rom;
extern nc2k_states_t nc2k_states;
static uint8_t* ram_buff = nc2k_states.ram;
static uint8_t* ram_io = nc2k_states.ram_io;

static deque<uint8_t> nand_cmd;
static deque<uint8_t> nand_addr;
static deque<uint8_t> nand_data;

static int nand_read_cnt=0;
static char nand[65536*2][528];

char nand_magic[11];

void read_nand0_file(){
    memset(nand,0xff, 64*528);
    char *p0= &nand[0][0];
    FILE *f = fopen(nc2k_rom.nand0Path.c_str(), "rb");
    if(f==0) {
        /* nand0 是模拟器合成区，不是用户 dump 的必需部分（Boxes 中可选导入）。
         * 缺失时保留上面已 memset 的全 FF 64 页，行为等同于提供一份全 FF 的
         * nand0；read_nand_file() 随后会补写 "ggv nc3000" 签名。
         * 上游 CLI 在这里 exit(-1)，嵌入 App 会变成直接闪退，故改为正常返回。 */
        printf("nand0 %s not found; synthesize 64 all-FF pages\n",
               nc2k_rom.nand0Path.c_str());
    } else {
        fseek(f, 0, SEEK_END);
        long long fsize = ftell(f);
        fseek(f, 0, SEEK_SET);  /* same as rewind(f); */
        printf("<nand0_file_size=%lld>\n",fsize);
        /* ftell() returns -1 on failure; passing it to fread() as a size_t
         * would request an enormous read and corrupt memory.  Treat that as
         * an empty dump: the all-FF pages above are already initialized. */
        if (fsize < 0) {
            printf("%s size lookup failed; keep synthesized all-FF pages\n",
                   nc2k_rom.nand0Path.c_str());
            fsize = 0;
        }
        if (fsize > 64*528) {
            /* 用户可能把 .nand 误选进可选的 nand0 槽；直接 fread 会覆盖
             * 后面的 NAND 数据区，Release 下 assert 被禁用时更危险。 */
            printf("%s expected_size=%d, actual_size=%lld; ignore tailing bytes\n",
                   nc2k_rom.nand0Path.c_str(), 64*528, fsize);
            fsize = 64*528;
        }
        if (fsize > 0) fread(p0, (size_t)fsize, 1, f);
        fclose(f);
    }
    for(int i=0;i<sizeof(nand_magic)-1;i++){
        nand_magic[i]=p0[0x200+0x10+i];
    }
    nand_magic[sizeof(nand_magic)-1]=0;
    printf("nand magic: %s\n",nand_magic);
}

void read_nand_file(){
    char *p0= &nand[64][0];
    memset(p0,0xff,sizeof(nand)-64*528);
    FILE *f = fopen(nc2k_rom.nandFlashPath.c_str(), "rb");
    if(f==0) {
        /* 缺 NAND 时上面已把整块 nand 填成全 FF；跳过读取继续走下面的
         * "ggv nc3000" 签名写入，行为等同于导入一份空 NAND。上游 CLI 在
         * 这里 exit(-1)，嵌入 App 会闪退。 */
        printf("nand %s not found; keep all-FF pages\n",
               nc2k_rom.nandFlashPath.c_str());
    } else {
        fseek(f, 0, SEEK_END);
        long long fsize = ftell(f);
        fseek(f, 0, SEEK_SET);  /* same as rewind(f); */
        printf("<nand_file_size=%lld>\n",fsize);
        long long expected_size=num_nand_pages*528-64*528;
        /* ftell() can fail and return -1; never feed that to fread().  The
         * buffer was already filled with 0xFF above, so an unreadable file is
         * equivalent to an empty NAND dump. */
        if (fsize < 0) {
            printf("%s size lookup failed; keep all-FF pages\n",
                   nc2k_rom.nandFlashPath.c_str());
            fsize = 0;
        }
        if(fsize<expected_size){
            printf("%s expected_size=%lld, actual_size=%lld; pad with 0xFF\n",nc2k_rom.nandFlashPath.c_str(),expected_size,fsize);
        }
        if(fsize>expected_size){
            printf("%s expected_size=%lld, actual_size=%lld; ignore tailing bytes\n",nc2k_rom.nandFlashPath.c_str(),expected_size,fsize);
            fsize=expected_size;
        }
        assert(fsize + 64*528 <= (int)sizeof(nand));
        if (fsize > 0) fread(p0, (size_t)fsize, 1, f);
        fclose(f);
    }

#if 0
    if(nc2000mode){
        if(!nc2000_use_2600_rom){
            //if it's not 2600 rom, then it should always be this
            memcpy(&nand[0][0]+0x200+0x10 /*512+16=528*/,"ggv nc2000",strlen("ggv nc2000"));
        }
        else{
            if(!nc2600_rom_use_ggvsim){
                //2600 physical nor expect this to be "ggv nc2010"
                //nc2kutil dump shows there is a '\n' or 0x0A. But this doesn't matter. It boots either with or without `\n`
                memcpy(&nand[0][0]+0x200+0x10 /*512+16=528*/,"ggv nc2010\n",strlen("ggv nc2010\n"));
            }else{
                memcpy(&nand[0][0]+0x200+0x10 /*512+16=528*/,"ggv nc2000",strlen("ggv nc2000"));
            }
        }
    }
    if(nc3000mode){
        memcpy(&nand[0][0]+0x200+0x10 /*512+16=528*/,"ggv nc3000",strlen("ggv nc3000"));
    }
#endif

    if(nc3000mode){
        /* The NC3000 BIOS looks for its own signature inside the flash before
         * it will boot normally.  Without it the firmware falls into the
         * "system upgrade / tidying" path and never shows the boot animation.
         * Lee's emulator synthesises this area (it is not part of nc3000.nand),
         * which is why the user says ".nand0 是模拟器自动生成的". */
        memcpy(&nand[0][0]+0x200+0x10 /*512+16=528*/,"ggv nc3000",strlen("ggv nc3000"));
    }

}

void write_nand0_file(string file){
    if(!nc2000mode &&!nc3000mode) return;
    if(file.empty()) file=nc2k_rom.nand0Path;
    else file+=".nand0";
     FILE *f = fopen(file.c_str(), "wb");
    fwrite(&nand[0][0], 64*528 , 1 , f);
    fclose(f);
}

void write_nand_file(string file){
    if(!nc2000mode &&!nc3000mode) return;
    if(file.empty()) file=nc2k_rom.nandFlashPath;
    else file+=".nand";
    FILE *f = fopen(file.c_str(), "wb");
    assert(num_nand_pages*528<= sizeof(nand));
    fwrite(&nand[0][0]+ 64*528, num_nand_pages*528- 64*528 , 1 , f);
    fclose(f);
}
const uint8_t* nand_device_page_ptr(uint32_t page){
    if (page >= (uint32_t)(sizeof(nand)/528)) return nullptr;
    return (const uint8_t*)&nand[page][0];
}

uint8_t* nand_writable_base(){
    return (uint8_t*)&nand[0][0];
}

size_t nand_page_count(){
    return sizeof(nand)/528;
}

void clear_nand_status(){
    nand_cmd.clear();
    nand_data.clear();
    nand_addr.clear();
    nand_read_cnt = 0;
}

static uint8_t & nand_peek(int off){
    static uint8_t dummy;
    if(off<0 || off>=num_nand_pages*528){
        dummy=0xff;
        if(debug_level>=1) printf("oops, read nand out of bound %d\n",off);
        return dummy;
    }
    uint8_t *p=(uint8_t*)&nand[0][0];
    return p[off];
}

#define nand_read_assert(expr)  \
    do {  \
        if(enable_assert_for_wqx_software) assert(expr); \
        if(!(expr)) { \
            printf("unexpected nand read %s:%d\n",__FILE__, __LINE__); \
            clear_nand_status(); \
            return 0xff; \
        } \
    } while(0)

uint8_t read_nand(){
    bool CLE;
    bool ALE;
    bool CE;
    if(nc3000mode){
        CLE = ram_io[0x18]&0x20;
        ALE = ram_io[0x18]&0x10;
        CE = ram_io[0x18]&0x04;
        if(CE) {
            if(debug_level>=1) printf("read while no CE\n");
        }
    }
    if(nc2000mode){
        CLE = ram_io[0x18]&0x01;
        ALE = ram_io[0x18]&0x02;
        CE = ram_io[0x18]&0x40;
        if(CE) {
            if(debug_level>=1) printf("read while no CE\n");
        }
    }
    if(CLE && ALE){
        if(debug_level>=1) printf("oops, in nand read, both CLE and ALE true!\n");
    }

    //printf("tick=%lld, read %x  %02x\n",tick, addr, ram_io[addr]);
    uint8_t roa_bbs=ram_io[0x0a];
    uint8_t ramb_vol=ram_io[0x0d];
    uint8_t bs=ram_io[0x00];
   ///////// uint16_t p=nc1020_states.cpu.reg_pc-4;

     if(enable_debug_nand) printf("tick=%llu read $29\n",tick%10000);

    if(nand_cmd.size()==0) {
        if(debug_level>=1) printf("oops! no nand cmd %d %d %d\n",CLE,ALE,CE);
        return 0xff;
    }

    if(nand_cmd[0]==0x70 && nand_cmd.size()==1 && nand_addr.size()==0 &&nand_data.size()==0) {
        clear_nand_status();
        return 0x40;
    }

    if(nand_cmd[0]==0x90 &&nand_cmd.size()==1 && nand_addr.size()==1 && nand_addr[0]==0x00 &&nand_data.size()==0) {
        if(nand_read_cnt==0) {
            nand_read_cnt++;
            return 0xec;
        }
        if(nand_read_cnt==1) {
            clear_nand_status();
            return 0x75;
        }
        nand_read_assert(false);
    }

    /*
        robust check
    */
    if(nand_cmd[0]!=0x0 && nand_cmd[0]!=0x1 &&nand_cmd[0]!=0x60 &&nand_cmd[0]!=0x50){
        printf("<<%x>>!!!\n",(unsigned char)nand_cmd[0]);
        for(int i=0;i<nand_cmd.size();i++){
            printf("<%x>",(unsigned char)nand_cmd[i]);
        }
        printf("\n");
        nand_read_assert(false);
    }

    /*
        read low/high and read spare
    */
    unsigned char cmd=nand_cmd[0];
    if(cmd ==0 ||cmd==1||cmd==0x50){
        if(nand_cmd.size()!=1 || nand_addr.size()!=4  ||nand_data.size()!=0){
            printf("oops cmd size!=5\n");
            for(int i=0;i<nand_cmd.size();i++){
                printf("<%x>",(unsigned char)nand_cmd[i]);
            }
            printf("\n");

            /*if(nand_cmd.size()==1 && nand_cmd[0]==0x0){
                printf("oops!! nand_cmd=[0] but trying to read\n");
                return 0xff;
            }*/
            nand_read_assert(false);
        }

        nand_read_assert(nand_cmd.size()==1 && nand_addr.size()==4 && nand_data.size()==0);

        unsigned char low=nand_addr[0];
        unsigned char mid=nand_addr[1];
        unsigned char high=nand_addr[2];
        unsigned char a25=nand_addr[3]&0x01;

        uint32_t pos=a25*256u*256u+   high*256u+mid;

        if (pos == nand_watch_page && nc2k_states.cycles >= nand_log_from_cycle) {
            extern CPUInterface *cpu;
            printf("[nand] tick=%u pc=$%04X watch page=%u (sector 0x%X) low=%02X\n",
                   (unsigned)(nc2k_states.cycles / 1024),
                   cpu ? (uint16_t)cpu->PC : 0, pos, pos / 32, low);
        }

        /*
        if(nand_cmd.size()==5&&false){
            printf("[%x %x]",low,high);
            
            for(int i=0;i<nand_cmd.size();i++){
                printf("<%x>",(unsigned char)nand_cmd[i]);
            }
            printf("\n");
            exit(-1);
            //printf("<%x;%x,%x:%x,%d>", final, pos, low,cmd,nand_read_cnt);
        }*/
        
        unsigned int x=pos;
        unsigned int y=low;
        if(cmd==0x1) y+=256u;
        if(cmd==0x50) y+=512u;
        unsigned int final= pos*528u+ y +nand_read_cnt;
        if(nand_read_cnt!=0||cmd!=0){
            if(final%528==0) if(debug_level>=1) printf("warn: read %04x accross 528 boundary\n",final);
        }

        if(nand_read_cnt==0 && enable_debug_nand){
            printf("[%x %x]",low,high);
            
            for(int i=0;i<nand_cmd.size();i++){
                printf("<%x>",(unsigned char)nand_cmd[i]);
            }
            printf("<%x;%x,%x:%x,%d>\n", final, pos, low,cmd,nand_read_cnt);
        }
        uint8_t result=nand_peek(final);
        if(nand_read_cnt==0 && nand_blk_counting && pos < (4096u*32u)) nand_blk_read[pos>>5]++;
        if(nand_read_cnt==0 && nand_blk_counting && nand_log_n < 64 &&
           nc2k_states.cycles >= nand_log_from_cycle) {
            nand_log[nand_log_n].tick = (uint32_t)(nc2k_states.cycles / 1024);
            nand_log[nand_log_n].low = low;
            nand_log[nand_log_n].mid = mid;
            nand_log[nand_log_n].high = high;
            nand_log[nand_log_n].a25 = a25;
            nand_log[nand_log_n].cmd = cmd;
            nand_log[nand_log_n].pos = pos;
            if (!nand_win_taken) {
                for (int w = 0; w < 4; w++) memcpy(nand_win_snap + w * 0x2000, memmap[2 + w], 0x2000);
                nand_win_taken = true;
            }
            nand_log[nand_log_n].pc = cpu ? (uint16_t)cpu->PC : 0;
            {
                /* the JSR return address sits 3 bytes above SP at this point */
                uint16_t sp = cpu ? (uint16_t)cpu->SP : 0;
                uint16_t a1 = (uint16_t)(0x0100 + sp + 3);
                nand_log[nand_log_n].caller =
                    (uint16_t)(Peek16(a1) | (Peek16((uint16_t)(a1 + 1)) << 8));
            }
            nand_log_n++;
        }
        nand_read_cnt++;
        //printf("<<%02x>>",result);
        return result;
    }

    nand_read_assert(false);
}

void debug_show_nand_cmd(){
    if(enable_debug_nand)
    {
        for(int i=0;i<nand_cmd.size();i++){
            printf("<%02x>",(unsigned char)nand_cmd[i]);
        }
        printf("\n");
    }
}

#define nand_write_assert(expr)  \
    do {  \
        if(enable_assert_for_wqx_software) assert(expr); \
        if(!(expr)) { \
            printf("unexpected nand write %s:%d\n",__FILE__, __LINE__); \
            clear_nand_status(); \
            return; \
        } \
    } while(0)

void nand_write(uint8_t value){
    bool CLE;
    bool ALE;
    bool CE;
    if(nc3000mode){
        CLE = ram_io[0x18]&0x20;
        ALE = ram_io[0x18]&0x10;
        CE = ram_io[0x18]&0x04;
    }
    if(nc2000mode){
        CLE = ram_io[0x18]&0x01;
        ALE = ram_io[0x18]&0x02;
        CE = ram_io[0x18]&0x40;
    }
    if(CLE && ALE){
        if(debug_level>=1) printf("oops, in nand write, both CLE and ALE true!\n");
        return;
    }

    if(nand_blk_counting && nand_wlog_n < 128) {
        nand_wlog[nand_wlog_n][0] = value;
        nand_wlog[nand_wlog_n][1] = CLE ? 1 : 0;
        nand_wlog[nand_wlog_n][2] = ALE ? 1 : 0;
        nand_wpc[nand_wlog_n] = cpu ? (uint16_t)cpu->PC : 0;
        nand_wlog_n++;
    }

    //printf("tick=%llu write $29 %x  CLE=%d ALE=%d %d\n",tick%10000,value,CLE,ALE,(int)nand_cmd.size());
    if(enable_debug_nand) printf("tick=%llu write $29 %x  CLE=%d ALE=%d\n",tick%10000,value,CLE,ALE);
    //printf("tick=%lld, write %x  %02x\n",tick, addr, value);
    uint8_t roa_bbs=ram_io[0x0a];
    uint8_t ramb_vol=ram_io[0x0d];
    uint8_t bs=ram_io[0x00];

    if(CLE){
        //note: the datasheet says 0xff doesn't need CLE, but in wqx code seems like CLE is always enabled when 0xff is used
        if(value ==0xff || value == 0x00|| value==0x01 || value ==0x50 ||value==0x60||value ==0x70||value==0x90){
            debug_show_nand_cmd();
            if(nand_cmd.size()>0){
                if(nand_cmd.size()==1 && nand_addr.size()==4 && nand_data.size()==0) nand_write_assert(nand_cmd[0]==0x00||nand_cmd[0]==0x01||nand_cmd[0]==0x50);
                else if(nand_cmd.size()==2 && nand_addr.size()==3 &&nand_data.size()==0) nand_write_assert(nand_cmd[0]==0x60);
                else nand_write_assert(false);
            }
            clear_nand_status();
            if(value!=0xff){
                nand_cmd.push_back(value);
            }
            goto out;
        }
        if(value ==0x10) {
            if(nand_cmd[0]==0x50 && nand_cmd.size()== 2&& nand_addr.size()==4 && nand_data.size()==16) {
                nand_write_assert(nand_cmd[1]==0x80);

                unsigned char low=nand_addr[0];
                unsigned char mid=nand_addr[1];
                unsigned char high=nand_addr[2];
                unsigned char a25=nand_addr[3]&0x01;

                uint32_t pos=a25*256u*256u+high*256u+mid;

                unsigned int x=pos;
                unsigned int y=low;
                unsigned int final= pos*528u+ y +512;

                nand_write_assert((final-512)%(528)==0);
                LWMarkNandDirty(final, 16);

                bool warn=false;
                for(int i=0;i<16;i++){
                    if(nand_peek(final+i)!=0xff){
                        warn=true;
                        //write without erase is allowed, but wqx's software always erase before write
                        if(forced_erase_before_write) nand_peek(final+i)=0xff;
                    }
                    nand_peek(final+i)&=nand_data[i];
                }
                if(warn){
                    if(debug_level>=1) printf("oops writing to non-erased byte at %x!!!!!!!!!!\n",final);
                }
                printf("[nand] program spare, offset=%x\n",final);
                clear_nand_status();
            }
            else if(nand_cmd[0]==0x0 && nand_cmd.size()==2 && nand_addr.size()==4 && nand_data.size()==528){
                nand_write_assert(nand_cmd[1]==0x80);

                unsigned char low=nand_addr[0];
                unsigned char mid=nand_addr[1];
                unsigned char high=nand_addr[2];
                unsigned char a25=nand_addr[3]&0x01;

                uint32_t pos=a25*256u*256u+high*256u+mid;

                unsigned int x=pos;
                unsigned int y=low;
                unsigned int final= pos*528u+ y;
                nand_write_assert(final%(528)==0);
                LWMarkNandDirty(final, 528);
                printf("[nand] program, offset=%x\n",final);

                bool warn=false;
                for(int i=0;i<528;i++){
                    if(nand_peek(final+i)!=0xff){
                        warn=true;
                        //write without erase is allowed, but wqx's software always erase before write
                        if(forced_erase_before_write) nand_peek(final+i)=0xff;
                    }
                    nand_peek(final+i)&=nand_data[i];
                }
                if(warn){
                    if(debug_level>=1) printf("oops writing to non-erased byte at %x!!!!!!!!!!\n",final);
                }
                clear_nand_status();
            }
            else{
                debug_show_nand_cmd();
                printf("unexpected situation for cmd 0x10 %d",(int)nand_cmd.size());
                nand_write_assert(false);
            }
            goto out;
        }
        if(value==0xd0||value==0x80){
            if(value==0xd0){
                nand_write_assert(nand_cmd.size()==1);
                nand_write_assert(nand_cmd[0]==0x60);
                nand_write_assert(nand_addr.size()==3);
                nand_write_assert(nand_data.size()==0);

                unsigned char low=nand_addr[0];
                unsigned char mid=nand_addr[1];
                unsigned char high=nand_addr[2]&0x01;

                unsigned int final= (high*256u*256u + mid*256u+low)*528u;

                nand_read_cnt++;
                char *p=&nand[0][0];
                printf("[nand] erase, offset=%x\n",final);

                nand_write_assert(final%(32*528)==0);
                nand_write_assert(final +32*528 <= sizeof(nand));
                LWMarkNandDirty(final, 32*528);
                memset(p+final,0xff,32*528);
            }
            if(value==0x80){
                nand_write_assert(nand_cmd.size()>=1);
                nand_write_assert(nand_cmd[0]==0x50||nand_cmd[0]==0x00);
                nand_write_assert(nand_addr.size()==0);
                nand_write_assert(nand_data.size()==0);
            }
            nand_cmd.push_back(value);
            goto out;
        }
        nand_write_assert(false);
    }

    if(ALE){
        if(nand_cmd.size()==0){
            printf("got addr %02x while nand_cmd is empty\n",value);
            nand_write_assert(false);
        }

        nand_addr.push_back(value);
        goto out;
    }
 

    if(nand_cmd.size()!=0) {
        if(nand_cmd[0]==0x50) {
            nand_write_assert(nand_cmd.size()>=2);
            nand_write_assert(nand_cmd[1]==0x80);
            nand_write_assert(nand_cmd.size()<22);
        }else if (nand_cmd[0]==0x00){
            nand_write_assert(nand_cmd.size()>=2);
            nand_write_assert(nand_cmd[1]==0x80);
            nand_write_assert(nand_cmd.size()<534);
        }else{
            nand_write_assert(false);
        }
        nand_data.push_back(value);
    }
    else{
        for(int i=0;i<nand_cmd.size();i++){
            printf("<%02x>",nand_cmd[i]);
        }
        printf("[%02x]\n",value);
        printf("got data %02x while nand_cmd is empty\n",value);
        nand_write_assert(false);
    }
    goto out;

    out:;

    // the out label here is for put some print cmd for debug

    //if(nand_cmd.size()==1&& nand_cmd[0]==0xff) nand_cmd.clear();
    //printf("bs=%x roa_bbs=%x pc=%x  %x %x %x %x \n",ram_io[0x00], ram_io[0x0a], reg_pc,  Peek16(p), Peek16(p+1),Peek16(p+2),Peek16(p+3));
    //if(do_inject) wanna_inject=true;
}
