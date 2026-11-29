/* nc3000_word.c - play one pronunciation syllable the way the NC3000 does.
 *
 * NC3000 side (from NC3KSYSNOR.nor, bank 0x0B $9A95/$9AFA/$9B27):
 *     0x44 <vol> / 0x55 <speed>
 *     0x99 0x21                select the word codec (RAM [0x04CE] = 4)
 *     0x11 0x01 <count>        "count records follow"
 *     count x  0x11 0x03 <b3> <b1> <b4>
 * The record payloads come from a syllable of `sysdir/celp_data`
 * (see tools/celp_extract.js, which writes  [u16 count][3-byte records..]).
 *
 *   tcc -O2 -I emu -o build\word.exe host\nc3000_dsp.c host\nc3000_word.c \
 *       emu\spce061a.c emu\unsp.c emu\firmware_061.c
 *   build\word.exe <records.bin> <out.wav>
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "spce061a.h"
#include "nc3000_dsp.h"

#ifdef NAND_FW
extern const uint16_t firmware_061_nand[];
#define FW_SYM firmware_061_nand
#else
extern const uint16_t firmware_061[];
#define FW_SYM firmware_061
#endif

#define FW_BASE      0x8200u
#define FW_END       0x10000u
#define RESET_ENTRY  0xCB9Fu
#define VECTOR_TABLE 0xFC00u
#define HS_LOOP      0x823Eu

static spce_t m;
static nc3000_link_t link;
static int16_t pcm[1 << 22];
static uint32_t pcm_n;

/* reverse the 8 bits of a byte (used by the S600 bit-order test) */
/* Send one byte only when the chip's ready line says it has consumed the
 * previous one (port B bit14 low).  The real host's byte sender does exactly
 * this: bank 0x0B $9DAA -> JSR $9E3D (wait ready) -> send. */
static int n3_send_slow(nc3000_link_t *l, uint8_t b)
{
    int i;
    for (i = 0; i < 2000000 && n3_busy(l); i++) n3_run_steps(l, 64);
    return n3_send(l, b);
}

/* integer square root (keeps the TCC build free of libm) */
static uint32_t isqrt64(uint64_t n)
{
    uint64_t x, y;
    if (n == 0) return 0;
    x = n; y = (n + 1) / 2;
    while (y < x) { x = y; y = (x + n / x) / 2; }
    return (uint32_t)x;
}

static uint8_t rev8(uint8_t v)
{
    v = (uint8_t)(((v & 0x55) << 1) | ((v >> 1) & 0x55));
    v = (uint8_t)(((v & 0x33) << 2) | ((v >> 2) & 0x33));
    return (uint8_t)((v << 4) | (v >> 4));
}

/* 2026-09-25: who closes the audio gate?  Every write to [0x0000] is recorded
 * with the PC that made it and how many DAC samples had been played, so a run
 * that stops after one frame can be compared against one that plays through.
 * The FIQ's half/full-buffer handshake lives in bits 13/12/11/10/9/8/7. */
static uint16_t gate_hist[512][4];      /* addr, pc, value, pcm_n */
static uint32_t gate_n;
static int gate_on;
/* 2026-09-25: where does the codec-4 decoder put its output?  Histogram every
 * data write to RAM by (addr>>4) and remember the first (pc,addr) pairs in the
 * audio region, so the kernel harness knows which buffer to harvest. */
static int wh_on;
static uint32_t w_hist[0x80];
static uint32_t w_hist_pc[0x80][4];     /* up to 4 distinct PCs per region */
static uint32_t w_hist_pc_n[0x80];
static uint16_t w_first[64][2];
static uint32_t w_first_n;
/* mode 29 (kernel harness): harvest the samples the transfer at 0xC0BE/0xC0D0
 * copies out of the decoder's output buffer [0x04D4]. */
static int harvest_on;
static int16_t harvest[1 << 20];
static uint32_t harvest_n;
/* 2026-09-25: watch the publish call site (0xC668 -> 0xC035) in a healthy run,
 * so the kernel harness knows the exact context a publish needs. */
static uint32_t tfer_count, pub_hits, pub_prev;
static int pub_on;
/* 2026-09-25: the chip's ready/busy line (port B bit 14) is the host's only
 * flow control - log its transitions with the PC and the DAC position. */
static int busy_on;
static int busy_state = -1;
static uint32_t busy_hits;
/* 2026-09-25: what does the decoder actually read?  PC 0xA09C is the
 * instruction right after 0xA09B (`r2 = ds:[r1]`), so at that point r2 holds
 * the byte taken from the input stream and r1 the source address. */
static int rd_on;
static uint32_t rd_hits;
static uint32_t rd_read_path, rd_cache_path, rd_cache_val;
/* handshake-chain counters (why does the publish dispatch run or not?) */
static uint32_t hs_c546, hs_c662, hs_c7ae, hs_c7ce, hs_c784, hs_c79c;
/* 2026-09-25: dump all 2 KB of RAM at the same frame index so the healthy path
 * (mode 27) and the harness (mode 29) can be diffed: whatever differs is the
 * context a manual decode call is missing. */
static int dump_ram_at_pub;      /* mode 27: dump on this publish index */
static const char *dump_ram_path;

static void dump_ram(const char *path)
{
    FILE *f = fopen(path, "wb");
    if (!f) { printf("cannot write %s\n", path); return; }
    fwrite(m.cpu.ram, 2, 0x800, f);
    fclose(f);
    printf("  [ram] dumped 2 KB to %s\n", path);
}

static void tr_cb(void *ctx, uint16_t pc, uint16_t op)
{
    (void)ctx; (void)op;
    if (rd_on) {
        if (pc == 0xC743u && hs_c546 < 20)
            printf("  [fiq] entry#%u 0000=%04X (bit12=%d bit11=%d) pcm=%u\n",
                   (unsigned)hs_c546, m.cpu.ram[0x0000],
                   (m.cpu.ram[0x0000] >> 12) & 1, (m.cpu.ram[0x0000] >> 11) & 1,
                   (unsigned)pcm_n);
        if (pc == 0xC546u) hs_c546++;
        if (pc == 0xC662u) hs_c662++;
        if (pc == 0xC7AEu) hs_c7ae++;
        if (pc == 0xC7CEu) hs_c7ce++;
        if (pc == 0xC784u) hs_c784++;
        if (pc == 0xC79Cu) hs_c79c++;
        if (pc == 0xA099u) rd_read_path++;          /* reads a new word */
        if (pc == 0xA095u) { rd_cache_path++; rd_cache_val = m.cpu.ram[0x0381]; }
        if (pc == 0xA09Cu && rd_hits < 40)
            printf("  [dec] byte#%u = %02X from %04X (04C0 now %04X)\n",
                   (unsigned)rd_hits, m.cpu.r[2] & 0xFF, m.cpu.r[1],
                   m.cpu.ram[0x04C0]);
        if (pc == 0xA09Cu) rd_hits++;
    }
    if (busy_on) {
        int st = spce_dsp_busy(&m);
        if (st != busy_state) {
            busy_state = st;
            if (busy_hits < 60)
                printf("  [busy#%u] %s at pc=%04X  pcm=%u 7005=%04X 7006=%04X 7007=%04X\n",
                       (unsigned)busy_hits, st ? "BUSY" : "ready", pc,
                       (unsigned)pcm_n, m.port_b_data, m.port_b_buffer,
                       m.port_b_dir);
            busy_hits++;
        }
    }
    if (pub_on && pc == 0xC668u) {
        if (dump_ram_at_pub && pub_hits == (uint32_t)dump_ram_at_pub)
            dump_ram(dump_ram_path);
        if (pub_hits < 400)   /* full timeline: one line per publish */
            printf("  [tl] %u 04C0=%04X 04C8=%04X 04C5=%04X 0728=%04X 075A=%04X"
                   " 0000=%04X 04D1=%04X 04D4=%04X pcm=%u harv=%u\n",
                   (unsigned)pub_hits, m.cpu.ram[0x04C0], m.cpu.ram[0x04C8],
                   m.cpu.ram[0x04C5], m.cpu.ram[0x0728], m.cpu.ram[0x075A],
                   m.cpu.ram[0x0000], m.cpu.ram[0x04D1], m.cpu.ram[0x04D4],
                   (unsigned)pcm_n, (unsigned)harvest_n);
        if (pub_hits < 10)
            printf("  [pub#%u] 04CE=%04X 04C2=%04X 04CD=%04X 04D1=%04X 04D3=%04X"
                   " 04D4=%04X 0002=%04X 04C1=%04X  transfer_writes=%u\n",
                   (unsigned)pub_hits, m.cpu.ram[0x04CE], m.cpu.ram[0x04C2],
                   m.cpu.ram[0x04CD], m.cpu.ram[0x04D1], m.cpu.ram[0x04D3],
                   m.cpu.ram[0x04D4], m.cpu.ram[0x0002], m.cpu.ram[0x04C1],
                   (unsigned)(tfer_count - pub_prev));
        pub_prev = tfer_count;
        pub_hits++;
    }
}

static void wr_cb(void *ctx, uint16_t addr, uint16_t value)
{
    (void)ctx;
    if (m.cpu.r[7] == 0xC0C0u || m.cpu.r[7] == 0xC0D2u) tfer_count++;
    if (harvest_on && (m.cpu.r[7] == 0xC0C0u || m.cpu.r[7] == 0xC0D2u) &&
        harvest_n < (uint32_t)(sizeof harvest / sizeof harvest[0]))
        harvest[harvest_n++] = (int16_t)value;
    if (wh_on && addr < 0x800u) {
        uint32_t r = addr >> 4;
        uint16_t pc = m.cpu.r[7];
        uint32_t i;
        w_hist[r]++;
        for (i = 0; i < w_hist_pc_n[r]; i++)
            if (w_hist_pc[r][i] == pc) break;
        if (i == w_hist_pc_n[r] && w_hist_pc_n[r] < 4)
            w_hist_pc[r][w_hist_pc_n[r]++] = pc;
        if (addr >= 0x0180u && addr < 0x0600u && w_first_n < 64) {
            w_first[w_first_n][0] = pc;
            w_first[w_first_n][1] = addr;
            w_first_n++;
        }
    }
    if (gate_on && (addr == 0x0000u || addr == 0x0728u || addr == 0x075Au ||
                    addr == 0x0727u) && gate_n < 512) {
        gate_hist[gate_n][0] = addr;
        gate_hist[gate_n][1] = m.cpu.r[7];
        gate_hist[gate_n][2] = value;
        gate_hist[gate_n][3] = (uint16_t)(pcm_n > 0xFFFF ? 0xFFFF : pcm_n);
        gate_n++;
    }
}

static void dac_cb(void *ctx, uint16_t addr, uint16_t value)
{
    (void)ctx;
    if (addr == 0x7016u && pcm_n < (uint32_t)(sizeof pcm / sizeof pcm[0]))
        pcm[pcm_n++] = (int16_t)((int32_t)value - 0x8000);
}

static void write_wav(const char *path, uint32_t rate)
{
    FILE *f = fopen(path, "wb");
    uint32_t i, n = pcm_n, data = n * 2, riff = 36 + data;
    uint8_t h[44];
    if (!f) { printf("cannot write %s\n", path); return; }
    memcpy(h, "RIFF", 4); memcpy(h + 4, &riff, 4); memcpy(h + 8, "WAVE", 4);
    memcpy(h + 12, "fmt ", 4);
    i = 16; memcpy(h + 16, &i, 4);
    h[20] = 1; h[21] = 0; h[22] = 1; h[23] = 0;
    memcpy(h + 24, &rate, 4); memcpy(h + 28, &rate, 4);
    h[32] = 2; h[33] = 0; h[34] = 16; h[35] = 0;
    memcpy(h + 36, "data", 4); memcpy(h + 40, &data, 4);
    fwrite(h, 1, 44, f);
    if (n) fwrite(pcm, 2, n, f);
    fclose(f);
    printf("wrote %s: %u samples @ %u Hz (%.2f s)\n", path, (unsigned)n,
           (unsigned)rate, rate ? (double)n / rate : 0.0);
}

static int wait_ram(nc3000_link_t *l, uint16_t addr, uint16_t want, uint32_t budget)
{
    uint32_t i;
    for (i = 0; i < budget; i += 1024) {
        if (l->m->cpu.ram[addr] == want) return 1;
        n3_run_steps(l, 1024);
    }
    return l->m->cpu.ram[addr] == want;
}

static void n3_idle(nc3000_link_t *l)
{
    n3_stop_ack(l);
    wait_ram(l, 0x0000, 0x0000, 4000000u);
    n3_sleep(l);
    n3_run_steps(l, 200000);
}

static int n3_wake(nc3000_link_t *l)
{
    n3_sleep(l);
    n3_run_steps(l, 100000);
    return n3_link(l);
}

static void stats(const char *tag)
{
    uint32_t i;
    double sum = 0.0;
    int peak = 0;
    for (i = 0; i < pcm_n; i++) {
        int v = pcm[i] < 0 ? -pcm[i] : pcm[i];
        sum += (double)pcm[i] * pcm[i];
        if (v > peak) peak = v;
    }
    printf("  %-10s samples=%u  peak=%d  rms=%.1f\n", tag, (unsigned)pcm_n, peak,
           pcm_n ? (double)isqrt64((uint64_t)(sum / pcm_n)) : 0.0);
}

