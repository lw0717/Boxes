/* fw_play.c - drive 061.dat's stream protocol like the real host and dump the
 * DAC output.  This is the reference implementation of the protocol described
 * in outputs/061_?????????.md.
 *
 *   host -> 061    0xBB 0x0A                  link handshake   (reply 0xBB 0xFA)
 *   host -> 061    0x99 0x40                  START, streaming mode
 *   host -> 061    0x33 + 15 bytes  * N       STREAM_CMD2 blocks (2 B/word)
 *   host -> 061    0xAA 0x02                  END_CMD  -> opens the decode gate
 *   061  -> host   IOB14 low pulse            "ring drained, send more"
 *
 * usage: fw_play FILE.a16 out.wav [max_steps] [byte_gap] [end_mode]
 *   byte_gap  = emulated instructions between transmitted bytes (default 40)
 *   end_mode  = 0: one END_CMD after the first block
 *               1: END_CMD only after the whole file is sent
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "spce061a.h"

extern const uint16_t firmware_061[];
extern const uint32_t firmware_061_count;

#define FW_BASE 0x8200u
#define FW_END  0x10000u
#define RESET_ENTRY 0xCB9Fu
#define VECTOR_TABLE 0xFC00u
#define HS_LOOP 0x823Eu
#define MAIN_LOOP 0x8232u

static spce_t m;
static uint8_t file[1 << 20];
static uint32_t file_pos, file_len, boot;
static uint32_t byte_gap = 40, end_mode = 1, pkt_left, blk_left, blk_wait, blocks;
static uint32_t pkts_sent, tx_phase, payload_sent;
static uint32_t block_pkts = 40;      /* 40 x 14 B = 560 B = 280 words */
static uint32_t pkt_mode = 1;        /* 0 = 0x33 + 15B, 1 = 0x22 + 14B */
static uint32_t pkt_len = 14;
static uint32_t fire_every = 1538;   /* emulated instructions per audio FIQ */
static uint32_t fire_count; static int fiq_trace_left, fiq_traced; static uint16_t last_04ce = 0xFFFF, last_status; static uint32_t status_trace; static uint8_t hist_tx[8];
static uint32_t fiq_hits, dac_writes, out_bytes, fiq_entries, fires_held; static int was_in_fiq;
static uint32_t win_stride, dump_left, frames_seen, ram_dumped; static int dump_frames;
static const char *dump_ram_path;              /* print the 0x04CC..0x04D6 window state */
static uint32_t min_sp = 0x7FF, max_sp;
static int16_t pcm[1 << 21];
static uint32_t pcm_n;
static uint32_t dac_ring[8];

static void tx(uint8_t b)
{
    hist_tx[1] = hist_tx[0];
    hist_tx[0] = b;
    spce_uart_rx(&m, b);
}

/* P_DAC1 = 0x7017 (16-bit, unsigned, mid-scale 0x8000) */
static void io_trace_cb(void *ctx, uint16_t addr, uint16_t value)
{
    (void)ctx;
    if (addr == 0x7016u) {   /* P_DAC2 is the channel the audio FIQ drives */
        dac_writes++;
        if (pcm_n < (uint32_t)(sizeof pcm / sizeof pcm[0]))
            pcm[pcm_n++] = (int16_t)((int32_t)value - 0x8000);
    }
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
    h[20] = 1; h[21] = 0; h[22] = 1; h[23] = 0;      /* PCM, mono */
    memcpy(h + 24, &rate, 4); memcpy(h + 28, &rate, 4);
    h[32] = 2; h[33] = 0; h[34] = 16; h[35] = 0;
    memcpy(h + 36, "data", 4); memcpy(h + 40, &data, 4);
    fwrite(h, 1, 44, f);
    if (n) fwrite(pcm, 2, n, f);
    fclose(f);
    printf("wrote %s: %u samples @ %u Hz (%.2f s)\n", path, (unsigned)n,
           (unsigned)rate, rate ? (double)n / rate : 0.0);
}

