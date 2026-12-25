#include "nc2000.h"
#include "comm.h"
#include "ram.h"
#include "state.h"
#include "cpu.h"
#include "mem.h"
#include "io.h"
#include "rom.h"
#include "nor.h"
#include "nand.h"
#include "flash_overlay.h"
#include <SDL2/SDL.h>
#include <SDL_timer.h>
#include <cassert>

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <vector>
#include "sound.h"

// --- Save-state container -------------------------------------------------
// The original core wrote the raw nc2k_states_t byte range (BEGIN..END) with
// no header/version, so an already-shipped app has legacy .sts files of a
// fixed size.  We now prepend a small header, but still recognize those legacy
// files by their exact size so no existing user save is lost.
// Legacy payload size = offsetof(nc2k_states_t, SAVE_STATE_END) - offsetof(..., SAVE_STATE_BEGIN)
// = 115564 bytes, measured with the struct layout in state.h as of 2026-11-29.
// FREEZE THIS VALUE: it must keep describing the legacy layout forever, even
// if new fields are later appended to the struct.
static const uint32_t kLegacyPayloadSize = 115564;
static const uint8_t  kStateMagic[8] = {'N','C','2','K','S','T','0','1'};
static const uint32_t kStateVersion  = 1;

static uint32_t read_u32_le(FILE *f) {
    uint8_t b[4] = {0, 0, 0, 0};
    if (fread(b, 1, 4, f) != 4) return 0;
    return (uint32_t)b[0] | ((uint32_t)b[1] << 8) |
           ((uint32_t)b[2] << 16) | ((uint32_t)b[3] << 24);
}

/* RunTimeSlice() 的时基补偿累加器（见该函数里的注释） */
static int64_t cycle_carry = 0;
#include "compare/c6502.h"
#include "console.h"
#include "iv_uart.h"
#include "cmd.h"
#include "key_new.h"
#include "spce061_bridge.h"
extern WqxRom nc2k_rom;

nc2k_states_t nc2k_states;

// Write through a temporary file so an interrupted save can never leave a
// truncated snapshot at the final name (the next launch would silently skip
// it).  Returns false on any write/rename failure so the UI can tell the user.
static bool write_state_atomically(const string& path, const vector<uint8_t>& bytes){
    if (path.empty() || bytes.empty()) return false;
    string tmp = path + ".tmp";
    FILE* file = fopen(tmp.c_str(), "wb");
    if (file == NULL) {
        printf("states file %s open failed!\n", tmp.c_str());
        return false;
    }
    bool ok = fwrite(bytes.data(), 1, bytes.size(), file) == bytes.size();
    if (ok) ok = fflush(file) == 0;
    if (fclose(file) != 0) ok = false;
    if (!ok) {
        remove(tmp.c_str());
        return false;
    }
    if (rename(tmp.c_str(), path.c_str()) != 0) {
        remove(tmp.c_str());
        printf("states rename to %s failed!\n", path.c_str());
        return false;
    }
    return true;
}

bool save_state(string file_name){
	if(file_name.empty()) file_name=nc2k_rom.statesPath;
	else file_name+=".state";
	const size_t payload = &nc2k_states.SAVE_STATE_END - &nc2k_states.SAVE_STATE_BEGIN;

	vector<uint8_t> bytes;
	bytes.reserve(sizeof(kStateMagic) + 8 + payload);
	bytes.insert(bytes.end(), kStateMagic, kStateMagic + sizeof(kStateMagic));
	for (uint32_t v : { kStateVersion, (uint32_t)payload }) {
		bytes.push_back((uint8_t)(v & 0xff));
		bytes.push_back((uint8_t)((v >> 8) & 0xff));
		bytes.push_back((uint8_t)((v >> 16) & 0xff));
		bytes.push_back((uint8_t)((v >> 24) & 0xff));
	}
	const uint8_t* begin = (const uint8_t*)&nc2k_states.SAVE_STATE_BEGIN;
	bytes.insert(bytes.end(), begin, begin + payload);

	bool ok = write_state_atomically(file_name, bytes);
	printf("state saved to %s: %s\n", file_name.c_str(), ok ? "ok" : "FAILED");
	return ok;
}

void delete_state(string file_name){
	if(file_name.empty()) file_name=nc2k_rom.statesPath;
	else file_name+=".state";
	if(remove(file_name.c_str())==0){
		printf("state file %s deleted!\n",file_name.c_str());
	}else{
		printf("state file %s not exist or no permission to delete!\n",file_name.c_str());
	}
}

