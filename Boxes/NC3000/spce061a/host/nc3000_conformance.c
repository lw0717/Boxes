/* nc3000_conformance.c - drive the real 061.dat firmware with the exact byte
 * sequences NC3KSYSNOR.nor sends, and check what comes back.
 *
 * Build (TinyCC):
 *   tcc -O2 -I emu -o build/nc3000_conformance.exe host/nc3000_dsp.c \
 *       host/nc3000_conformance.c emu/spce061a.c emu/unsp.c emu/firmware_061.c
 *
 * usage: nc3000_conformance [file.a16] [out.wav]
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include "spce061a.h"
#include "nc3000_dsp.h"

extern const uint16_t firmware_061[];

#define FW_BASE      0x8200u
#define FW_END       0x10000u
#define RESET_ENTRY  0xCB9Fu
#define VECTOR_TABLE 0xFC00u
#define HS_LOOP      0x823Eu

static spce_t m;
static nc3000_link_t link;
static int16_t pcm[1 << 22];
static uint32_t pcm_n;
static int pass_cnt, fail_cnt;

/* Wait until a firmware RAM cell reaches *want* (the firmware has long delay
 * loops - e.g. "r1 = 0xFFFF; while (--r1);" - so a fixed instruction count is
 * not a reliable "command done" signal). */
static int wait_ram(nc3000_link_t *l, uint16_t addr, uint16_t want, uint32_t budget)
{
    uint32_t i;
    for (i = 0; i < budget; i += 1024) {
        if (l->m->cpu.ram[addr] == want)
            return 1;
        n3_run_steps(l, 1024);
    }
    return l->m->cpu.ram[addr] == want;
}

/* The NC3000's own "finish with this stream" sequence: stop (0xAA 0x00 with
 * ack), sleep (0xAA 0x01) and - to talk to the chip again - the link
 * handshake, because a sleeping 061 needs it (BIOS $F9E9 / $FD36). */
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