int main(int argc, char **argv)
{
    uint32_t step, max_steps = 60000000u;
    uint32_t next_byte = 0, end_sent = 0, silent_run = 0, can_start = 0;
    uint32_t last_04c0 = 0xFFFF, last_c0_step = 0, stall = 0;
    int i, prev_low = 1;
    FILE *f;
    uint32_t rate;

    if (argc < 3) {
        printf("usage: fw_play FILE.a16 out.wav [max_steps] [byte_gap] "
               "[end_mode]\n");
        return 2;
    }
    f = fopen(argv[1], "rb");
    if (!f) { printf("cannot open %s\n", argv[1]); return 1; }
    file_len = (uint32_t)fread(file, 1, sizeof file, f);
    fclose(f);
    if (argc > 3) max_steps = (uint32_t)strtoul(argv[3], NULL, 10);
    if (argc > 4) byte_gap = (uint32_t)strtoul(argv[4], NULL, 10);
    if (argc > 5) end_mode = (uint32_t)strtoul(argv[5], NULL, 10);
    if (argc > 6) fire_every = (uint32_t)strtoul(argv[6], NULL, 10);
    if (argc > 7) { pkt_mode = (uint32_t)strtoul(argv[7], NULL, 10); pkt_len = pkt_mode ? 14 : 15; }
    if (argc > 8) block_pkts = (uint32_t)strtoul(argv[8], NULL, 10);
    { const char *w = getenv("WIN_STRIDE"); if (w) win_stride = strtoul(w, NULL, 0); }
    { const char *d = getenv("DUMP_FRAMES"); if (d) { dump_frames = 1; dump_left = strtoul(d, NULL, 0); } }
    dump_ram_path = getenv("DUMP_RAM");

    /* The firmware's stream starts at the .a16 parameter word, i.e. the file
     * without its leading 4-byte sample count. */
    if (file_len > 6) {
        memmove(file, file + 4, file_len - 4);
        file_len -= 4;
    }
    printf("%s: %u bytes of bitstream, byte_gap=%u end_mode=%u\n", argv[1],
           (unsigned)file_len, (unsigned)byte_gap, (unsigned)end_mode);

    spce_init(&m, firmware_061, FW_BASE, FW_END);
    for (i = 0; i < 11; i++)
        m.cpu.vec_area[i] = firmware_061[VECTOR_TABLE + i - FW_BASE];
    m.cpu.vec_loaded = 1;
    m.io_trace = io_trace_cb;
    m.cpu.r[0] = 0x07FF;
    m.cpu.r[7] = RESET_ENTRY;

    for (step = 0; step < max_steps; step++) {
        uint16_t pc = m.cpu.r[7];
        spce_poll_irq(&m);
        unsp_step(&m.cpu);
        spce_tick(&m, 1);
        if (m.cpu.r[0] < min_sp) min_sp = m.cpu.r[0];
        if (m.cpu.r[0] > max_sp) max_sp = m.cpu.r[0];

        pc = m.cpu.r[7];
        if (m.cpu.ram[0x0000] != last_status) {
            if (status_trace < 60)
                printf("  [status] %04X -> %04X at step %u pc=%04X\n",
                       last_status, m.cpu.ram[0x0000], (unsigned)step,
                       m.cpu.r[7]);
            status_trace++;
            last_status = m.cpu.ram[0x0000];
        }
        if (m.cpu.ram[0x04CE] != last_04ce) {
            printf("  [04CE] %04X -> %04X at step %u pc=%04X 0717=%04X "
                   "0714=%04X 0000=%04X  (last bytes sent: %02X %02X)\n",
                   last_04ce, m.cpu.ram[0x04CE], (unsigned)step, pc,
                   m.cpu.ram[0x0717], m.cpu.ram[0x0714],
                   m.cpu.ram[0x0000], hist_tx[0], hist_tx[1]);
            last_04ce = m.cpu.ram[0x04CE];
        }
        if (pc == 0xC742u) fiq_hits++;
        if (m.cpu.in_fiq && !was_in_fiq) fiq_entries++;
        was_in_fiq = m.cpu.in_fiq;
        if (m.cpu.in_fiq && fiq_trace_left > 0) {
            printf("    [fiq] step=%u pc=%04X op=%04X sp=%04X 0000=%04X d=%u/%u/%u\n",
                   (unsigned)step, pc, unsp_read(&m.cpu, pc), m.cpu.r[0],
                   m.cpu.ram[0x0000], m.cpu.int_depth, m.cpu.fiq_depth,
                   m.cpu.irq_depth);
            fiq_trace_left--;
        }

        /* Audio clock: the host plays the part of the chip's TimerA divider and
         * raises the FIQ once per output sample.  Letting spce_tick() derive it
         * from the (very high) crystal is both slow and needlessly sensitive to
         * the timer model; the sample *content* is identical either way. */
        if (fire_every && (m.cpu.ram[0x0000] & 0x1000u) &&
            ++fire_count >= fire_every) {
            /* Do not let the audio FIQ walk past the end of the output half it
             * is playing: the handler consumes exactly one ring word per four
             * interrupts and recognises the end of a half by an exact address
             * compare, so running ahead of the decoder wedges it.  While the
             * read pointer is already at/past the half end, stay quiet and let
             * the main loop produce the next half. */
            uint16_t rp = m.cpu.ram[0x04C1], len = m.cpu.ram[0x04CD];
            if ((uint16_t)(rp - 0x019Fu) < len) {
                fire_count = 0;
                spce_timer_fire_audio(&m);
            } else {
                fire_count = fire_every;      /* retry soon */
                fires_held++;
            }
        }

        if (pc == 0xC742u && !fiq_traced) { fiq_traced = 1; fiq_trace_left = 70; }
        /* ---- boot handshake ---- */
        if (boot == 0 && pc == HS_LOOP) { tx(0xBB); tx(0x0A); boot = 1; }
        else if (boot == 1 && pc >= 0x8222u && pc <= 0x8231u) {
            tx(0x99); tx(0x40); boot = 2; next_byte = step + 4000;
            if (end_mode == 3) {          /* open the decode gate up front */
                tx(0xAA); tx(0x02);
                end_sent = 1;
            }
        }

        /* ---- transmit the stream: one byte at a time, fully handshaked ----
         * The chip's byte parser is a literal state machine: STREAM_CMD1 is
         * 0x22, a length byte, then exactly that many payload bytes, and
         * 0xCD71 packs every two payload bytes into one word of the decoder's
         * ring.  Two rules keep it in step:
         *
         *  - only send a byte once the chip has taken the previous one (the
         *    receive FIFO is 64 bytes deep and silently drops overruns; a
         *    dropped byte desyncs the parser for the rest of the stream);
         *  - never leave a packet half-sent: the ring re-arm
         *    (0xCB4D -> 0xCD42 -> 0xCD02) ends in 0xCD18, which waits for the
         *    parser to return to state 0, and a half-sent packet never gets
         *    there - the host would wait for the chip while the chip waits for
         *    the host.
         *
         * END_CMD opens the decode gate (bit7 of [0x0000]) and that same bit
         * guards both the [0x04C8] refresh and the 0xC6A0 threshold extension,
         * so it has to be sent *while* data flows.  Sending it only after the
         * last byte leaves [0x04C8] frozen (the decoder stops as soon as
         * [0x04C0] catches up with it); sending it before any data has arrived
         * makes the still-zero threshold trip at once and the chip stops the
         * audio (sets bit10, clears bit12).  end_mode 4 puts it right after the
         * first 40-packet block (= one full 280-word ring), which is what the
         * measurements support.
         */
        if (boot >= 2 && step >= next_byte) {
            uint16_t st = (uint16_t)(m.cpu.ram[0x0714] & 7u);
            int drained = (m.uart_rx_head == m.uart_rx_tail);

            switch (tx_phase) {
            case 0:                                  /* between two packets */
                if (!drained || st != 0)
                    break;
                if (file_pos >= file_len && !end_sent && end_mode != 4) {
                    tx(0xAA); tx(0x02);              /* END_CMD (old modes) */
                    end_sent = 1;
                    next_byte = step + byte_gap;
                    break;
                }
                if (end_mode == 4 && !end_sent && pkts_sent >= 40) {
                    tx(0xAA); tx(0x02);              /* END_CMD after block 1 */
                    end_sent = 1;
                    next_byte = step + byte_gap;
                    break;
                }
                tx(pkt_mode == 0 ? 0x33 : 0x22);     /* packet header */
                tx_phase = (pkt_mode == 0) ? 2 : 1;
                next_byte = step + byte_gap;
                break;
            case 1:                                  /* 0x22 length byte */
                if (!drained || st != 2)
                    break;
                tx((uint8_t)pkt_len);
                tx_phase = 2;
                next_byte = step + byte_gap;
                break;
            case 2:                                  /* payload, one at a time */
                if (st != 3 || m.cpu.ram[0x0715] != (uint16_t)payload_sent)
                    break;
                tx(file_pos < file_len ? file[file_pos++] : 0x00);
                payload_sent++;
                next_byte = step + byte_gap;
                if (payload_sent >= pkt_len) {
                    payload_sent = 0;
                    pkts_sent++;
                    tx_phase = 3;
                }
                break;
            default:                                 /* wait for the packer */
                if (st == 0 && m.cpu.ram[0x0716] == 0)
                    tx_phase = 0;
                break;
            }
        }

        /* one-shot RAM snapshot at the first kernel frame entry */
        if (dump_ram_path && !ram_dumped && pc == 0xB88Fu) {
            FILE *rf = fopen(dump_ram_path, "wb");
            if (rf) { fwrite(m.cpu.ram, 2, 0x800, rf); fclose(rf); }
            ram_dumped = 1;
        }
        /* ---- A1600 frame trace: FN_DECODE (0xB5E6) jumps to 0xB88F ---- */
        if (dump_frames && pc == 0xB88Fu && dump_left) {
            printf("  [dec] #%u 0437=%04X 04C0=%04X 04C7=%04X 0793=%04X "
                   "011E..0125=", (unsigned)(frames_seen),
                   m.cpu.ram[0x0437], m.cpu.ram[0x04C0], m.cpu.ram[0x04C7],
                   m.cpu.ram[0x0793]);
            for (i = 0; i < 8; i++)
                printf(" %04X", m.cpu.ram[0x011E + i]);
            printf("\n");
            printf("        ring:");
            for (i = 0; i < 20; i++)
                printf(" %04X", m.cpu.ram[0x0006 + i]);
            printf("\n");
            printf("        kstate 043A=%04X 043B=%04X 043C=%04X 043D=%04X "
                   "043E=%04X 047D=%04X FFFF=%04X 010A=%04X 010B=%04X "
                   "010C=%04X 04C3=%04X 04C5=%04X\n",
                   m.cpu.ram[0x043A], m.cpu.ram[0x043B], m.cpu.ram[0x043C],
                   m.cpu.ram[0x043D], m.cpu.ram[0x043E], m.cpu.ram[0x047D],
                   m.cpu.shadow_ffff, m.cpu.ram[0x010A], m.cpu.ram[0x010B],
                   m.cpu.ram[0x010C], m.cpu.ram[0x04C3], m.cpu.ram[0x04C5]);
            dump_left--;
        }
        if (pc == 0xB88Fu) frames_seen++;

        /* ---- progress watchdog ---- */
        if (win_stride && (step % win_stride) == 0 && step)
            printf("  [win] %7u 04CC=%04X 04CF=%04X 04D0=%04X 04D1=%04X "
                   "04D2=%04X 04D3=%04X 04D4=%04X 04D5=%04X 04D6=%04X "
                   "04CD=%04X 04C0=%04X 04C8=%04X 0728=%04X\n",
                   (unsigned)step, m.cpu.ram[0x04CC], m.cpu.ram[0x04CF],
                   m.cpu.ram[0x04D0], m.cpu.ram[0x04D1], m.cpu.ram[0x04D2],
                   m.cpu.ram[0x04D3], m.cpu.ram[0x04D4], m.cpu.ram[0x04D5],
                   m.cpu.ram[0x04D6], m.cpu.ram[0x04CD], m.cpu.ram[0x04C0],
                   m.cpu.ram[0x04C8], m.cpu.ram[0x0728]);
        if (boot >= 2 && (step % 200000u) == 0) {
            printf("  step=%7u pos=%5u/%u 04C0=%04X 04C8=%04X 0727=%04X "
                   "0728=%04X 0729=%04X 0000=%04X fiq=%u dac=%u "
                   "int_ctrl=%04X flags=%04X ef=%u ei=%u d=%u/%u/%u fosc=%u div=%u ta=%04X frac=%08X fe=%u\n",
                   (unsigned)step, (unsigned)file_pos, (unsigned)file_len,
                   m.cpu.ram[0x04C0], m.cpu.ram[0x04C8], m.cpu.ram[0x0727],
                   m.cpu.ram[0x0728], m.cpu.ram[0x0729], m.cpu.ram[0x0000],
                   (unsigned)fiq_hits, (unsigned)dac_writes, m.int_ctrl,
                   m.int_flags, m.cpu.enable_fiq, m.cpu.enable_irq,
                   m.cpu.int_depth, m.cpu.fiq_depth, m.cpu.irq_depth, m.fosc, m.cpu_div, m.timer_a_count, m.timer_frac, fiq_entries);
        }
        if (boot >= 2 && m.cpu.ram[0x04C0] != last_04c0) {
            last_04c0 = m.cpu.ram[0x04C0];
            last_c0_step = step;
        } else if (boot >= 2 && step - last_c0_step > 4000000u) {
            printf("*** decoder stalled at step %u (04C0=%04X, 04C8=%04X, "
                   "0000=%04X)\n", (unsigned)step, m.cpu.ram[0x04C0],
                   m.cpu.ram[0x04C8], m.cpu.ram[0x0000]);
            printf("    0713..0718=%04X %04X %04X %04X %04X %04X  0727..0729="
                   "%04X %04X %04X  sent=%u/%u\n",
                   m.cpu.ram[0x0713], m.cpu.ram[0x0714], m.cpu.ram[0x0715],
                   m.cpu.ram[0x0716], m.cpu.ram[0x0717], m.cpu.ram[0x0718],
                   m.cpu.ram[0x0727], m.cpu.ram[0x0728], m.cpu.ram[0x0729],
                   (unsigned)file_pos, (unsigned)file_len);
            break;
        }
        (void)prev_low; (void)stall; (void)silent_run; (void)dac_ring;
        (void)out_bytes;
    }

    rate = spce_dac_sample_rate(&m);
    if (!rate) rate = 8000;
    printf("done: steps=%u pos=%u/%u blocks=%u fiq=%u(fe=%u) dac_writes=%u "
           "sp=[%04X..%04X]\n",
           (unsigned)step, (unsigned)file_pos, (unsigned)file_len,
           (unsigned)blocks, (unsigned)fiq_hits, (unsigned)fiq_entries,
           (unsigned)dac_writes, min_sp, max_sp);
    printf("final: 04C0=%04X 04C8=%04X 04CE=%04X 0000=%04X timerA=%04X/%04X\n",
           m.cpu.ram[0x04C0], m.cpu.ram[0x04C8], m.cpu.ram[0x04CE],
           m.cpu.ram[0x0000], m.timer_a_data, m.timer_a_ctrl);
    printf("out ring: [0x04C1]=%04X [0x04C2]=%04X [0x04CD]=%04X [0x04C7]=%04X "
           "[0x04C3]=%04X [0x04C4]=%04X [0x076E]=%04X [0x0785]=%04X\n",
           m.cpu.ram[0x04C1], m.cpu.ram[0x04C2], m.cpu.ram[0x04CD],
           m.cpu.ram[0x04C7], m.cpu.ram[0x04C3], m.cpu.ram[0x04C4],
           m.cpu.ram[0x076E], m.cpu.ram[0x0785]);
    printf("audio ticks held back=%u\n", (unsigned)fires_held);
    printf("uart cmd1=%04X rx_fifo=%u enable_irq=%u depth=%u/%u/%u\n",
           m.uart_cmd1, (unsigned)(uint16_t)(m.uart_rx_head - m.uart_rx_tail),
           m.cpu.enable_irq, m.cpu.int_depth, m.cpu.fiq_depth, m.cpu.irq_depth);
    printf("uart rx drops=%u\n", (unsigned)m.uart_rx_drops);
    printf("ring 0006..0027:");
    for (i = 0; i < 34; i++) printf(" %04X", m.cpu.ram[0x0006 + i]);
    printf("\n");
    printf("ring 0150..0170:");
    for (i = 0; i < 32; i++) printf(" %04X", m.cpu.ram[0x0150 + i]);
    printf("\n");
    write_wav(argv[2], rate);
    return 0;
}