bool load_state(){
	const char *path = nc2k_rom.statesPath.c_str();
	FILE* file = fopen(path, "rb");
	if (file == NULL) {
		printf("states file %s open failed, skip loading!\n", path);
		return false;
	}

	const size_t payloadNow = &nc2k_states.SAVE_STATE_END - &nc2k_states.SAVE_STATE_BEGIN;
	bool loaded = false;

	uint8_t magic[8] = {0};
	size_t got = fread(magic, 1, sizeof(magic), file);
	if (got == sizeof(magic) && memcmp(magic, kStateMagic, sizeof(magic)) == 0) {
		// --- New format: magic + version + payloadSize + payload ---
		uint32_t version = read_u32_le(file);
		uint32_t payloadSize = read_u32_le(file);
		if (version == kStateVersion && payloadSize <= payloadNow) {
			// Stage in a temp buffer so a truncated file cannot partially
			// overwrite live nc2k_states before failing.
			std::vector<uint8_t> tmp(payloadSize);
			size_t ret = payloadSize ? fread(tmp.data(), 1, payloadSize, file) : 0;
			if (ret == payloadSize) {
				if (payloadSize) memcpy(&nc2k_states.SAVE_STATE_BEGIN, tmp.data(), payloadSize);
				loaded = true;  // fields beyond payloadSize keep previous values
			} else {
				printf("state load incomplete: %u/%u bytes\n", (unsigned)ret, payloadSize);
			}
		} else {
			printf("state version/size mismatch (v=%u size=%u), skip loading!\n",
			       version, payloadSize);
		}
	} else {
		// --- Legacy format: the entire file is exactly the raw BEGIN..END range ---
		fseek(file, 0, SEEK_END);
		long fsize = ftell(file);
		fseek(file, 0, SEEK_SET);
		if (fsize == (long)kLegacyPayloadSize && kLegacyPayloadSize <= payloadNow) {
			std::vector<uint8_t> tmp(kLegacyPayloadSize);
			size_t ret = fread(tmp.data(), 1, kLegacyPayloadSize, file);
			if (ret == kLegacyPayloadSize) {
				memcpy(&nc2k_states.SAVE_STATE_BEGIN, tmp.data(), kLegacyPayloadSize);
				loaded = true;  // newly appended fields keep previous values
			} else {
				printf("legacy state load incomplete: %zu/%u bytes\n", ret, kLegacyPayloadSize);
			}
		} else {
			printf("state file size %ld unrecognized (not new format, not legacy %u), skip loading!\n",
			       fsize, kLegacyPayloadSize);
		}
	}
	fclose(file);
	printf("loaded states from %s, %s\n", path, loaded ? "ok" : "SKIPPED (live state untouched)");
	//super_switch();
	return loaded;
}

// Size + header check matching load_state()'s accepted formats, without
// reading the payload (for UI slot corruption hints). For the new format
// load_state() accepts trailing bytes after the declared payload, so this
// checks fsize >= 16 + payloadSize (minimum length), not exact length.
bool state_file_looks_valid(const char* path){
	if (!path || !*path) return false;
	FILE* file = fopen(path, "rb");
	if (!file) return false;
	fseek(file, 0, SEEK_END);
	long fsize = ftell(file);
	rewind(file);

	const long payloadNow = (long)(&nc2k_states.SAVE_STATE_END - &nc2k_states.SAVE_STATE_BEGIN);
	bool ok = false;
	uint8_t magic[8] = {0};
	if (fsize >= 16 && fread(magic, 1, sizeof(magic), file) == sizeof(magic) &&
	    memcmp(magic, kStateMagic, sizeof(kStateMagic)) == 0) {
		uint32_t version = read_u32_le(file);
		uint32_t payloadSize = read_u32_le(file);
		if (version == kStateVersion && (long)payloadSize <= payloadNow &&
		    fsize >= 16L + (long)payloadSize) {
			ok = true;
		}
	} else if (fsize == (long)kLegacyPayloadSize) {
		ok = true;
	}
	fclose(file);
	return ok;
}