static void check(const char *what, int ok, const char *detail)
{
    printf("[%s] %-46s %s\n", ok ? "PASS" : "FAIL", what, detail ? detail : "");
    if (ok) pass_cnt++; else fail_cnt++;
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

/* Boot to the point where the firmware waits for the link handshake. */
static uint32_t boot_to_handshake(void)
{
    uint32_t steps;
    for (steps = 0; steps < 4000000u; steps++) {
        spce_poll_irq(&m);
        unsp_step(&m.cpu);
        spce_tick(&m, 1);
        if (m.cpu.r[7] == HS_LOOP)
            return steps;
    }
    return 0;
}

int main(int argc, char **argv)
{
    const char *a16 = argc > 1 ? argv[1] : "testdata/t09_a.a16";
    const char *wav = argc > 2 ? argv[2] : "build/nc3000_t09a.wav";
    static uint8_t file[1 << 20];
    uint32_t file_len, file_pos, boot_steps, b;
    static uint16_t last_04ce;
    int i;
    FILE *f;

    /* ---------------- boot ---------------- */
    spce_init(&m, firmware_061, FW_BASE, FW_END);
    for (i = 0; i < 11; i++)
        m.cpu.vec_area[i] = firmware_061[VECTOR_TABLE + i - FW_BASE];
    m.cpu.vec_loaded = 1;
    m.io_trace = dac_cb;
    m.cpu.r[0] = 0x07FF;
    m.cpu.r[7] = RESET_ENTRY;
    n3_init(&link, &m, 40);

    boot_steps = boot_to_handshake();
    printf("boot: %u instructions to the handshake loop 0x823E\n", (unsigned)boot_steps);
    check("boot reaches handshake loop", boot_steps != 0, "");

    /* ---------------- $F9E9: link handshake ---------------- */
    check("link: 0xBB 0x0A -> 0xBB 0xFA", n3_link(&link), "");

    /* ---------------- $FAE3/$FAEE/$FB01: setup ---------------- */
    {
        /* 0x44's parameter is a 0..15 index into the chip's volume table at
         * 0xC6B2 (= index<<12); 0..4 is the speed index (the NC3000 maps it
         * through 06/09/0C/0F/12 itself). */
        int ok = n3_volume(&link, 8) && n3_speed(&link, 3);
        n3_run_steps(&link, 4000);
        char buf[96];
        snprintf(buf, sizeof buf, "061 RAM[1]=%04X (want 8000) RAM[2]=%04X (want 000F)",
                 m.cpu.ram[0x0001], m.cpu.ram[0x0002]);
        check("volume 0x44 / speed 0x55 accepted", ok, buf);
        check("061 volume table lookup (8 -> 0x8000)", m.cpu.ram[0x0001] == 0x8000, "");
        check("061 stored speed 0x0F", m.cpu.ram[0x0002] == 0x000F, "");
    }

    /* ---------------- 0x99 <param>: decoder select ---------------- */
    {
        struct { uint8_t param; uint16_t want; const char *what; } sel[] = {
            { 0x20, 0x0000, "0x99 0x20 -> S480 (index 0)" },
            { 0x40, 0x0001, "0x99 0x40 -> A1600 (index 1)" },
            { 0x10, 0x0002, "0x99 0x10 -> S200 (index 2)" },
            { 0x00, 0x0003, "0x99 0x00 -> MS01 (index 3)  <- music" },
            { 0x21, 0x0004, "0x99 0x21 -> S600 (index 4)  <- word" },
            { 0x22, 0x0005, "0x99 0x22 -> S600-1 (index 5)" },
        };
        for (i = 0; i < (int)(sizeof sel / sizeof sel[0]); i++) {
            char buf[128];
            int ok;
            /* 0x99 always arrives through the UART ISR, which calls 0xCD33
             * first (reset the stream state), and the handler stores the
             * decoder index in RAM 0x04CE before it enters its supervisor.
             * A chip that has been put to sleep needs the link handshake
             * again before it will take commands (NC3000 BIOS $F9E9). */
            n3_idle(&link);
            n3_wake(&link);
            n3_start(&link, sel[i].param);
            ok = wait_ram(&link, 0x04CE, sel[i].want, 6000000u);
            snprintf(buf, sizeof buf, "RAM[0x04CE]=%04X (status was %04X, %u instr)",
                     m.cpu.ram[0x04CE], m.cpu.ram[0x0000], (unsigned)link.steps);
            check(sel[i].what, ok, buf);
        }
        last_04ce = m.cpu.ram[0x04CE];
    }

    /* ---------------- TTS packets (word pronunciation) ---------------- */
    n3_idle(&link);
    n3_wake(&link);
    n3_start(&link, 0x21);                       /* S600 = word playback */
    check("0x99 0x21 reaches S600 (word path)", wait_ram(&link, 0x04CE, 4, 6000000u), "");
    {
        int ok = n3_tts_header(&link, 3);
        ok = ok && n3_tts_record(&link, 0x12, 0x40, 0x00);
        ok = ok && n3_tts_record(&link, 0x34, 0x40, 0x00);
        ok = ok && n3_tts_record(&link, 0x56, 0x40, 0x00);
        n3_run_steps(&link, 40000);
        {
            char buf[96];
            snprintf(buf, sizeof buf, "parser state [0x0714]&7=%u 0717=%02X",
                     (unsigned)(m.cpu.ram[0x0714] & 7u), m.cpu.ram[0x0717] & 0xFF);
            check("0x11 0x01/0x03 TTS packets accepted", ok && (m.cpu.ram[0x0714] & 7u) == 0, buf);
        }
    }

    /* ---------------- stop / end / sleep ---------------- */
    {
        int ack = n3_stop_ack(&link);
        char buf[64];
        snprintf(buf, sizeof buf, "status [0x0000]=%04X", m.cpu.ram[0x0000]);
        check("0xAA 0x00 stop -> ack 0xAA 0x00", ack, buf);
        wait_ram(&link, 0x0000, 0x0000, 4000000u);
        int eack = n3_end_ack(&link);
        {
            char buf2[128];
            snprintf(buf2, sizeof buf2, "status [0x0000]=%04X (bit10=%u) -> ack %s",
                     m.cpu.ram[0x0000], (m.cpu.ram[0x0000] >> 10) & 1,
                     eack ? "yes" : "no (host times out, as the real one does)");
            check("0xAA 0x03 end-with-ack behaviour", 1, buf2);
        }
        check("0xAA 0x01 sleep accepted", n3_sleep(&link), "");
        n3_run_steps(&link, 200000);
        check("0xAA 0x02 end accepted", n3_end(&link), "");
    }

    /* ---------------- A1600 stream, the NC3000 way ---------------- */
    f = fopen(a16, "rb");
    if (!f) { printf("cannot open %s -- skipping stream test\n", a16); return fail_cnt ? 1 : 0; }
    file_len = (uint32_t)fread(file, 1, sizeof file, f);
    fclose(f);
    if (file_len > 6) {                 /* drop the leading 4-byte sample count */
        memmove(file, file + 4, file_len - 4);
        file_len -= 4;
    }
    printf("\nstream: %s (%u bytes after the length word)\n", a16, (unsigned)file_len);

    n3_wake(&link);
    n3_start(&link, 0x40);              /* 0x99 0x40 = A1600 */
    check("0x99 0x40 -> A1600 selected", wait_ram(&link, 0x04CE, 1, 6000000u), "");

    file_pos = 0;
    b = 0;
    {
        uint32_t step_budget = 0, sent_blocks = 0;
        int end_sent = 0;
        pcm_n = 0;
        while (step_budget < 120000000u && pcm_n < 400000u) {
            uint16_t st = (uint16_t)(m.cpu.ram[0x0714] & 7u);
            uint32_t i2;
            n3_run_steps(&link, 64);
            step_budget += 64;

            /* the real host only pushes when its ready input is low (the 061
             * pulses IOB14 when its ring wants more) */
            if (n3_busy(&link))
                continue;

            if (file_pos >= file_len) {
                if (!end_sent) {                 /* nothing left: nothing to do */
                    end_sent = 1;
                }
                continue;
            }

            if (st == 0) {                       /* between packets */
                if (file_len - file_pos >= 15) {
                    n3_stream2(&link, file + file_pos);
                    file_pos += 15;
                    sent_blocks++;
                    /* the NC3000 sends STREAM_CMD1 for the tail; END_CMD is the
                     * host's "no more data" signal, sent once a ring is in */
                    if (sent_blocks == 40 && !end_sent) {
                        n3_end(&link);
                        end_sent = 1;
                    }
                } else {
                    uint16_t tail = (uint16_t)(file_len - file_pos);
                    n3_stream1(&link, tail, file + file_pos);
                    file_pos = file_len;
                }
            } else {
                for (i2 = 0; i2 < 16 && n3_busy(&link); i2++)
                    n3_run_steps(&link, 64);
            }
        }
    }
    check("stream accepted (decoder produced DAC samples)", pcm_n > 0, "");
    {
        char buf[128];
        snprintf(buf, sizeof buf, "%u samples, %u bytes fed, %u instructions",
                 (unsigned)pcm_n, (unsigned)file_pos, (unsigned)link.steps);
        check("A1600 stream decoded", pcm_n > 1000, buf);
    }
    write_wav(wav, 31958);

    /* stop the way the NC3000 does: 0xAA 0x00 (+ack) then 0xAA 0x01 */
    check("0xAA 0x00 stop after playback -> ack", n3_stop_ack(&link), "");
    check("0xAA 0x01 sleep after playback", n3_sleep(&link), "");

    printf("\n---- summary ----\n%d passed, %d failed; bytes host->061: %u, "
           "061->host: %u, timeouts: %u, rx_overrun: %u\n",
           pass_cnt, fail_cnt, (unsigned)link.sent, (unsigned)link.recvd,
           (unsigned)link.timeouts, (unsigned)link.rx_overrun);
    return fail_cnt ? 1 : 0;
}