int main(int argc, char **argv)
{
    static uint8_t rec[1 << 20];
    const char *in = argc > 1 ? argv[1] : "build/word_rec.bin";
    const char *wav = argc > 2 ? argv[2] : "build/word.wav";
    int mode = argc > 3 ? atoi(argv[3]) : 0;   /* 0=0x11 records 1=0x22 stream 2=records+end */
    int codec = argc > 5 ? (int)strtol(argv[5], 0, 0) : 0x21;   /* 0x99 <codec> */
    FILE *f;
    uint32_t len, n, i;
    int count, r;

    f = fopen(in, "rb");
    if (!f) { printf("cannot open %s\n", in); return 1; }
    len = (uint32_t)fread(rec, 1, sizeof rec, f);
    fclose(f);
    if (len < 2) { printf("bad input\n"); return 1; }
    count = rec[0] | (rec[1] << 8);
    n = len - 2;
    if ((uint32_t)count * 3u > n) count = (int)(n / 3);
    printf("input %s: %u records (%u payload bytes)\n", in, (unsigned)count, n);

    spce_init(&m, FW_SYM, FW_BASE, FW_END);
    for (i = 0; i < 11; i++)
        m.cpu.vec_area[i] = FW_SYM[VECTOR_TABLE + i - FW_BASE];
    m.cpu.vec_loaded = 1;
    m.io_trace = dac_cb;
    m.cpu.wr_trace = wr_cb;
    m.cpu.wr_trace_ctx = NULL;
    gate_on = 1;
    wh_on = (argc > 12) ? atoi(argv[12]) : 0;   /* argv[12]: write histogram */
    m.cpu.trace = tr_cb;
    m.cpu.trace_ctx = NULL;
    pub_on = (argc > 13) ? atoi(argv[13]) : 0;  /* argv[13]: publish-call trace */
    busy_on = (argc > 14) ? atoi(argv[14]) : 0; /* argv[14]: ready-line transitions */
    rd_on = (argc > 15) ? atoi(argv[15]) : 0;   /* argv[15]: decoder byte reads */
    if (argc > 16) {                            /* argv[16]/[17]: RAM dump */
        dump_ram_at_pub = atoi(argv[16]);
        dump_ram_path = argc > 17 ? argv[17] : "build/ram_dump.bin";
        if (dump_ram_at_pub) pub_on = 1;
    }
    m.cpu.r[0] = 0x07FF;
    m.cpu.r[7] = RESET_ENTRY;
    n3_init(&link, &m, 40);

    for (i = 0; i < 4000000u && m.cpu.r[7] != HS_LOOP; i++) {
        spce_poll_irq(&m); unsp_step(&m.cpu); spce_tick(&m, 1);
    }
    printf("boot -> 0x823E: %s\n", m.cpu.r[7] == HS_LOOP ? "OK" : "FAIL");
    printf("link 0xBB0A: %s\n", n3_link(&link) ? "OK 0xBBFA" : "FAIL");

    n3_idle(&link);
    n3_wake(&link);

    /* Volume/speed must be sent *after* the stop/idle handshake: the chip's
     * "stop" path (0xC41E..0xC436) resets [0x0001]=0x8000, [0x0002]=0x0C,
     * [0x0003..5]=2.  Sending 0x55 before it (as this probe used to) was a
     * no-op - three different speeds produced byte-identical DAC output.
     * The real NC3000 host also sends 0x44/0x55 right before 0x99 0x21.
     * Speed levels: the host table at $FB16 is {06,09,0C,0F,12}, index 0..4. */
    n3_volume(&link, 8);
    {
        /* Level 2 (value 0x0C) is the project's standard rate: it is the
         * chip's own default (set by the stop/idle routine) and therefore the
         * rate every earlier WAV (made before this stage was fixed) actually
         * used.  N3_SPEED overrides it for listening tests. */
        const char *sp = getenv("N3_SPEED");
        n3_speed(&link, (uint8_t)(sp ? atoi(sp) : 2));
    }
    n3_run_steps(&link, 4000);

    n3_start(&link, (uint8_t)codec);
    printf("0x99 %02X -> [0x04CE]=%04X\n", codec, m.cpu.ram[0x04CE]);
    wait_ram(&link, 0x04CE, (uint16_t)m.cpu.ram[0x04CE], 2000000u);

    printf("mode %d\n", mode);
    if (mode == 26) {
        /* Verify what the decoder actually loads: hook right after the 9-word
         * load (0xA697 calls 0xA6B7, returns to 0xA699) and print [0x04B5..]. */
        static uint8_t strm[1 << 20];
        const char *sf = argc > 4 ? argv[4] : "build/t_f2.vnt";
        FILE *g = fopen(sf, "rb");
        uint32_t slen = g ? (uint32_t)fread(strm, 1, sizeof strm, g) : 0;
        uint32_t frames = slen / 18, k, i, need = 12;
        if (g) fclose(g);
        printf("mode 26: %u frames; watch the decoder's load\n", (unsigned)frames);
        if (!n3_tts_header(&link, 1)) printf("header rejected\n");
        for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        n3_tts_record(&link, 0, (uint8_t)(frames > 255 ? 255 : frames), 0);
        for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        n3_stream1(&link, 18, strm);
        for (k = 0; k < 200 && pcm_n < 2; k++) n3_run_steps(&link, 2000);
        /* fill the ring with frames 0..11 sequentially (linear, no wrap) */
        if (frames > need) frames = need;
        for (k = 0; k < frames; k++)
            for (i = 0; i < 9; i++)
                m.cpu.ram[6 + k * 9 + i] =
                    (uint16_t)(strm[k * 18 + i * 2] |
                               (strm[k * 18 + i * 2 + 1] << 8));
        m.cpu.ram[0x04C0] = 6;
        m.cpu.ram[0x04C8] = (uint16_t)(6 + frames * 9);
        m.cpu.ram[0x04C3] = 9;
        m.cpu.ram[0x04C4] = (uint16_t)(9 * frames);
        m.cpu.ram[0x04C5] = 0;
        m.cpu.ram[0x04C6] = 0;
        {
            uint32_t loads = 0;
            for (k = 0; k < 2000000u && loads < 4; k++) {
                n3_run_steps(&link, 1);
                if (m.cpu.r[7] == 0xA699) {          /* just after the load */
                    printf("  load#%u: [04A2]=%04X [04A3]=%04X  words:",
                           (unsigned)loads, m.cpu.ram[0x04A2],
                           m.cpu.ram[0x04A3]);
                    for (i = 0; i < 9; i++)
                        printf(" %04X", m.cpu.ram[0x04B5 + i]);
                    printf("\n  expect(frame %u):", (unsigned)loads);
                    for (i = 0; i < 9; i++)
                        printf(" %04X", (uint16_t)(strm[loads * 18 + i * 2] |
                               (strm[loads * 18 + i * 2 + 1] << 8)));
                    printf("\n");
                    loads++;
                }
            }
            printf("mode 26 done: %u loads seen, pcm=%u\n", (unsigned)loads,
                   (unsigned)pcm_n);
        }
    } else if (mode == 31) {
        /* Byte-level precise producer (the plan from §4.22): after the engine
         * is up, be the ring producer ourselves at *byte* granularity - poll
         * the decoder's read pointer [0x04C0] and keep ~2 frames queued in
         * RAM[6..0x011E], publishing the end in [0x04C8].  Harvest the
         * firmware's own published samples (transfer stores, 238/frame). */
        static uint8_t strm[1 << 20];
        const char *sf = argc > 4 ? argv[4] : "build/ks100.vnt";
        uint32_t maxn = argc > 6 ? (uint32_t)strtol(argv[6], 0, 0) : 130;
        uint32_t startn = argc > 7 ? (uint32_t)strtol(argv[7], 0, 0) : 40;
        uint32_t lead = argc > 8 ? (uint32_t)strtol(argv[8], 0, 0) : 36;
        const uint32_t base = 6, ring_end = 0x011E;
        FILE *g = fopen(sf, "rb");
        uint32_t slen = g ? (uint32_t)fread(strm, 1, sizeof strm, g) : 0;
        uint32_t frames = slen / 18, k, pos, wr, fed;
        if (g) fclose(g);
        if (frames > maxn) frames = maxn;
        if (startn > frames) startn = frames;
        slen = frames * 18;
        printf("mode 31: %u frames (%u bytes), %u via real packets, lead=%u bytes\n",
               (unsigned)frames, (unsigned)slen, (unsigned)startn, (unsigned)lead);
        if (!n3_tts_header(&link, 1)) printf("header rejected\n");
        for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        n3_tts_record(&link, 0, (uint8_t)(frames > 255 ? 255 : frames), 0);
        for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        {   /* engine start with the real 0x33 schedule */
            uint32_t send = startn * 18, p2 = 0;
            while (p2 < send) {
                uint32_t rest = send - p2;
                for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
                if (rest > 15) { n3_stream2(&link, strm + p2); p2 += 15; }
                else { n3_stream1(&link, (uint16_t)rest, strm + p2); p2 += rest; }
                n3_run_steps(&link, 128);
            }
        }
        printf("  started: 0713=%04X 04C0=%04X 04C8=%04X pcm=%u\n",
               m.cpu.ram[0x0713], m.cpu.ram[0x04C0], m.cpu.ram[0x04C8],
               (unsigned)pcm_n);
        pos = startn * 18;
        wr = m.cpu.ram[0x04C8];
        if (wr < base || wr >= ring_end) wr = base;
        harvest_n = 0;
        harvest_on = 1;
        for (k = 0; k < 4000000u && pos < slen; k++) {
            uint16_t rd = m.cpu.ram[0x04C0];
            uint32_t queued;
            if (rd >= ring_end) { m.cpu.ram[0x04C0] = (uint16_t)base; rd = base; }
            queued = (uint32_t)(uint16_t)(wr - rd);
            fed = 0;
            while (queued < lead && pos < slen) {
                m.cpu.ram[wr] = (uint16_t)strm[pos++];
                if (++wr >= ring_end) wr = base;
                queued++; fed++;
            }
            if (fed) m.cpu.ram[0x04C8] = (uint16_t)wr;
            n3_run_steps(&link, 64);
        }
        {   /* drain so the firmware publishes what it has */
            uint32_t budget = 0, seen = harvest_n, quiet = 0;
            while (budget < 150000000u && quiet < 5000000u) {
                n3_run_steps(&link, 20000);
                budget += 20000;
                if (harvest_n == seen) quiet += 20000; else { seen = harvest_n; quiet = 0; }
            }
        }
        harvest_on = 0;
        printf("mode 31 done: fed=%u/%u harvested=%u (%.1f/frame) 04C0=%04X 0000=%04X\n",
               (unsigned)pos, (unsigned)slen, (unsigned)harvest_n,
               frames ? (double)harvest_n / frames : 0.0,
               m.cpu.ram[0x04C0], m.cpu.ram[0x0000]);
        {
            FILE *w = fopen(wav, "wb");
            if (w) {
                uint32_t rate = 238 * 1000 / 24;      /* 238 samples per 24 ms */
                uint32_t data = harvest_n * 2, riff = 36 + data, j;
                uint8_t h[44];
                memcpy(h, "RIFF", 4); memcpy(h + 4, &riff, 4); memcpy(h + 8, "WAVE", 4);
                memcpy(h + 12, "fmt ", 4);
                j = 16; memcpy(h + 16, &j, 4);
                h[20] = 1; h[21] = 0; h[22] = 1; h[23] = 0;
                memcpy(h + 24, &rate, 4); memcpy(h + 28, &rate, 4);
                h[32] = 2; h[33] = 0; h[34] = 16; h[35] = 0;
                memcpy(h + 36, "data", 4); memcpy(h + 40, &data, 4);
                fwrite(h, 1, 44, w); fwrite(harvest, 2, harvest_n, w); fclose(w);
                printf("wrote %s: %u samples @ %u Hz (%.2f s)\n", wav,
                       (unsigned)harvest_n, (unsigned)rate,
                       rate ? (double)harvest_n / rate : 0.0);
            }
        }
        return 0;
    } else if (mode == 30) {
        /* Harvest-only: run the real protocol (like mode 27) but collect what
         * the firmware *publishes* (the transfer's stores at 0xC0C0/0xC0D2,
         * 238 samples per frame) instead of looking at the DAC.  The playback
         * ring's own timing then cannot matter. */
        static uint8_t strm[1 << 20];
        const char *sf = argc > 4 ? argv[4] : "build/ks100.vnt";
        uint32_t maxn = argc > 6 ? (uint32_t)strtol(argv[6], 0, 0) : 130;
        uint32_t pace = argc > 7 ? (uint32_t)strtol(argv[7], 0, 0) : 736;
        uint32_t last_pcm = 0;
        int perbyte = argc > 9 ? atoi(argv[9]) : 0;   /* one byte per handshake */
        FILE *g = fopen(sf, "rb");
        uint32_t slen = g ? (uint32_t)fread(strm, 1, sizeof strm, g) : 0;
        uint32_t frames = slen / 18, k, pos;
        if (g) fclose(g);
        if (frames > maxn) frames = maxn;
        slen = frames * 18;
        printf("mode 30: %u frames (%u bytes), harvest the published stream\n",
               (unsigned)frames, (unsigned)slen);
        if (!n3_tts_header(&link, 1)) printf("header rejected\n");
        for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        n3_tts_record(&link, 0, (uint8_t)(frames > 255 ? 255 : frames), 0);
        for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        harvest_n = 0;
        harvest_on = 1;
        pos = 0;
        while (pos < slen) {
            uint32_t rest = slen - pos;
            for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
            if (rest > 15) {
                if (perbyte) {
                    n3_send_slow(&link, 0x33);
                    for (k = 0; k < 15; k++) n3_send_slow(&link, strm[pos + k]);
                } else {
                    n3_stream2(&link, strm + pos);
                }
                pos += 15;
            } else {
                if (perbyte) {
                    n3_send_slow(&link, 0x22);
                    n3_send_slow(&link, (uint8_t)rest);
                    for (k = 0; k < rest; k++) n3_send_slow(&link, strm[pos + k]);
                } else {
                    n3_stream1(&link, (uint16_t)rest, strm + pos);
                }
                pos += rest;
            }
            if (pace) {
                uint32_t guard = 0;
                while ((uint32_t)(pcm_n - last_pcm) < pace && guard++ < 200000u)
                    n3_run_steps(&link, 256);
                last_pcm = (uint32_t)pcm_n;
            }
            n3_run_steps(&link, 64);
        }
        {   /* drain like mode 27 does, so the firmware can publish everything */
            uint32_t budget = 0, seen = harvest_n, quiet = 0;
            while (budget < 150000000u && quiet < 5000000u) {
                n3_run_steps(&link, 20000);
                budget += 20000;
                if (harvest_n == seen) quiet += 20000; else { seen = harvest_n; quiet = 0; }
            }
            printf("  drained %u instructions, harvested=%u\n", (unsigned)budget,
                   (unsigned)harvest_n);
        }
        harvest_on = 0;
        printf("mode 30 done: harvested=%u samples (%.1f per frame) tfer=%u\n",
               (unsigned)harvest_n, frames ? (double)harvest_n / frames : 0.0,
               (unsigned)tfer_count);
        printf("  [dec] read_path=%u cache_path=%u (0381=%04X 037F=%04X)\n",
               (unsigned)rd_read_path, (unsigned)rd_cache_path,
               m.cpu.ram[0x0381], m.cpu.ram[0x037F]);
        {
            FILE *w = fopen(wav, "wb");
            if (w) {
                uint32_t rate = frames ? (uint32_t)((double)harvest_n / frames * 1000.0 / 24.0) : 9917;
                uint32_t data = harvest_n * 2, riff = 36 + data, j;
                uint8_t h[44];
                memcpy(h, "RIFF", 4); memcpy(h + 4, &riff, 4); memcpy(h + 8, "WAVE", 4);
                memcpy(h + 12, "fmt ", 4);
                j = 16; memcpy(h + 16, &j, 4);
                h[20] = 1; h[21] = 0; h[22] = 1; h[23] = 0;
                memcpy(h + 24, &rate, 4); memcpy(h + 28, &rate, 4);
                h[32] = 2; h[33] = 0; h[34] = 16; h[35] = 0;
                memcpy(h + 36, "data", 4); memcpy(h + 40, &data, 4);
                fwrite(h, 1, 44, w); fwrite(harvest, 2, harvest_n, w); fclose(w);
                printf("wrote %s: %u samples @ %u Hz (%.2f s)\n", wav,
                       (unsigned)harvest_n, (unsigned)rate,
                       rate ? (double)harvest_n / rate : 0.0);
            }
        }
        return 0;
    } else if (mode == 29) {
        /* Kernel harness (the "s600play" idea): after the engine has been
         * started through the real protocol, decode the remaining frames by
         * calling the codec-4 block decoder 0xD225 ourselves and harvesting the
         * samples its transfer (0xC0BE/0xC0D0, source [0x04D4]) copies out.
         * argv[6]=frames, argv[7]=frames fed as real packets first. */
        static uint8_t strm[1 << 20];
        const char *sf = argc > 4 ? argv[4] : "build/ks100.vnt";
        uint32_t maxn = argc > 6 ? (uint32_t)strtol(argv[6], 0, 0) : 60;
        uint32_t startn = argc > 7 ? (uint32_t)strtol(argv[7], 0, 0) : 60;
        FILE *g = fopen(sf, "rb");
        uint32_t slen = g ? (uint32_t)fread(strm, 1, sizeof strm, g) : 0;
        uint32_t frames = slen / 18, k, i, next, calls = 0, per_frame = 0;
        /* The firmware's ring compaction (0xCB4D, called from the codec
         * dispatch at 0xC692) slides the leftover bytes down to the ring base
         * RAM[6] and resets the decoder's read pointer [0x04C0] = 6.  So a
         * frame must be presented at RAM[6..], not at an arbitrary window. */
        const uint32_t stage = 6;
        if (g) fclose(g);
        if (frames > maxn) frames = maxn;
        if (startn > frames) startn = frames;
        printf("mode 29: %u frames, %u via real packets, then %u x call 0xD225\n",
               (unsigned)frames, (unsigned)startn, (unsigned)(frames - startn));
        if (!n3_tts_header(&link, 1)) printf("header rejected\n");
        for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        n3_tts_record(&link, 0, (uint8_t)(frames > 255 ? 255 : frames), 0);
        for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        {   /* start the engine with the real 0x33 schedule */
            uint32_t send = startn * 18, pos = 0;
            uint32_t pace = argc > 8 ? (uint32_t)strtol(argv[8], 0, 0) : 0;
            uint32_t last = 0;
            while (pos < send) {
                uint32_t rest = send - pos;
                for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
                if (rest > 15) { n3_stream2(&link, strm + pos); pos += 15; }
                else { n3_stream1(&link, (uint16_t)rest, strm + pos); pos += rest; }
                if (pace) {
                    uint32_t guard = 0;
                    while ((uint32_t)(pcm_n - last) < pace && guard++ < 200000u)
                        n3_run_steps(&link, 256);
                    last = (uint32_t)pcm_n;
                }
                n3_run_steps(&link, 128);
            }
        }
        printf("  after start: 0713=%04X 04CE=%04X 04D4=%04X 04CD=%04X 04C2=%04X"
               " pcm=%u\n", m.cpu.ram[0x0713], m.cpu.ram[0x04CE],
               m.cpu.ram[0x04D4], m.cpu.ram[0x04CD], m.cpu.ram[0x04C2],
               (unsigned)pcm_n);
        if (dump_ram_path && argc > 17) dump_ram(dump_ram_path);
        harvest_n = 0;
        memset(w_hist, 0, sizeof w_hist);
        memset(w_hist_pc_n, 0, sizeof w_hist_pc_n);
        for (next = startn; next < frames; next++) {
            uint16_t sp, ret = 0x8200;               /* never executed: sentinel */
            for (i = 0; i < 18; i++)
                m.cpu.ram[stage + i] = (uint16_t)strm[next * 18 + i];
            m.cpu.ram[0x04C0] = (uint16_t)stage;
            m.cpu.ram[0x04C8] = (uint16_t)(stage + 18);
            /* manual JSR 0xD225 (push PC then SR, like the CPU's own call) */
            sp = (uint16_t)(m.cpu.r[0] - 1);
            m.cpu.ram[sp] = ret;
            sp = (uint16_t)(sp - 1);
            m.cpu.ram[sp] = m.cpu.r[6];
            m.cpu.r[0] = sp;
            /* Call the firmware's own block entry 0xC94B: it records the input
             * position in [0x04C7], dispatches to 0xD225 for codec 4, then
             * stores how many bytes the block consumed.  Calling 0xD225直接
             * (as the first version did) skips that bookkeeping. */
            m.cpu.r[7] = 0xC94Bu;
            harvest_on = 1;
            wh_on = 1;                       /* histogram our own decodes */
            for (i = 0; i < 400000u && m.cpu.r[7] != ret; i++)
                n3_run_steps(&link, 1);
            wh_on = 0;
            /* then the publish step (0xC035: sets the source [0x04D4] = 0x0657
             * and runs the transfer) - that is what actually emits the frame's
             * samples, so harvest its stores (pc 0xC0C0/0xC0D2). */
            sp = (uint16_t)(m.cpu.r[0] - 1);
            m.cpu.ram[sp] = 0x8202u;                 /* sentinel */
            sp = (uint16_t)(sp - 1);
            m.cpu.ram[sp] = m.cpu.r[6];
            m.cpu.r[0] = sp;
            {   /* watch the stack pointer: 0xC035 returns with RETF, but its
                 * flow can also jump through tables, so SP is the reliable
                 * "back home" test (the call itself pushed 2 words). */
                uint16_t sp_before = (uint16_t)(m.cpu.r[0] + 2);
                uint32_t first = 0;
            m.cpu.r[7] = 0xC035u;
            for (i = 0; i < 400000u; i++) {
                n3_run_steps(&link, 1);
                if (!first) { first = 1; continue; }
                if (m.cpu.r[0] >= sp_before) break;
            }
            }
            harvest_on = 0;
            calls++;
            if (next == startn) printf("  first frame: %u samples harvested\n",
                                       (unsigned)harvest_n);
        }
        per_frame = calls ? harvest_n / calls : 0;
        printf("mode 29 done: calls=%u harvested=%u (%.1f samples/frame)\n",
               (unsigned)calls, (unsigned)harvest_n, (double)per_frame);
        {   /* where did *our* decode calls write? */
            uint32_t rr;
            printf("--- RAM writes during our 0xD225 calls ---\n");
            for (rr = 0; rr < 0x80; rr++) {
                uint32_t i2;
                if (!w_hist[rr]) continue;
                printf("  %04X-%04X: %6u", (unsigned)(rr << 4),
                       (unsigned)((rr << 4) + 15), (unsigned)w_hist[rr]);
                for (i2 = 0; i2 < w_hist_pc_n[rr]; i2++)
                    printf("  pc=%04X", w_hist_pc[rr][i2]);
                printf("\n");
            }
        }
        wh_on = 0;
        {   /* dump the candidate output regions after the last call: with
             * padding frames they must be (near) silent, with speech they vary */
            uint32_t a2, b2;
            printf("--- RAM 0x0600..0x0700 after the last decode ---\n");
            for (a2 = 0x0600; a2 < 0x0700; a2 += 16) {
                printf("  %04X:", (unsigned)a2);
                for (b2 = 0; b2 < 16; b2++) printf(" %04X", m.cpu.ram[a2 + b2]);
                printf("\n");
            }
        }
        /* write the harvested stream as an 8 kHz WAV */
        {
            FILE *w = fopen(wav, "wb");
            if (w) {
                uint32_t rate = (uint32_t)(per_frame * 1000.0 / 24.0);  /* 24 ms/frame */
                uint32_t data = harvest_n * 2, riff = 36 + data, j;
                uint8_t h[44];
                memcpy(h, "RIFF", 4); memcpy(h + 4, &riff, 4); memcpy(h + 8, "WAVE", 4);
                memcpy(h + 12, "fmt ", 4);
                j = 16; memcpy(h + 16, &j, 4);
                h[20] = 1; h[21] = 0; h[22] = 1; h[23] = 0;
                memcpy(h + 24, &rate, 4); memcpy(h + 28, &rate, 4);
                h[32] = 2; h[33] = 0; h[34] = 16; h[35] = 0;
                memcpy(h + 36, "data", 4); memcpy(h + 40, &data, 4);
                fwrite(h, 1, 44, w);
                fwrite(harvest, 2, harvest_n, w);
                fclose(w);
                printf("wrote %s: %u samples @ %u Hz (%.2f s)\n", wav,
                       (unsigned)harvest_n, (unsigned)rate,
                       rate ? (double)harvest_n / rate : 0.0);
            }
        }
        return 0;
    } else if (mode == 28) {
        /* 2026-09-25 direct-drive: keep the firmware's own decode+playback
         * pipeline but be the ring refiller ourselves, instead of letting the
         * 0x33 packet -> staging -> ring machinery do it (that is where the
         * desync lives).  0xA08F shows the codec-4 decoder reads its input
         * straight through [0x04C0]:
         *      r1 = [0x04C0]; r2 = ds:[r1]; r1 += 1; [0x04C0] = r1
         * and 0xA6B7 assembles the 9 words (= 18 bytes, little endian) of one
         * frame from it.  The ring is RAM[6..0x011E] and [0x04C8] is the end
         * of the valid data (the firmware's own consumer maintains both).
         *
         * argv[6] = frames, argv[7] = frames sent as real packets to start the
         * engine (default 3), argv[8] = frames of lead to keep queued. */
        static uint8_t strm[1 << 20];
        const char *sf = argc > 4 ? argv[4] : "build/ks100.vnt";
        uint32_t maxn = argc > 6 ? (uint32_t)strtol(argv[6], 0, 0) : 131;
        uint32_t startn = argc > 7 ? (uint32_t)strtol(argv[7], 0, 0) : 3;
        const uint32_t base = 6, ring_end = 0x011E;
        FILE *g = fopen(sf, "rb");
        uint32_t slen = g ? (uint32_t)fread(strm, 1, sizeof strm, g) : 0;
        uint32_t frames = slen / 18, k, next, writes = 0;
        if (g) fclose(g);
        if (frames > maxn) frames = maxn;
        printf("mode 28: %u frames, %u as real packets, ring RAM[%u..%u]\n",
               (unsigned)frames, (unsigned)startn, (unsigned)base,
               (unsigned)ring_end);
        if (!n3_tts_header(&link, 1)) printf("header rejected\n");
        for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        n3_tts_record(&link, 0, (uint8_t)(frames > 255 ? 255 : frames), 0);
        for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        /* Start the engine with the *real* schedule (0x33 blocks of 15 bytes,
         * remainder as 0x22 <len>).  An 18-byte 0x22 packet would overflow the
         * 061's 16-byte staging ring into [0x0728]/[0x0729] (see §4.16 B) and
         * kill the playback at the first half-wrap. */
        {
            uint32_t send = (startn < frames ? startn : frames) * 18, pos = 0;
            while (pos < send) {
                uint32_t rest = send - pos;
                for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
                if (rest > 15) { n3_stream2(&link, strm + pos); pos += 15; }
                else { n3_stream1(&link, (uint16_t)rest, strm + pos); pos += rest; }
                n3_run_steps(&link, 128);
            }
            k = startn < frames ? startn : frames;
        }
        printf("  kicked: pcm=%u 0713=%04X 04C0=%04X 04C8=%04X\n",
               (unsigned)pcm_n, m.cpu.ram[0x0713], m.cpu.ram[0x04C0],
               m.cpu.ram[0x04C8]);
        /* Now be the refiller: whenever the decoder has advanced [0x04C0],
         * drop the next frame in front of it. */
        /* Keep a few frames queued ahead of the decoder: [0x04C0] is its read
         * pointer, [0x04C8] the end of the valid data.  Write the next frame at
         * [0x04C8] and publish it; wait while more than 4 frames are queued. */
        next = k;
        {
            uint32_t wr = m.cpu.ram[0x04C8];
            if (wr < base || wr >= ring_end) wr = base;
            for (k = 0; k < 4000000u && next < frames; k++) {
                uint16_t rd = m.cpu.ram[0x04C0];
                uint32_t queued = (uint32_t)(uint16_t)(wr - rd);
                if (queued > 4 * 18) {          /* enough lead already */
                    n3_run_steps(&link, 256);
                    continue;
                }
                {   /* the ring is a *byte* ring: a frame may straddle the wrap */
                    uint32_t i, w = wr;
                    for (i = 0; i < 18; i++) {
                        m.cpu.ram[w] = (uint16_t)strm[next * 18 + i];
                        if (++w >= ring_end) w = base;
                    }
                    wr = w;
                }
                m.cpu.ram[0x04C8] = (uint16_t)wr;
                if (m.cpu.ram[0x04C0] >= ring_end) m.cpu.ram[0x04C0] = (uint16_t)base;
                next++; writes++;
                n3_run_steps(&link, 256);
            }
        }
        for (k = 0; k < 400; k++) n3_run_steps(&link, 20000);
        printf("mode 28 done: pcm=%u frames fed=%u/%u writes=%u 04C0=%04X 04C8=%04X"
               " 0000=%04X\n", (unsigned)pcm_n, (unsigned)next, (unsigned)frames,
               (unsigned)writes, m.cpu.ram[0x04C0], m.cpu.ram[0x04C8],
               m.cpu.ram[0x0000]);
    } else if (mode == 27) {
        /* 2026-09-25: the *real* host transport, straight out of bank 0x0B
         * $9CAA-$9D50: a syllable's data goes out as 15-byte 0x33 blocks while
         * more than 15 bytes remain, then the leftover as 0x22 <len>.  The 061
         * reassembles its 18-byte frames from that stream (the nibble state
         * machine at 0xCD71/0xCD8B).  An 18-byte 0x22 packet - what the earlier
         * probes sent - is NOT what the host emits and overruns the 061's
         * 16-byte staging ring at 0x0718 into the pointer vars [0x0728]. */
        static uint8_t strm[1 << 20];
        const char *sf = argc > 4 ? argv[4] : "build/ks100.vnt";
        uint32_t maxn = argc > 6 ? (uint32_t)strtol(argv[6], 0, 0) : 120;
        /* argv[7]: pace the feed by DAC time.  A 15-byte block is 15/18 of a
         * 24 ms frame, i.e. 736 DAC samples at the S600 playback rate
         * (36.79 kHz).  Without pacing the host outruns the DAC and the
         * decoder eats frames faster than they can be played. */
        uint32_t pace = argc > 7 ? (uint32_t)strtol(argv[7], 0, 0) : 736;
        uint32_t last_pcm = 0;
        uint32_t next_trace = 0;   /* periodic ring-pointer sample */
        /* argv[19]: monitor every N feed iterations (1 iteration = 64
         * instructions) - shows exactly where the pipeline stalls. */
        uint32_t mon_every = argc > 19 ? (uint32_t)strtol(argv[19], 0, 0) : 0;
        uint32_t mon_it = 0;
        /* argv[21]: 1 = send the whole file as raw bytes (the word data in
         * celp_data is not necessarily a multiple of 18), 0 = frame-counted */
        int rawbytes = argc > 21 ? atoi(argv[21]) : 0;
        /* argv[8]: pace the feed by the *decoder's* progress instead of DAC
         * time.  The S600 decode window is tiny ([0x04C0] only ever lives in
         * RAM 6..0x21 in a healthy run, ~2 frames), so the packets must arrive
         * just in time: keep at most this many bytes queued ahead of [0x04C0]. */
        uint32_t lead = argc > 8 ? (uint32_t)strtol(argv[8], 0, 0) : 0;
        uint32_t consumed = 0, prev_rd = 0xFFFF, sent = 0;
        uint32_t busy_seen = 0;     /* how often the chip's ready line held us off */
        FILE *g = fopen(sf, "rb");
        uint32_t slen = g ? (uint32_t)fread(strm, 1, sizeof strm, g) : 0;
        uint32_t frames = slen / 18, k, pos;
        if (g) fclose(g);
        if (frames > maxn) frames = maxn;
        slen = rawbytes ? slen : frames * 18;
        frames = slen / 18;
        printf("mode 27: %u frames (%u bytes) as 0x33 blocks of 15\n",
               (unsigned)frames, (unsigned)slen);
        if (!n3_tts_header(&link, 1)) printf("header rejected\n");
        for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        n3_tts_record(&link, 0, (uint8_t)(frames > 255 ? 255 : frames), 0);
        for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        printf("  [clk] after record: timer_a_data=%04X ctrl=%04X rate=%u Hz\n",
               m.timer_a_data, m.timer_a_ctrl, (unsigned)spce_dac_sample_rate(&m));
        pos = 0;
        while (pos < slen) {
            uint32_t rest = slen - pos;
            if (mon_every && (++mon_it % mon_every) == 0)
                printf("  [mon] it=%u pos=%u 04C0=%04X 04C5=%04X 04C8=%04X"
                       " 0728=%04X 0000=%04X busy=%d pcm=%u dec_reads=%u"
                       " dispatch=%u refill=%u\n", (unsigned)mon_it,
                       (unsigned)pos, m.cpu.ram[0x04C0], m.cpu.ram[0x04C5],
                       m.cpu.ram[0x04C8], m.cpu.ram[0x0728], m.cpu.ram[0x0000],
                       spce_dsp_busy(&m), (unsigned)pcm_n,
                       (unsigned)rd_read_path, (unsigned)hs_c662,
                       (unsigned)hs_c784);
            /* Wait for the chip's ready line for *real* (the real host's byte
             * sender does an unbounded JSR $9E3D): the old 400-iteration cap
             * (25 600 instructions) timed out almost immediately and let the
             * host run ~46x faster than the content rate.  argv[20] overrides
             * the cap. */
            uint32_t wait_cap = argc > 20 ? (uint32_t)strtoul(argv[20], 0, 0) : 2000000u;
            for (k = 0; k < wait_cap && n3_busy(&link); k++) {
                n3_run_steps(&link, 64);
                busy_seen++;
            }
            if (rest > 15) {
                n3_stream2(&link, strm + pos);
                pos += 15;
            } else {
                n3_stream1(&link, (uint16_t)rest, strm + pos);
                pos += rest;
            }
            if (pace) {
                uint32_t guard = 0;
                while ((uint32_t)(pcm_n - last_pcm) < pace && guard++ < 200000u)
                    n3_run_steps(&link, 256);
                last_pcm = (uint32_t)pcm_n;
            }
            {   /* track how many bytes the decoder has taken from [0x04C0] */
                uint16_t rd = m.cpu.ram[0x04C0];
                if (prev_rd != 0xFFFF)
                    consumed += (uint32_t)(int16_t)(rd - prev_rd);
                prev_rd = rd;
            }
            if (lead && consumed + lead < pos) {
                uint32_t guard = 0;
                while (consumed + lead < pos && guard++ < 200000u)
                    n3_run_steps(&link, 256);
            }
            if (mon_every && (++mon_it % mon_every) == 0)
                printf("  [mon] it=%u pos=%u 04C0=%04X 04C5=%04X 04C8=%04X"
                       " 0728=%04X 0000=%04X busy=%d pcm=%u dec_reads=%u"
                       " dispatch=%u refill=%u\n", (unsigned)mon_it,
                       (unsigned)pos, m.cpu.ram[0x04C0], m.cpu.ram[0x04C5],
                       m.cpu.ram[0x04C8], m.cpu.ram[0x0728], m.cpu.ram[0x0000],
                       spce_dsp_busy(&m), (unsigned)pcm_n,
                       (unsigned)rd_read_path, (unsigned)hs_c662,
                       (unsigned)hs_c784);
            if (pcm_n >= next_trace) {
                printf("  [ring] pcm=%7u 04C0=%04X 04C1=%04X 04C5=%04X 04C8=%04X"
                       " 0728=%04X 075A=%04X 0000=%04X\n", (unsigned)pcm_n,
                       m.cpu.ram[0x04C0], m.cpu.ram[0x04C1], m.cpu.ram[0x04C5],
                       m.cpu.ram[0x04C8], m.cpu.ram[0x0728], m.cpu.ram[0x075A],
                       m.cpu.ram[0x0000]);
                next_trace = (uint32_t)pcm_n + 8000u;
            }
            n3_run_steps(&link, 64);
        }
        printf("  [clk] after stream: timer_a_data=%04X ctrl=%04X rate=%u Hz  pcm=%u\n",
               m.timer_a_data, m.timer_a_ctrl,
               (unsigned)spce_dac_sample_rate(&m), (unsigned)pcm_n);
        printf("  [flow] busy observations while feeding = %u (0 = never throttled)\n",
               (unsigned)busy_seen);
        n3_end(&link);
        printf("  [clk] after 0xAA02: timer_a_data=%04X ctrl=%04X rate=%u Hz\n",
               m.timer_a_data, m.timer_a_ctrl, (unsigned)spce_dac_sample_rate(&m));
        printf("mode 27 done: pcm=%u fed=%u/%u 0000=%04X 04C0=%04X 04C5=%04X\n",
               (unsigned)pcm_n, (unsigned)pos, (unsigned)slen,
               m.cpu.ram[0x0000], m.cpu.ram[0x04C0], m.cpu.ram[0x04C5]);
    } else if (mode == 25) {
        /* Same as mode 9 (pure 0x22 streaming) but hold the DAC volume register
         * [0x0001] at a chosen value: the S200 line showed this register sits at
         * 0x8000 (unity) in the emulator, which saturates the output. */
        static uint8_t strm[1 << 20];
        const char *sf = argc > 4 ? argv[4] : "build/t_f2.vnt";
        uint32_t vol = argc > 6 ? (uint32_t)strtol(argv[6], 0, 0) : 0x2000;
        FILE *g = fopen(sf, "rb");
        uint32_t slen = g ? (uint32_t)fread(strm, 1, sizeof strm, g) : 0;
        uint32_t frames = slen / 18, k;
        if (g) fclose(g);
        printf("mode 25: %u frames, volume [0x0001]=%04X\n", (unsigned)frames,
               vol);
        if (!n3_tts_header(&link, 1)) printf("header rejected\n");
        for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        n3_tts_record(&link, 0, (uint8_t)(frames > 255 ? 255 : frames), 0);
        for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        m.cpu.ram[0x0001] = (uint16_t)vol;
        for (k = 0; k < frames; k++) {
            uint32_t j;
            for (j = 0; j < 400 && n3_busy(&link); j++) n3_run_steps(&link, 64);
            m.cpu.ram[0x0001] = (uint16_t)vol;
            n3_stream1(&link, 18, strm + k * 18);
            n3_run_steps(&link, 64);
        }
        for (k = 0; k < 200; k++) {
            m.cpu.ram[0x0001] = (uint16_t)vol;
            n3_run_steps(&link, 20000);
        }
        printf("mode 25 done: pcm=%u 0001=%04X\n", (unsigned)pcm_n,
               m.cpu.ram[0x0001]);
    } else if (mode == 23) {
        /* Paced feeder: 4-frame circular ring at RAM[6..], top it up as the
         * decoder advances [0x04C0].  (mode 22 proved the frame format/bit
         * order are right - the padding frame decodes to silence - so the
         * remaining problem was feeding.) */
        static uint8_t strm[1 << 20];
        const char *sf = argc > 4 ? argv[4] : "build/t_f2.vnt";
        FILE *g = fopen(sf, "rb");
        uint32_t slen = g ? (uint32_t)fread(strm, 1, sizeof strm, g) : 0;
        uint32_t total = slen / 18, k, i, next;
        const uint32_t base = 6, per = 9, slots = 4;
        uint32_t fed = 0;
        /* argv[6]: hold [0x0001] (DAC volume, gain = value/65536) at this value
         * - the S200 line showed the limiter after it is what rails. */
        uint32_t vol = argc > 6 ? (uint32_t)strtol(argv[6], 0, 0) : 0;
        /* argv[7]: 1 = bit-reverse every byte of the *injected* frames before
         * packing.  The firmware's bit reader takes bit0 first, so reversing
         * the bytes makes it see the frame MSB-first - the deciding test for
         * the bit-order question (§4.14 of the S600 spec).  The kick frame
         * (sent as 0x22) is left alone so the engine still starts. */
        int revbits = argc > 7 ? atoi(argv[7]) : 0;
        /* argv[8]/argv[9]: the 0x11 0x03 record's 1st/3rd byte.  The 061 uses
         * them as the staging write pointer ([0x0728] at 0xCD4B), so a record
         * of (0, count, 0) makes the payload land on RAM[0x0000] - clobbering
         * the audio gate word and the volume register!  The handover located
         * the S600 decode ring at RAM[0x9A], so that is the sane default. */
        uint32_t rec_lo = argc > 8 ? (uint32_t)strtol(argv[8], 0, 0) : 0x9A;
        uint32_t rec_hi = argc > 9 ? (uint32_t)strtol(argv[9], 0, 0) : 0x00;
        if (g) fclose(g);
        printf("mode 23: %u frames, ring %u slots of %u words\n",
               (unsigned)total, (unsigned)slots, (unsigned)per);
        if (vol) printf("  holding [0x0001] = %04X (gain %.3f)\n",
                        (unsigned)vol, vol / 65536.0);
        if (revbits) printf("  bit-reversing the injected frames (MSB-first)\n");
        printf("  record 0x11 0x03 <%02X> <cnt> <%02X>  (staging ptr %04X)\n",
               (unsigned)rec_lo, (unsigned)rec_hi,
               (unsigned)(rec_lo | (rec_hi << 8)));
        if (!n3_tts_header(&link, 1)) printf("header rejected\n");
        for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        n3_tts_record(&link, (uint8_t)rec_lo,
                      (uint8_t)(total > 255 ? 255 : total), (uint8_t)rec_hi);
        for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        /* Kick the engine.  An 18-byte 0x22 packet overruns the 061's 16-byte
         * staging ring at 0x0718 and its tail lands on the staging-pointer
         * variables [0x0728]/[0x0729] (see the gate trace below); use the
         * protocol's normal 15-byte 0x33 block instead (argv[10]=0x22 restores
         * the old behaviour for comparison). */
        {
            long kick = argc > 10 ? strtol(argv[10], 0, 0) : 8;
            if (kick == 0x33) {
                n3_stream2(&link, strm);              /* 15-byte 0x33 block */
            } else {
                if (kick <= 0 || kick > 18) kick = 8;
                n3_stream1(&link, (uint16_t)kick, strm);   /* 0x22 <len> */
            }
        }
        for (k = 0; k < 200 && pcm_n < 2; k++) n3_run_steps(&link, 2000);
        printf("  kicked: pcm=%u 0713=%04X\n", (unsigned)pcm_n,
               m.cpu.ram[0x0713]);
        next = 1;
        for (k = 0; k < slots && next + 1 < total; k++, next++) {
            for (i = 0; i < per; i++) {
                uint8_t lo = strm[next * 18 + i * 2];
                uint8_t hi = strm[next * 18 + i * 2 + 1];
                if (revbits) { lo = rev8(lo); hi = rev8(hi); }
                m.cpu.ram[base + k * per + i] =
                    (uint16_t)(lo | (hi << 8));
            }
            fed++;
        }
        m.cpu.ram[0x04C0] = (uint16_t)base;
        m.cpu.ram[0x04C8] = (uint16_t)(base + slots * per);
        m.cpu.ram[0x04C3] = 9;
        m.cpu.ram[0x04C4] = (uint16_t)(9 * total);
        m.cpu.ram[0x04C5] = 0;
        m.cpu.ram[0x04C6] = 0;
        for (k = 0; k < 40000 && next + 1 < total; k++) {
            uint32_t rd, rdslot, wrslot;
            if (vol) m.cpu.ram[0x0001] = (uint16_t)vol;
            n3_run_steps(&link, 500);
            if (pcm_n < 3) continue;
            rd = m.cpu.ram[0x04C0];
            if (rd < base) continue;
            rdslot = ((rd - base) / per) % slots;
            wrslot = (rdslot + 2) % slots;
            if (k % 4 == 0) continue;          /* let two steps pass between writes */
            for (i = 0; i < per; i++)
            {
                uint8_t lo = strm[next * 18 + i * 2];
                uint8_t hi = strm[next * 18 + i * 2 + 1];
                if (revbits) { lo = rev8(lo); hi = rev8(hi); }
                m.cpu.ram[base + wrslot * per + i] =
                    (uint16_t)(lo | (hi << 8));
            }
            next++;
            fed++;
        }
        for (k = 0; k < 60; k++) {
            if (vol) m.cpu.ram[0x0001] = (uint16_t)vol;
            n3_run_steps(&link, 20000);
        }
        printf("mode 23 done: pcm=%u fed=%u/%u 04C0=%04X 04C5=%04X\n",
               (unsigned)pcm_n, (unsigned)fed, (unsigned)total,
               m.cpu.ram[0x04C0], m.cpu.ram[0x04C5]);
    } else if (mode == 22) {
        /* Self-check: the .vnt padding frames at EOF repeat identically and are
         * almost certainly silence.  Feed N copies of the LAST frame; a correct
         * decode must come out quiet.  `argv[6]`: 0 = last frame as-is,
         * 1 = word-bit-reversed, 2 = byte-swapped pairs. */
        static uint8_t strm[1 << 20];
        const char *sf = argc > 4 ? argv[4] : "build/t_f2.vnt";
        int variant = argc > 6 ? atoi(argv[6]) : 0;
        FILE *g = fopen(sf, "rb");
        uint32_t slen = g ? (uint32_t)fread(strm, 1, sizeof strm, g) : 0;
        uint32_t n = 24, k, i;
        uint8_t fr[18];
        if (g) fclose(g);
        if (slen >= 18 + 18 && strm[0] == 0x00) { /* t_f2 is a raw slice */ }
        for (i = 0; i < 18; i++) fr[i] = strm[slen - 18 + i];
        if (variant == 2)
            for (i = 0; i + 1 < 18; i += 2) {
                uint8_t t = fr[i];
                fr[i] = fr[i + 1];
                fr[i + 1] = t;
            }
        printf("mode 22: %u copies of the last frame, variant=%d\n",
               (unsigned)n, variant);
        printf("  frame:");
        for (i = 0; i < 18; i++) printf(" %02X", fr[i]);
        printf("\n");
        if (!n3_tts_header(&link, 1)) printf("header rejected\n");
        for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        n3_tts_record(&link, 0, (uint8_t)n, 0);
        for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        n3_stream1(&link, 18, fr);
        for (k = 0; k < 200 && pcm_n < 2; k++) n3_run_steps(&link, 2000);
        printf("  kicked: pcm=%u 0713=%04X\n", (unsigned)pcm_n,
               m.cpu.ram[0x0713]);
        for (k = 0; k < n; k++)
            for (i = 0; i < 9; i++) {
                uint16_t w = (uint16_t)(fr[i * 2] | (fr[i * 2 + 1] << 8));
                uint16_t r = 0;
                int b;
                if (variant == 1) {
                    for (b = 0; b < 16; b++)
                        if (w & (1u << b)) r |= (uint16_t)(1u << (15 - b));
                } else {
                    r = w;
                }
                m.cpu.ram[6 + k * 9 + i] = r;
            }
        m.cpu.ram[0x04C0] = 6;
        m.cpu.ram[0x04C8] = (uint16_t)(6 + n * 9);
        m.cpu.ram[0x04C3] = 9;
        m.cpu.ram[0x04C4] = (uint16_t)(9 * n);
        m.cpu.ram[0x04C5] = 0;
        m.cpu.ram[0x04C6] = 0;
        for (k = 0; k < 600; k++) n3_run_steps(&link, 20000);
        printf("mode 22 done: pcm=%u 04C5=%04X\n", (unsigned)pcm_n,
               m.cpu.ram[0x04C5]);
    } else if (mode == 21) {
        /* Decisive test for the bit order: 0xA706 consumes LSB-first, so feeding
         * each 16-bit word BIT-REVERSED is exactly equivalent to the decoder
         * reading MSB-first.  Everything else identical to mode 19. */
        static uint8_t strm[1 << 20];
        const char *sf = argc > 4 ? argv[4] : "build/ks100.vnt";
        uint32_t maxn = argc > 6 ? (uint32_t)strtol(argv[6], 0, 0) : 24;
        FILE *g = fopen(sf, "rb");
        uint32_t slen = g ? (uint32_t)fread(strm, 1, sizeof strm, g) : 0;
        uint32_t frames = slen / 18, k, i, n;
        if (g) fclose(g);
        if (frames > maxn) frames = maxn;
        if (frames > 28) frames = 28;
        n = frames;
        printf("mode 21: %u frames, each word bit-reversed (== MSB-first)\n",
               (unsigned)n);
        if (!n3_tts_header(&link, 1)) printf("header rejected\n");
        for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        n3_tts_record(&link, 0, (uint8_t)(n > 255 ? 255 : n), 0);
        for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        n3_stream1(&link, 18, strm);
        for (k = 0; k < 200 && pcm_n < 2; k++) n3_run_steps(&link, 2000);
        printf("  kicked: pcm=%u 0713=%04X\n", (unsigned)pcm_n,
               m.cpu.ram[0x0713]);
        for (k = 0; k < n; k++)
            for (i = 0; i < 9; i++) {
                uint16_t w = (uint16_t)(strm[k * 18 + i * 2] |
                                        (strm[k * 18 + i * 2 + 1] << 8));
                uint16_t r = 0;
                int b;
                for (b = 0; b < 16; b++)
                    if (w & (1u << b)) r |= (uint16_t)(1u << (15 - b));
                m.cpu.ram[6 + k * 9 + i] = r;
            }
        m.cpu.ram[0x04C0] = 6;
        m.cpu.ram[0x04C8] = (uint16_t)(6 + n * 9);
        m.cpu.ram[0x04C3] = 9;
        m.cpu.ram[0x04C4] = (uint16_t)(9 * n);
        m.cpu.ram[0x04C5] = 0;
        m.cpu.ram[0x04C6] = 0;
        printf("  ring[6]=%04X ring[7]=%04X\n", m.cpu.ram[6], m.cpu.ram[7]);
        for (k = 0; k < 600; k++) n3_run_steps(&link, 20000);
        printf("mode 21 done: pcm=%u 04C5=%04X\n", (unsigned)pcm_n,
               m.cpu.ram[0x04C5]);
    } else if (mode == 20) {
        /* Same as mode 19 but bit-reverse every byte before handing it over:
         * the PC-side .vnt may store bits MSB-first while 0xA706 of the DSP
         * consumes them LSB-first. */
        static uint8_t strm[1 << 20];
        static const uint8_t rev[16] = { 0, 8, 4, 12, 2, 10, 6, 14,
                                         1, 9, 5, 13, 3, 11, 7, 15 };
        const char *sf = argc > 4 ? argv[4] : "build/ks100.vnt";
        uint32_t maxn = argc > 6 ? (uint32_t)strtol(argv[6], 0, 0) : 24;
        FILE *g = fopen(sf, "rb");
        uint32_t slen = g ? (uint32_t)fread(strm, 1, sizeof strm, g) : 0;
        uint32_t frames = slen / 18, k, i, n;
        if (g) fclose(g);
        for (k = 0; k < slen; k++)                 /* bit-reverse in place */
            strm[k] = (uint8_t)((rev[strm[k] & 15] << 4) | rev[strm[k] >> 4]);
        if (frames > maxn) frames = maxn;
        if (frames > 28) frames = 28;
        n = frames;
        printf("mode 20: %u frames, bit-reversed, ring RAM[6..%u]\n",
               (unsigned)n, 6 + n * 9);
        if (!n3_tts_header(&link, 1)) printf("header rejected\n");
        for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        n3_tts_record(&link, 0, (uint8_t)(n > 255 ? 255 : n), 0);
        for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        n3_stream1(&link, 18, strm);
        for (k = 0; k < 200 && pcm_n < 2; k++) n3_run_steps(&link, 2000);
        printf("  kicked: pcm=%u 0713=%04X\n", (unsigned)pcm_n,
               m.cpu.ram[0x0713]);
        for (k = 0; k < n; k++)
            for (i = 0; i < 9; i++)
                m.cpu.ram[6 + k * 9 + i] =
                    (uint16_t)(strm[k * 18 + i * 2] |
                               (strm[k * 18 + i * 2 + 1] << 8));
        m.cpu.ram[0x04C0] = 6;
        m.cpu.ram[0x04C8] = (uint16_t)(6 + n * 9);
        m.cpu.ram[0x04C3] = 9;
        m.cpu.ram[0x04C4] = (uint16_t)(9 * n);
        m.cpu.ram[0x04C5] = 0;
        m.cpu.ram[0x04C6] = 0;
        printf("  ring[6]=%04X ring[7]=%04X\n", m.cpu.ram[6], m.cpu.ram[7]);
        for (k = 0; k < 600; k++) n3_run_steps(&link, 20000);
        printf("mode 20 done: pcm=%u 04C5=%04X\n", (unsigned)pcm_n,
               m.cpu.ram[0x04C5]);
    } else if (mode == 19) {
        /* Route A: kick the audio engine with ONE 0x22 frame, then bypass the
         * (missing) staging->ring consumer by filling the decode ring RAM[6..]
         * ourselves.  Ring stays below 0x010A so we don't clobber the FIQ vars. */
        static uint8_t strm[1 << 20];
        const char *sf = argc > 4 ? argv[4] : "build/ks100.vnt";
        uint32_t maxn = argc > 6 ? (uint32_t)strtol(argv[6], 0, 0) : 24;
        FILE *g = fopen(sf, "rb");
        uint32_t slen = g ? (uint32_t)fread(strm, 1, sizeof strm, g) : 0;
        uint32_t frames = slen / 18, k, i, n;
        if (g) fclose(g);
        if (frames > maxn) frames = maxn;
        if (frames > 28) frames = 28;
        n = frames;
        printf("mode 19: %u frames, ring RAM[6..%u]\n", (unsigned)n,
               6 + n * 9);
        if (!n3_tts_header(&link, 1)) printf("header rejected\n");
        for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        n3_tts_record(&link, 0, (uint8_t)(n > 255 ? 255 : n), 0);
        for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        printf("  after record: 04CE=%04X 0713=%04X\n", m.cpu.ram[0x04CE],
               m.cpu.ram[0x0713]);
        n3_stream1(&link, 18, strm);              /* ① kick the engine */
        for (k = 0; k < 200 && pcm_n < 2; k++) n3_run_steps(&link, 2000);
        printf("  kicked: pcm=%u 0713=%04X 04C0=%04X\n", (unsigned)pcm_n,
               m.cpu.ram[0x0713], m.cpu.ram[0x04C0]);
        for (k = 0; k < n; k++)                   /* ② fill the decode ring */
            for (i = 0; i < 9; i++)
                m.cpu.ram[6 + k * 9 + i] =
                    (uint16_t)(strm[k * 18 + i * 2] |
                               (strm[k * 18 + i * 2 + 1] << 8));
        m.cpu.ram[0x04C0] = 6;
        m.cpu.ram[0x04C8] = (uint16_t)(6 + n * 9);
        m.cpu.ram[0x04C3] = 9;
        m.cpu.ram[0x04C4] = (uint16_t)(9 * n);
        m.cpu.ram[0x04C5] = 0;
        m.cpu.ram[0x04C6] = 0;
        printf("  ring[6]=%04X ring[7]=%04X (frame0 %02X %02X %02X %02X)\n",
               m.cpu.ram[6], m.cpu.ram[7], strm[0], strm[1], strm[2], strm[3]);
        for (k = 0; k < 600; k++) n3_run_steps(&link, 20000);
        printf("mode 19 done: pcm=%u 04C0=%04X 04C5=%04X 04C8=%04X 0713=%04X\n",
               (unsigned)pcm_n, m.cpu.ram[0x04C0], m.cpu.ram[0x04C5],
               m.cpu.ram[0x04C8], m.cpu.ram[0x0713]);
    } else if (mode == 18) {
        /* Combine what the two earlier modes proved separately:
         *   - a 0x22 stream is what starts the audio engine (mode 9/17)
         *   - the decoder reads the ring at RAM[6..] (mode 15, DS=0)
         *   - 0x22 packs the frame into staging at [0x0728] (mode 13/14)
         * So: stream the frame, then copy the 9 words the packer just wrote
         * into RAM[6+9k] and advance the ring end [0x04C8]. */
        static uint8_t strm[1 << 20];
        const char *sf = argc > 4 ? argv[4] : "build/ks100.vnt";
        FILE *g = fopen(sf, "rb");
        uint32_t slen = g ? (uint32_t)fread(strm, 1, sizeof strm, g) : 0;
        uint32_t frames = slen / 18, k, i;
        if (g) fclose(g);
        printf("mode 18: %u frames (stream + relocate into RAM[6])\n",
               (unsigned)frames);
        if (!n3_tts_header(&link, 1)) printf("header rejected\n");
        for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        n3_tts_record(&link, 0, (uint8_t)(frames > 255 ? 255 : frames), 0);
        for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        m.cpu.ram[0x04C3] = 9;                 /* ring capacity unit */
        m.cpu.ram[0x04C4] = (uint16_t)(9 * frames);
        printf("  after record: 04CE=%04X 0713=%04X 04C0=%04X 0728=%04X\n",
               m.cpu.ram[0x04CE], m.cpu.ram[0x0713], m.cpu.ram[0x04C0],
               m.cpu.ram[0x0728]);
        for (k = 0; k < frames; k++) {
            uint32_t j;
            uint16_t wp;
            for (j = 0; j < 400 && n3_busy(&link); j++) n3_run_steps(&link, 64);
            n3_stream1(&link, 18, strm + k * 18);
            for (j = 0; j < 40; j++) n3_run_steps(&link, 64);   /* let it pack */
            /* locate the freshly packed frame: its first word is unique enough */
            {
                uint16_t w0 = (uint16_t)(strm[k * 18] | (strm[k * 18 + 1] << 8));
                uint16_t at = 0;
                for (i = 0x9A; i < 0x200; i++)
                    if (m.cpu.ram[i] == w0 &&
                        m.cpu.ram[i + 1] ==
                        (uint16_t)(strm[k * 18 + 2] | (strm[k * 18 + 3] << 8))) {
                        at = (uint16_t)i;
                        break;
                    }
                if (at)
                    for (i = 0; i < 9; i++)
                        m.cpu.ram[6 + k * 9 + i] = m.cpu.ram[at + i];
                if (k == 0 || !at)
                    printf("  frame%u: packed at %04X (found=%d) -> ring6=%04X"
                           "\n", (unsigned)k, at, at ? 1 : 0, m.cpu.ram[6]);
            }
            wp = m.cpu.ram[0x0728];
            m.cpu.ram[0x04C8] = (uint16_t)(6 + (k + 1) * 9);
            if (k == 0)
                printf("  frame0: wp=%04X -> ring6=%04X ring7=%04X"
                       " (frame bytes %02X %02X %02X %02X)\n", wp,
                       m.cpu.ram[6], m.cpu.ram[7], strm[0], strm[1], strm[2],
                       strm[3]);
            if (k == 0) {
                printf("  staging dump 0x9A..0xBA:");
                for (j = 0; j < 0x21; j++)
                    printf(" %04X", m.cpu.ram[0x9A + j]);
                printf("\n  want:");
                for (j = 0; j < 9; j++)
                    printf(" %04X", (uint16_t)(strm[j * 2] |
                           (strm[j * 2 + 1] << 8)));
                printf("\n");
            }
        }
        for (k = 0; k < 400; k++) n3_run_steps(&link, 20000);
        printf("mode 18 done: pcm=%u 04C0=%04X 04C5=%04X 04C8=%04X 0713=%04X\n",
               (unsigned)pcm_n, m.cpu.ram[0x04C0], m.cpu.ram[0x04C5],
               m.cpu.ram[0x04C8], m.cpu.ram[0x0713]);
    } else if (mode == 17) {
        /* mode 9 activates the codec path (0x11 header+record) but the payload
         * lands away from the decode ring; mode 10 injects into RAM[6..] but
         * never activates.  Do both: activate, then inject, then let the FIQ run. */
        static uint8_t strm[1 << 20];
        const char *sf = argc > 4 ? argv[4] : "build/ks100.vnt";
        FILE *g = fopen(sf, "rb");
        uint32_t slen = g ? (uint32_t)fread(strm, 1, sizeof strm, g) : 0;
        uint32_t frames = slen / 18, k, i;
        if (g) fclose(g);
        printf("mode 17: %u frames -> RAM[6], activated via 0x11\n",
               (unsigned)frames);
        if (!n3_tts_header(&link, 1)) printf("header rejected\n");
        for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        n3_tts_record(&link, 0, (uint8_t)(frames > 255 ? 255 : frames), 0);
        for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        printf("  after record: 04CE=%04X 0713=%04X 04C0=%04X\n",
               m.cpu.ram[0x04CE], m.cpu.ram[0x0713], m.cpu.ram[0x04C0]);
        for (k = 0; k < frames; k++)
            for (i = 0; i < 9; i++)
                m.cpu.ram[6 + k * 9 + i] =
                    (uint16_t)(strm[k * 18 + i * 2] |
                               (strm[k * 18 + i * 2 + 1] << 8));
        m.cpu.ram[0x04C3] = 9;                       /* capacity per frame */
        m.cpu.ram[0x04C4] = 9 * 8;
        printf("  injected; ring[6]=%04X ring[7]=%04X\n",
               m.cpu.ram[6], m.cpu.ram[7]);
        for (k = 0; k < 400; k++) n3_run_steps(&link, 20000);
        printf("mode 17 done: pcm=%u 04C0=%04X 04C5=%04X 0713=%04X\n",
               (unsigned)pcm_n, m.cpu.ram[0x04C0], m.cpu.ram[0x04C5],
               m.cpu.ram[0x0713]);
    } else if (mode == 16) {
        /* DS=0 confirmed, so the decode ring really is RAM[6..] while the 0x22
         * packing defaults to [0x0728] = 0x072A.  Point the packer at the decode
         * ring before每 frame so the decoder reads exactly the frame we sent. */
        static uint8_t strm[1 << 20];
        const char *sf = argc > 4 ? argv[4] : "build/ks100.vnt";
        FILE *g = fopen(sf, "rb");
        uint32_t slen = g ? (uint32_t)fread(strm, 1, sizeof strm, g) : 0;
        uint32_t frames = slen / 18, k;
        if (g) fclose(g);
        printf("mode 16: %u frames, packer -> decode ring@6\n", (unsigned)frames);
        if (!n3_tts_header(&link, 1)) printf("header rejected\n");
        for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        n3_tts_record(&link, 0, (uint8_t)(frames > 255 ? 255 : frames), 0);
        for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        printf("  after record: 04CE=%04X 04C0=%04X 0728=%04X\n",
               m.cpu.ram[0x04CE], m.cpu.ram[0x04C0], m.cpu.ram[0x0728]);
        for (k = 0; k < 400; k++) n3_run_steps(&link, 200);
        m.cpu.ram[0x0727] = 2;          /* next byte starts a word */
        for (k = 0; k < frames; k++) {
            uint32_t j;
            m.cpu.ram[0x0728] = 6;      /* pack straight into the decode ring */
            m.cpu.ram[0x0727] = 2;
            for (j = 0; j < 400 && n3_busy(&link); j++) n3_run_steps(&link, 64);
            n3_stream1(&link, 18, strm + k * 18);
            n3_run_steps(&link, 64);
        }
        for (k = 0; k < 400; k++) n3_run_steps(&link, 20000);
        printf("mode 16 done: pcm=%u 04C0=%04X 04C5=%04X 0728=%04X 0713=%04X\n",
               (unsigned)pcm_n, m.cpu.ram[0x04C0], m.cpu.ram[0x04C5],
               m.cpu.ram[0x0728], m.cpu.ram[0x0713]);
    } else if (mode == 15) {
        /* Capture the state at the instruction that does the ring read
         * (0xA09B: r2 = ds:[r1], right after r1 = [0x04C0] at 0xA099). */
        static uint8_t strm[1 << 16];
        const char *sf = argc > 4 ? argv[4] : "build/ks100.vnt";
        FILE *g = fopen(sf, "rb");
        uint32_t slen = g ? (uint32_t)fread(strm, 1, sizeof strm, g) : 0;
        uint32_t k, hits = 0;
        if (g) fclose(g);
        printf("mode 15: stream 2 frames\n");
        for (k = 0; k < 600 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        n3_tts_header(&link, 1);                 /* same activation as mode 9 */
        for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        n3_tts_record(&link, 0, 2, 0);
        for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        printf("  after record: 04CE=%04X\n", m.cpu.ram[0x04CE]);
        n3_stream1(&link, 18, strm);
        n3_stream1(&link, 18, strm + 18);
        for (k = 0; k < 3000000u && hits < 8; k++) {
            n3_run_steps(&link, 1);       /* keeps audio_pace() alive */
            if (m.cpu.r[7] == 0xA09B) {
                uint16_t a = m.cpu.ram[0x04C0];
                printf("  hit: sr=%04X ds=%02X [04C0]=%04X -> addr=%06X"
                       "  ram6=%04X ramb0=%04X ramaa=%04X 0728=%04X\n",
                       m.cpu.r[6], (m.cpu.r[6] >> 10) & 0x3F, a,
                       (((m.cpu.r[6] >> 10) & 0x3F) << 16) | a,
                       m.cpu.ram[6], m.cpu.ram[0xB0], m.cpu.ram[0xAA],
                       m.cpu.ram[0x0728]);
                hits++;
            }
        }
        printf("mode 15 done: %u hits, pcm=%u\n", (unsigned)hits,
               (unsigned)pcm_n);
    } else if (mode == 14) {
        /* Verify the ring packing: send ONE 18-byte frame and compare the ring
         * words with b[2i] | (b[2i+1]<<8), which is what 0xCD71 does. */
        static uint8_t strm[1 << 16];
        const char *sf = argc > 4 ? argv[4] : "build/ks100.vnt";
        FILE *g = fopen(sf, "rb");
        uint32_t slen = g ? (uint32_t)fread(strm, 1, sizeof strm, g) : 0;
        int lead = argc > 6 ? atoi(argv[6]) : 0;   /* extra leading bytes */
        uint8_t buf[32];
        uint32_t i, k;
        int bad = 0;
        if (g) fclose(g);
        for (i = 0; i < 18; i++) buf[lead + i] = strm[i];
        for (i = 0; i < (uint32_t)lead; i++) buf[i] = 0x5A;
        printf("mode 14: frame0 =");
        for (i = 0; i < 18; i++) printf(" %02X", strm[i]);
        printf("  (lead=%d) 0716=%04X 0727=%04X 0728=%04X\n", lead,
               m.cpu.ram[0x0716], m.cpu.ram[0x0727], m.cpu.ram[0x0728]);
        for (k = 0; k < 300 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        n3_stream1(&link, (uint16_t)(18 + lead), buf);
        for (k = 0; k < 300; k++) n3_run_steps(&link, 400);
        printf("  ring 0x9A..0xAA:");
        for (k = 0; k < 17; k++) printf(" %04X", m.cpu.ram[0x9A + k]);
        printf("\n  expected word i = b[2i]|b[2i+1]<<8:\n   ");
        for (i = 0; i + 1 < 18; i += 2) {
            uint16_t want = (uint16_t)(strm[i] | (strm[i + 1] << 8));
            printf(" %04X", want);
        }
        printf("\n  compare (off = ring word - expected):");
        for (i = 0; i + 1 < 18; i += 2) {
            uint16_t want = (uint16_t)(strm[i] | (strm[i + 1] << 8));
            int found = -1;
            for (k = 6; k < 17; k++)
                if (m.cpu.ram[0x9A + k] == want) { found = (int)k - 6; break; }
            printf(" %d", found);
            if (found < 0) bad++;
        }
        printf("\n  words not found: %d   0716=%04X 0727=%04X 0728=%04X"
               " 0715=%04X\n", bad, m.cpu.ram[0x0716], m.cpu.ram[0x0727],
               m.cpu.ram[0x0728], m.cpu.ram[0x0715]);
        printf("  staging 0x072A:");
        for (k = 0; k < 14; k++) printf(" %04X", m.cpu.ram[0x072A + k]);
        printf("\n  dec ring 0x009A:");
        for (k = 0; k < 22; k++) printf(" %04X", m.cpu.ram[0x9A + k]);
        printf("\n  match staging:");
        for (i = 0; i + 1 < 18; i += 2)
            printf(" %s", m.cpu.ram[0x072A + i / 2] ==
                   (uint16_t)(strm[i] | (strm[i + 1] << 8)) ? "Y" : "n");
        printf("\n  match decring:");
        for (i = 0; i + 1 < 18; i += 2)
            printf(" %s", m.cpu.ram[0x9A + 6 + i / 2] ==
                   (uint16_t)(strm[i] | (strm[i + 1] << 8)) ? "Y" : "n");
        printf("\n");
    } else if (mode == 13) {
        /* Precise byte->ring mapping: send 36 distinct bytes (two frames) and
         * dump the ring bytes in order, so the offset/word packing is exact. */
        uint8_t pl[36];
        uint32_t q, k;
        int len = argc > 6 ? atoi(argv[6]) : 36;
        if (len > 36) len = 36;
        for (q = 0; q < 36; q++) pl[q] = (uint8_t)(0x10 + q);   /* 10..33 */
        printf("mode 13: sending %d bytes:", len);
        for (q = 0; q < (uint32_t)len; q++) printf(" %02X", pl[q]);
        printf("\n");
        for (k = 0; k < 300 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        n3_stream1(&link, (uint16_t)len, pl);
        for (k = 0; k < 300; k++) n3_run_steps(&link, 400);
        printf("  ring bytes from RAM[0x009A] (offsets 0..0x2B -> ram 9A..C5):\n   ");
        for (q = 0; q < 0x2C; q++) {
            if ((q % 0x0C) == 0 && q) printf("\n   ");
            printf("%02X/%02X ", m.cpu.ram[0x9A + q] & 0xFF,
                   (m.cpu.ram[0x9A + q] >> 8) & 0xFF);
        }
        printf("\n  ptrs: 04C0=%04X 04C8=%04X 075A=%04X 0728=%04X 0000=%04X\n",
               m.cpu.ram[0x04C0], m.cpu.ram[0x04C8], m.cpu.ram[0x075A],
               m.cpu.ram[0x0728], m.cpu.ram[0x0000]);
    } else if (mode == 12) {
        /* mode 11 showed a 0x22 payload lands at RAM[0x00A0] (9 words = one
         * frame), while the decoder's read pointer [0x04C0] sits at 6.  So
         * stream the frames, then point the decoder at the data. */
        static uint8_t strm[1 << 20];
        const char *sf = argc > 4 ? argv[4] : "build/ks100.vnt";
        uint32_t base = argc > 6 ? (uint32_t)strtol(argv[6], 0, 0) : 0x00A0;
        FILE *g = fopen(sf, "rb");
        uint32_t slen = g ? (uint32_t)fread(strm, 1, sizeof strm, g) : 0;
        uint32_t frames = slen / 18, k;
        if (g) fclose(g);
        printf("mode 12: %u frames, base=%04X\n", (unsigned)frames, base);
        for (k = 0; k < frames; k++) {
            uint32_t j;
            for (j = 0; j < 400 && n3_busy(&link); j++) n3_run_steps(&link, 64);
            n3_stream1(&link, 18, strm + k * 18);
            n3_run_steps(&link, 64);
        }
        printf("streamed: 04C0=%04X 04C8=%04X 075A=%04X 0728=%04X\n",
               m.cpu.ram[0x04C0], m.cpu.ram[0x04C8], m.cpu.ram[0x075A],
               m.cpu.ram[0x0728]);
        {
            int q;
            printf("  ram %04X..: ", base);
            for (q = (int)base; q < (int)base + 18; q++)
                printf("%04X ", m.cpu.ram[q]);
            printf("\n");
        }
        m.cpu.ram[0x04CE] = 4;
        m.cpu.ram[0x0713] = 0x14;
        m.cpu.ram[0x04C0] = (uint16_t)base;          /* read pointer */
        m.cpu.ram[0x04C8] = (uint16_t)base;          /* end */
        m.cpu.ram[0x04C5] = 0;
        m.cpu.ram[0x04C6] = 0;
        m.cpu.ram[0x04C3] = 9;
        m.cpu.ram[0x04C4] = (uint16_t)(9 * frames > 0xFFFF ? 0xFFFF : 9 * frames);
        for (k = 0; k < 400; k++) n3_run_steps(&link, 20000);
        printf("mode 12 done: pcm=%u 04C0=%04X 04C5=%04X 0790=%04X 0713=%04X\n",
               (unsigned)pcm_n, m.cpu.ram[0x04C0], m.cpu.ram[0x04C5],
               m.cpu.ram[0x0790], m.cpu.ram[0x0713]);
    } else if (mode == 11) {
        /* Where does a 0x22 payload actually land?  Send one frame filled with
         * a marker and then scan the whole 2K-word RAM for it. */
        uint8_t mark[18];
        uint32_t q, k;
        int hits = 0;
        for (q = 0; q < 18; q++) mark[q] = (uint8_t)(0xA0 + (q & 0x0F));
        printf("mode 11: probing where a 0x22 payload goes\n  payload:");
        for (q = 0; q < 18; q++) printf(" %02X", mark[q]);
        printf("\n");
        for (k = 0; k < 300 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        n3_stream1(&link, 18, mark);
        for (k = 0; k < 300; k++) n3_run_steps(&link, 400);
        printf("  ram scan (words 0x0000-0x07FF) for the marker bytes:\n");
        for (q = 0; q < 0x0800; q++) {
            uint16_t v = m.cpu.ram[q];
            if ((v & 0xF0F0) == 0xA0A0 || (v & 0xFF00) == 0xA000 ||
                (v & 0x00FF) == 0x00A0) {
                if (hits < 24)
                    printf("    ram[%04X] = %04X\n", q, v);
                hits++;
            }
        }
        printf("  %d candidate words\n", hits);
        printf("  ptrs: 04C0=%04X 04C8=%04X 04C3=%04X 04C4=%04X 075A=%04X"
               " 0000=%04X\n", m.cpu.ram[0x04C0], m.cpu.ram[0x04C8],
               m.cpu.ram[0x04C3], m.cpu.ram[0x04C4], m.cpu.ram[0x075A],
               m.cpu.ram[0x0000]);
    } else if (mode == 10) {
        /* Direct injection: from the firmware, the codec-4 ring starts at RAM
         * word 6 (0xC524: [0x04C0]=6, [0x04C8]=6, read pointer/end), and the
         * per-frame decode (0xD225) reads the record table at 0x072B via
         * [0x078E]/[0x078F]/[0x0790].  Put the .vnt frames straight into RAM[6]
         * (9 words per frame) and let the decode service consume them. */
        static uint8_t strm[1 << 20];
        const char *sf = argc > 4 ? argv[4] : "build/ks100.vnt";
        FILE *g = fopen(sf, "rb");
        uint32_t slen = g ? (uint32_t)fread(strm, 1, sizeof strm, g) : 0;
        uint32_t frames = slen / 18, k, i;
        if (g) fclose(g);
        printf("mode 10: %s -> %u frames, ring at RAM[6]\n", sf, (unsigned)frames);
        for (k = 0; k < frames; k++)
            for (i = 0; i < 9; i++)
                m.cpu.ram[6 + k * 9 + i] =
                    (uint16_t)(strm[k * 18 + i * 2] |
                               (strm[k * 18 + i * 2 + 1] << 8));
        m.cpu.ram[0x04CE] = 4;              /* codec 4 */
        m.cpu.ram[0x0713] = 0x14;           /* the init 0xC8DE would do */
        m.cpu.ram[0x04C0] = 6;              /* read pointer   */
        m.cpu.ram[0x04C8] = 6 + (uint16_t)(frames * 9);  /* ring end */
        m.cpu.ram[0x04C7] = 0;
        m.cpu.ram[0x078E] = 0x072B;         /* record table pointer */
        m.cpu.ram[0x078F] = 1;              /* number of records    */
        m.cpu.ram[0x0790] = 0;              /* frame counter        */
        m.cpu.ram[0x0791] = 0;
        m.cpu.ram[0x0792] = 0x3C;
        m.cpu.ram[0x072B] = 0x0000;         /* record: field0        */
        m.cpu.ram[0x072C] = (uint16_t)frames;  /* record: frames     */
        m.cpu.ram[0x072D] = 0x0000;         /* record: flag          */
        for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        n3_start(&link, 0x21);
        printf("mode 10 injected: 04CE=%04X 0713=%04X 04C0=%04X 04C8=%04X\n",
               m.cpu.ram[0x04CE], m.cpu.ram[0x0713], m.cpu.ram[0x04C0],
               m.cpu.ram[0x04C8]);
        for (k = 0; k < 400; k++) n3_run_steps(&link, 20000);
        printf("mode 10 done: pcm=%u 04C0=%04X 04C5=%04X 04C6=%04X 0790=%04X"
               " 0713=%04X\n", (unsigned)pcm_n, m.cpu.ram[0x04C0],
               m.cpu.ram[0x04C5], m.cpu.ram[0x04C6], m.cpu.ram[0x0790],
               m.cpu.ram[0x0713]);
    } else if (mode == 9) {
        /* 2026-09-24: from the 061 firmware disassembly (docs\NC3000_S600规范.md
         * §4.2) the codec-4 decoder reads NINE 16-bit words per frame, i.e. the
         * .vnt's 18 bytes verbatim, low byte first, and consumes each byte's
         * bits starting at bit0.  So feed whole 18-byte frames: one 0x11 0x03
         * record describing the syllable, then the frames via 0x22/len (0x33 is
         * a fixed 15 bytes and therefore cannot carry a frame). */
        static uint8_t strm[1 << 20];
        const char *sf = argc > 4 ? argv[4] : "build/ks100.vnt";
        FILE *g = fopen(sf, "rb");
        uint32_t slen = g ? (uint32_t)fread(strm, 1, sizeof strm, g) : 0;
        uint32_t frames = slen / 18, k;
        if (g) fclose(g);
        printf("mode 9: %s -> %u frames of 18 bytes\n", sf, (unsigned)frames);
        if (!n3_tts_header(&link, 1)) printf("header rejected\n");
        for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
        n3_tts_record(&link, 0, (uint8_t)(frames > 255 ? 255 : frames), 0);
        n3_run_steps(&link, 128);
        printf("after record: 04CE=%04X 0713=%04X 04C3=%04X 04C4=%04X\n",
               m.cpu.ram[0x04CE], m.cpu.ram[0x0713], m.cpu.ram[0x04C3],
               m.cpu.ram[0x04C4]);
        for (k = 0; k < frames; k++) {
            uint32_t j;
            for (j = 0; j < 400 && n3_busy(&link); j++) n3_run_steps(&link, 64);
            n3_stream1(&link, 18, strm + k * 18);
            n3_run_steps(&link, 64);
            if (k == 0) {
                int q;
                printf("after frame0: 04C0=%04X 04C3=%04X 04C4=%04X 04C5=%04X"
                       " 04C8=%04X 04CB=%04X 0728=%04X 075A=%04X 0000=%04X\n",
                       m.cpu.ram[0x04C0], m.cpu.ram[0x04C3], m.cpu.ram[0x04C4],
                       m.cpu.ram[0x04C5], m.cpu.ram[0x04C8], m.cpu.ram[0x04CB],
                       m.cpu.ram[0x0728], m.cpu.ram[0x075A], m.cpu.ram[0x0000]);
                printf("  ram 0x0006..: ");
                for (q = 0x0006; q < 0x001A; q++) printf("%04X ", m.cpu.ram[q]);
                printf("\n  ram 0x072A..: ");
                for (q = 0x072A; q < 0x0740; q++) printf("%04X ", m.cpu.ram[q]);
                printf("\n  frame0 bytes: ");
                for (q = 0; q < 18; q++) printf("%02X ", strm[q]);
                printf("\n");
            }
        }
        n3_end(&link);
        printf("mode 9 done: pcm samples = %u  ring 04C0=%04X 04C5=%04X\n",
               (unsigned)pcm_n, m.cpu.ram[0x04C0], m.cpu.ram[0x04C5]);
    } else if (mode == 8) {
        /* 18-byte frame = 3-byte parameter (0x11 0x03) + 15-byte payload (0x33),
         * the two commands alternating, as the host protocol suggests. */
        const char *sf = argc > 4 ? argv[4] : "build/tl1_raw.bin";
        FILE *g = fopen(sf, "rb");
        static uint8_t strm[1 << 20];
        uint32_t slen = g ? (uint32_t)fread(strm, 1, sizeof strm, g) : 0;
        int split = argc > 6 ? atoi(argv[6]) : 0;   /* 0: params first, 1: params last */
        uint32_t frames = slen > 2 ? (slen - 2) / 18 : 0, k;
        if (g) fclose(g);
        printf("mode 8: %u frames of 18 bytes (params %s)\n", (unsigned)frames,
               split ? "last3" : "first3");
        if (!n3_tts_header(&link, (uint8_t)(frames > 255 ? 255 : frames)))
            printf("header rejected\n");
        for (k = 0; k < frames; k++) {
            const uint8_t *f = strm + 2 + k * 18;
            const uint8_t *p = split ? f + 15 : f;
            const uint8_t *d = split ? f : f + 3;
            uint32_t j;
            for (j = 0; j < 200 && n3_busy(&link); j++) n3_run_steps(&link, 64);
            n3_tts_record(&link, p[0], p[1], p[2]);
            for (j = 0; j < 200 && n3_busy(&link); j++) n3_run_steps(&link, 64);
            n3_stream2(&link, d);
            n3_run_steps(&link, 64);
        }
        n3_end(&link);
    } else if (mode == 7) {
        /* Force the index-4 codec init the firmware would do at 0xC8C6/0x9EA3
         * ([0x0713] = 0x14) so that the stream path can be validated even
         * though the machine's start chain is unreachable in this build. */
        static uint8_t strm[1 << 20];
        const char *sf = argc > 4 ? argv[4] : "build/w_seg.bin";
        FILE *g = fopen(sf, "rb");
        uint32_t slen = 0, pos, k;
        if (g) { slen = (uint32_t)fread(strm, 1, sizeof strm, g); fclose(g); }
        if (!n3_tts_header(&link, (uint8_t)count)) printf("header rejected\n");
        for (r = 0; r < count; r++) {
            const uint8_t *p = rec + 2 + r * 3;
            for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
            if (!n3_tts_record(&link, p[0], p[1], p[2])) break;
            n3_run_steps(&link, 128);
        }
        m.cpu.ram[0x04CE] = 4;
        m.cpu.ram[0x0713] = 0x14;
        m.cpu.ram[0x04C3] = 0x0009;          /* ring bounds as 0xD1BF computes */
        m.cpu.ram[0x04C4] = 0x0009 * 20;
        printf("forced: 04CE=4 0713=0014 ring=%04X:%04X\n",
               m.cpu.ram[0x04C3], m.cpu.ram[0x04C4]);
        for (pos = 2; pos < slen; ) {
            if (slen - pos < 15) {
                for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
                n3_stream1(&link, (uint16_t)(slen - pos), strm + pos);
                pos = slen;
                break;
            }
            for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
            n3_stream2(&link, strm + pos);
            pos += 15;
            n3_run_steps(&link, 64);
        }
        n3_end(&link);
    } else if (mode == 6) {
        /* descriptors, then force [0x0000] bit7 ("ring full") which is the only
         * thing that leads to 0xD1BF (word ring setup) + 0xC8C6 (codec init) */
        static uint8_t strm[1 << 20];
        const char *sf = argc > 4 ? argv[4] : "build/w_raw.bin";
        FILE *g = fopen(sf, "rb");
        uint32_t slen = 0, pos, k;
        if (g) { slen = (uint32_t)fread(strm, 1, sizeof strm, g); fclose(g); }
        if (!n3_tts_header(&link, (uint8_t)count)) printf("header rejected\n");
        for (r = 0; r < count; r++) {
            const uint8_t *p = rec + 2 + r * 3;
            for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
            if (!n3_tts_record(&link, p[0], p[1], p[2])) { printf("rec %d rejected\n", r); break; }
            n3_run_steps(&link, 128);
        }
        printf("descriptors %d/%d; 0000=%04X 0713=%04X 04C3=%04X 04C4=%04X\n",
               r, count, m.cpu.ram[0x0000], m.cpu.ram[0x0713],
               m.cpu.ram[0x04C3], m.cpu.ram[0x04C4]);
        printf("force [0x0000] |= 0x0080 (ring-full path -> 0xD1BF + 0xC8C6)\n");
        m.cpu.ram[0x0000] |= 0x0080;
        for (k = 0; k < 60; k++) {                      /* let the firmware react */
            n3_run_steps(&link, 20000);
            if (m.cpu.ram[0x0713] != 0) break;
        }
        printf("after settle: 0000=%04X 0713=%04X 04C3=%04X 04C4=%04X 04CE=%04X pcm=%u\n",
               m.cpu.ram[0x0000], m.cpu.ram[0x0713], m.cpu.ram[0x04C3],
               m.cpu.ram[0x04C4], m.cpu.ram[0x04CE], (unsigned)pcm_n);
        for (pos = 2; pos < slen; ) {
            if (slen - pos < 15) {
                for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
                n3_stream1(&link, (uint16_t)(slen - pos), strm + pos);
                pos = slen;
                break;
            }
            for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
            n3_stream2(&link, strm + pos);
            pos += 15;
            n3_run_steps(&link, 64);
        }
        n3_end(&link);
    } else if (mode == 5) {
        /* records first (stream descriptor table), then the audio stream */
        static uint8_t strm[1 << 20];
        const char *sf = argc > 4 ? argv[4] : "build/w_raw.bin";
        FILE *g = fopen(sf, "rb");
        uint32_t slen = 0, pos;
        if (g) { slen = (uint32_t)fread(strm, 1, sizeof strm, g); fclose(g); }
        printf("stream file %s: %u bytes\n", sf, slen);
        if (!n3_tts_header(&link, (uint8_t)count)) printf("header rejected\n");
        for (r = 0; r < count; r++) {
            const uint8_t *p = rec + 2 + r * 3;
            uint32_t k;
            for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
            if (!n3_tts_record(&link, p[0], p[1], p[2])) { printf("rec %d rejected\n", r); break; }
            n3_run_steps(&link, 128);
        }
        printf("records %d/%d sent\n", r, count);
        for (pos = 2; pos < slen; ) {
            uint32_t k;
            if (slen - pos < 15) {
                for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
                n3_stream1(&link, (uint16_t)(slen - pos), strm + pos);
                pos = slen;
                break;
            }
            for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
            n3_stream2(&link, strm + pos);
            pos += 15;
            n3_run_steps(&link, 64);
        }
        n3_end(&link);
    } else if (mode == 3) {
        /* STREAM_CMD2: 0x33 + 15 bytes, the way the A1600 test feeds data */
        uint32_t pos = 2;
        while (pos < len) {
            uint32_t k;
            if (len - pos < 15) {           /* tail goes through STREAM_CMD1 */
                for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
                n3_stream1(&link, (uint16_t)(len - pos), rec + pos);
                pos = len;
                break;
            }
            for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
            n3_stream2(&link, rec + pos);
            pos += 15;
            n3_run_steps(&link, 64);
        }
        n3_end(&link);
        r = count;
    } else if (mode == 1) {
        /* STREAM_CMD1: 0x22 <len> <payload> */
        uint32_t pos = 2;
        while (pos < len) {
            uint32_t chunk = len - pos > 8 ? 8 : len - pos, k;
            for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
            n3_stream1(&link, (uint16_t)chunk, rec + pos);
            pos += chunk;
            n3_run_steps(&link, 256);
        }
        n3_end(&link);
        r = count;
    } else {
        /* the header, then the records, paced like the real host (IOB14) */
        if (!n3_tts_header(&link, (uint8_t)count))
            printf("warning: TTS header rejected\n");
        for (r = 0; r < count; r++) {
            const uint8_t *p = rec + 2 + r * 3;
            uint32_t k;
            for (k = 0; k < 2000000 && n3_busy(&link); k++) n3_run_steps(&link, 64);
            if (!n3_tts_record(&link, p[0], p[1], p[2])) {
                printf("record %d rejected, stopping\n", r);
                break;
            }
            n3_run_steps(&link, 128);
        }
        if (mode == 2) n3_end(&link);
        if (mode == 4) {                      /* BANK0B $9BF5: 0xAA 0x03 (+ack) */
            printf("0xAA 0x03 end-with-ack -> %s\n", n3_end_ack(&link) ? "ack" : "timeout");
        }
    }
    printf("sent %d/%d records; status [0x0000]=%04X parser=%04X\n",
           r, count, m.cpu.ram[0x0000], m.cpu.ram[0x0714]);

    /* let the decoder run and collect DAC samples */
    {
        uint32_t budget = 0;
        while (budget < 150000000u && pcm_n < 400000u) {
            n3_run_steps(&link, 4096);
            budget += 4096;
        }
        printf("decoded %u samples (%u instructions since boot)\n",
               (unsigned)pcm_n, (unsigned)link.steps);
    }
    stats("word");
    printf("--- handshake chain: C546=%u C662(dispatch)=%u C7AE(half)=%u "
           "C7CE(full)=%u C784(refill)=%u C79C(stop)=%u ---\n",
           (unsigned)hs_c546, (unsigned)hs_c662, (unsigned)hs_c7ae,
           (unsigned)hs_c7ce, (unsigned)hs_c784, (unsigned)hs_c79c);
    if (wh_on) {   /* which RAM regions does the decoder write, and from where? */
        uint32_t r, shown = 0;
        printf("--- RAM write histogram (addr>>4), non-empty regions ---\n");
        for (r = 0; r < 0x80; r++) {
            uint32_t i;
            if (!w_hist[r]) continue;
            printf("  %04X-%04X: %6u writes", (unsigned)(r << 4),
                   (unsigned)((r << 4) + 15), (unsigned)w_hist[r]);
            for (i = 0; i < w_hist_pc_n[r]; i++)
                printf("  pc=%04X", w_hist_pc[r][i]);
            printf("\n");
            shown++;
        }
        printf("--- first %u writes in 0x0180..0x0600 ---\n", (unsigned)w_first_n);
        for (r = 0; r < w_first_n; r++)
            printf("  #%u pc=%04X addr=%04X\n", (unsigned)r, w_first[r][0],
                   w_first[r][1]);
    }
    {   /* who opened/closed the audio gate? */
        uint32_t h, shown = 0;
        printf("--- gate/staging writes: %u captured ---\n", (unsigned)gate_n);
        for (h = 0; h < gate_n && shown < 60; h++) {
            uint16_t v = gate_hist[h][2];
            if (h && gate_hist[h][0] == gate_hist[h - 1][0] &&
                v == gate_hist[h - 1][2]) continue;
            printf("  #%u [%04X] pc=%04X value=%04X", (unsigned)h,
                   gate_hist[h][0], gate_hist[h][1], v);
            if (gate_hist[h][0] == 0x0000u)
                printf(" (b12=%d b11=%d b10=%d b9=%d b8=%d b7=%d)",
                       (v >> 12) & 1, (v >> 11) & 1, (v >> 10) & 1, (v >> 9) & 1,
                       (v >> 8) & 1, (v >> 7) & 1);
            printf(" at sample %u\n", gate_hist[h][3]);
            shown++;
        }
    }
    write_wav(wav, spce_dac_sample_rate(&m));
    n3_stop_ack(&link);
    n3_sleep(&link);
    return 0;
}