void LoadNC2k(){
	nc2k_states.init(); //fix re-run issue on emscripten version
	clear_cmds();
	clear_nand_status();
	clear_iv();

	init_keyitems();

	init_io(); //for old io implemet only
	
	void CreateHotlinkMapping();
	CreateHotlinkMapping();

	init_nor();
	if(pc1000mode||nc1020mode) {
		init_rom();
	}
	if(nc2000mode||nc3000mode) {
		read_nand0_file();
		read_nand_file();
	}

	// Boxes: layer the per-archive writable flash differences on top of the
	// pristine dumps.  Must happen before any firmware code runs.
	if(nc3000mode) LWApplyFlashOverlay();

	init_mem();

	if(nc1020mode){
		ram_io[0x0b]=0x01;
	}

	//reset_cpu_states();
	initalize_illegal_op_tables();
	init_cpu_new();

	if(nc2000mode||nc3000mode){
		//nc3000c-lee has it but seems like no need?
		//ram_io[0x18]=0x20;
	}

	if(nc3000mode){
		/* start the SPCE061A speech coprocessor before the main firmware runs:
		 * NC3000's BIOS talks to it during boot (0xBB handshake etc.) */
		nc3_dsp_boot();
	}

	if(enable_load_state){
		load_state();
		if(nc2000mode||nc3000mode){
			void sync_time_2000();
			if(enable_auto_time_sync) sync_time_2000();
		}
		if(nc1020mode){
			void sync_time_1020();
			if(enable_auto_time_sync) sync_time_1020();
		}
	}

	super_switch();

	if(enable_load_state&&reset_after_load_state){
		void set_warm_reset_flag();
		set_warm_reset_flag();
		void warm_reset();
		warm_reset();
	}
}

void SaveNC2kIfNeed(){
    if(save_flash_on_exit){
      save_flash("");
    }
    if(save_state_on_exit){
      save_state("");
    }
}

static unsigned short &lcdbuffaddr = nc2k_states.lcdbuffaddr;
static unsigned short &lcdbuffaddrmask = nc2k_states.lcdbuffaddrmask;
bool is_grey_mode(){
	if(console_on) return false;

	unsigned short lcd_addr = lcdbuffaddr&lcdbuffaddrmask;
	//printf("lcdaddr=%x\n",lcd_addr);
	//fflush(stdout);
	if(nc2000mode||nc3000mode||nc1020mode)
		return lcd_addr==0x1380;
	return false;
}
bool CopyLcdBuffer(uint8_t* buffer){
    unsigned short lcd_addr = lcdbuffaddr&lcdbuffaddrmask;
	if (lcd_addr == 0) return false;

	if(nc1020mode){
		if(!is_grey_mode()){
			memcpy(buffer, ram_buff + lcd_addr, 1600 );
		}else{
			memcpy(buffer, ram_buff + lcd_addr, 1600 *2);
		}
		return true;;
	}
	else if(nc2000mode||nc3000mode){
		/*
		 * 用户实测：NC3000 的显存极性**与 NC2000 相同**（不要再取反）。
		 * 之前加取反是因为用残缺 NOR dump 时固件跑不起来、画面本来就是错的，
		 * 误判成了极性反；换成完整 ROM 后取反反而变成"白字黑底"的反显。
		 * （真正的反显应该由固件的 LCD 方向位 io_lcd_diction(IO 0x10) 决定，
		 *   以后如果需要再按那个位来实现，这里先按实测置为不取反。）
		 */
		bool invert = false;
		if(!is_grey_mode()){
			//TODO: cannot use lcd_addr, it has some offset
			//// 应该是lcdaddr io哪里没有模拟好。 如果lcd end addr不是(1fff,0fff,...)可能应该忽略lcd_addr的设置
			memcpy(buffer, ram_buff + 0x19c0, 1600 );
			if (invert) for (int i = 0; i < 1600; i++) buffer[i] = (uint8_t)~buffer[i];
		}else{
			memcpy(buffer, ram_buff + lcd_addr, 1600 *2);
			if (invert) for (int i = 0; i < 1600 * 2; i++) buffer[i] = (uint8_t)(0xFF - buffer[i]);
		}
		return true;
	}else{
		memcpy(buffer, ram_buff + lcd_addr, 1600);
		return true;
	}
	assert(false);
}

void RunTimeSlice(uint32_t time_slice) {
	uint32_t new_cycles = time_slice * CYCLES_MS;

	if(!fast_forward) {
		new_cycles= new_cycles * speed_multiplier;
	}else if(fast_forward_limit==0){
		new_cycles= new_cycles*1;
	}else{
		new_cycles= new_cycles * fast_forward_limit;
	}

	/*
	 * 主控时基补偿（见 docs/NC3000模拟器_改造计划.md 第 14 节）：
	 * cpu_run3() 是按 cpu_batch(=64 周期)一批执行的，RunTimeSlice(1) 想要 10240 周期，
	 * 但"凑够就停"的写法每片平均会多走 ~25 周期（实测一片 = 10265 周期，
	 * 也就是模拟出来的时间比真实时间快 0.24%，长时间跑时钟会偏）。
	 * 这里把上一片多走的周期从这一片里扣掉，长期速率就精确等于 CYCLES_MS。
	 */
	if (cycle_carry > 0) {
		uint64_t sub = (cycle_carry > (int64_t)new_cycles) ? new_cycles : (uint64_t)cycle_carry;
		new_cycles -= (uint32_t)sub;
	} else if (cycle_carry < 0) {
		new_cycles += (uint32_t)(-cycle_carry);
	}
	if (new_cycles == 0) new_cycles = 1;      /* 最少跑一点，免得死循环 */

	u64_t target_cycles=nc2k_states.cycles +new_cycles;
	u64_t cycles_at_entry = nc2k_states.cycles;

	while (nc2k_states.cycles < target_cycles && !reload_pending) {
		if(cpu_loop_version == CPU_RUN1){
			cpu_run();
		}else if (cpu_loop_version == CPU_RUN2){
			cpu_run2();
		}else if (cpu_loop_version == CPU_RUN3){
			cpu_run3();
		}else{
			assert(false);
		}
		post_cpu_run_sound_handling();
	}

	cycle_carry = (int64_t)(nc2k_states.cycles - cycles_at_entry) - (int64_t)new_cycles;

	if(nc3000mode){
		/* Keep the 061 in step with the main CPU: its crystal is a fixed 49.152 MHz,
		 * so it needs 49152000/CYCLES_SECOND instructions per main-CPU cycle
		 * (14.7456 MHz → 10/3 exactly; if NC3_MCLK overrides the main clock the
		 * ratio follows automatically - 10.24 MHz → 4.8). 结果是"每模拟毫秒"给
		 * 061 的指令数是常数 ⇒ 改主控主频**不会**动发音/音乐的音高与时长。
		 *
		 * ⚠️ 2026-09-27：这里原来是 ×5（把 4.8 四舍五入了），结果 061 每秒多产 5%
		 * 的音频样本（实测 66,996/s vs DAC 的 63,833/s），多出来的全堆在主机侧队列里
		 * （24000 样本 ≈ 0.4s 满仓）。退出游戏时主控已经发了停止命令（0xAA 00），
		 * 但队列里那堆样本还在放，而且停止后 TimerA 改回 8 kHz、重采样比例变了 8 倍，
		 * 听起来就是"退出后一段延迟 + 怪声"。改成精确的 4.8（= 24/5）后产耗持平。
		 * Additional time is handed to it from inside the UART polling
		 * (nc3_dsp_rx_ready), so a slow 061 never deadlocks the firmware. */
		u64_t ran = nc2k_states.cycles - cycles_at_entry;
		nc3_dsp_run(nc3_dsp_insns_for(ran));
	}
}

void save_flash(string file){
	write_nand0_file(file);
	write_nand_file(file);
	SaveNor(file);
	printf("flash saved to file!!\n");
}

void nc2k_warm_reset(){

	uint8_t* ioReg=nc2k_states.ram_io;

	const int simple_warm_reset=true;
  if(simple_warm_reset){
	ioReg[0x05] &=0x1f;  //reset cks
	nc2k_states.speed_scaledown=1;
  } else {
    //0x00
    ioReg[0x00]=0;

    //0x01
    nc2k_states.inner_interrupt_control&=0xfc; //TMBIE TMAIE clear
    
    //0x02
    ////ioReg[0x02]=0;          //if reset both 0x02 and 0x03, on/off key will trigger cold reset
    
    //0x03
    ////ioReg[0x03]=0;

    //0x04
    nc2k_states.w04_b03_TBC &=0xf0;
    
    //0x05
    ioReg[0x05] &=0x1f;
    ioReg[0x05] &=0xf7;
    nc2k_states.lcdon=0;
    nc2k_states.speed_scaledown=1;

    //0x0a
    ioReg[0x0a] &=0xe0;
    
    //0x0b
    ioReg[0x0b]&=0xfd;
    nc2k_states.lcden=0;

    //0x0c
    ioReg[0x0c]&=0xfc;
    nc2k_states.w0c_b67_TMODESL =0;
    nc2k_states.w0c_b45_TM0S =0;
    nc2k_states.w0c_b23_TM1S = 0;
    nc2k_states.w0c_b345_TMS = 0;

    //0x0d
    ioReg[0x0d]&=0xf8;

    //0x14
    ioReg[0x14]=0;

    //0x19
    ioReg[0x19]=0xef;

    //0x1a
    ioReg[0x1a]=0;

    //0x1b
    ioReg[0x1b]=0;

    //0x1c
    ioReg[0x1c]&=0xbf;

    //0x1e
    ioReg[0x1e]=0;
  }

    super_switch();
}

void nc2k_cold_reset(){
    clear_cmds();
    clear_nand_status();
    clear_iv();//if this is put into warm_reset, alarm wakeup will not work correcly

    nc2k_warm_reset();

    //memset(ram_io,0,sizeof(nc2k_states.ram_io));
    //memset(ext_reg, 0, sizeof(nc2k_states.ext_reg));
    nc2k_states.reset();
    super_switch();
}
