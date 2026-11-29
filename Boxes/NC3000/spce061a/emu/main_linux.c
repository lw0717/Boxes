/* main_linux.c - command line SACM A1600 player / converter (Linux, C99).
 *
 *   a1600play <file.a16>              play through the sound card (ALSA)
 *   a1600play -o out.wav <file.a16>   write a WAV file instead
 *   a1600play -r 8000 ...             override the output sample rate
 *
 * The decoder is the one already linked inside 061.dat (kernel + 64-point FFT),
 * executed by the u'nSP core in unsp.c.  Build:
 *
 *   cc -O2 -o a1600play main_linux.c unsp.c a1600.c a1600_image.c -lasound
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

#include "unsp.h"
#include "a1600.h"

extern const uint16_t a1600_image[];
extern const uint16_t a1600_image_first;
extern const uint32_t a1600_image_count;

static uint32_t out_rate = 8000;
static int16_t  pcm[A1600_FRAME_SAMPLES * 8];      /* one chunk when streaming */
static uint32_t pcm_len;

static void put16(FILE *f, uint16_t v)
{
    fputc(v & 0xFF, f);
    fputc(v >> 8, f);
}

static void put32(FILE *f, uint32_t v)
{
    put16(f, (uint16_t)v);
    put16(f, (uint16_t)(v >> 16));
}

/* streaming WAV writer: header is written first with a placeholder size and
 * patched when the file is closed, so files of any length work. */
typedef struct {
    FILE *f;
    uint32_t bytes;
} wav_t;

static int wav_open(wav_t *w, const char *path, uint32_t rate)
{
    uint32_t rate_u32 = rate;
    (void)rate_u32;
    w->f = fopen(path, "wb");
    if (!w->f)
        return -1;
    w->bytes = 0;
    fwrite("RIFF", 1, 4, w->f);
    put32(w->f, 0);                 /* patched by wav_close */
    fwrite("WAVEfmt ", 1, 8, w->f);
    put32(w->f, 16);
    put16(w->f, 1);
    put16(w->f, 1);
    put32(w->f, rate);
    put32(w->f, rate * 2);
    put16(w->f, 2);
    put16(w->f, 16);
    fwrite("data", 1, 4, w->f);
    put32(w->f, 0);                 /* patched by wav_close */
    return 0;
}

static void wav_write(wav_t *w, const int16_t *data, uint32_t n)
{
    fwrite(data, 2, n, w->f);
    w->bytes += n * 2;
}

static void wav_close(wav_t *w)
{
    fseek(w->f, 4, SEEK_SET);
    put32(w->f, 36 + w->bytes);
    fseek(w->f, 40, SEEK_SET);
    put32(w->f, w->bytes);
    fclose(w->f);
}

#if defined(__linux__) && !defined(NO_ALSA)
#include <alsa/asoundlib.h>
static int play_alsa(const int16_t *data, uint32_t n, uint32_t rate)
{
    snd_pcm_t *pcm;
    snd_pcm_hw_params_t *hw;
    if (snd_pcm_open(&pcm, "default", SND_PCM_STREAM_PLAYBACK, 0) < 0) {
        fprintf(stderr, "ALSA: cannot open device\n");
        return -1;
    }
    snd_pcm_hw_params_malloc(&hw);
    snd_pcm_hw_params_any(pcm, hw);
    snd_pcm_hw_params_set_access(pcm, hw, SND_PCM_ACCESS_RW_INTERLEAVED);
    snd_pcm_hw_params_set_format(pcm, hw, SND_PCM_FORMAT_S16_LE);
    snd_pcm_hw_params_set_channels(pcm, hw, 1);
    snd_pcm_hw_params_set_rate_near(pcm, hw, &rate, 0);
    snd_pcm_hw_params(pcm, hw);
    snd_pcm_hw_params_free(hw);
    snd_pcm_writei(pcm, data, n);
    snd_pcm_drain(pcm);
    snd_pcm_close(pcm);
    return 0;
}
#endif

int main(int argc, char **argv)
{
    const char *in_path = NULL, *out_path = NULL;
    uint16_t *image;
    uint8_t *raw;
    FILE *f;
    long size;
    a1600_t dec;
    int i, rc;

    for (i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "-o") && i + 1 < argc)
            out_path = argv[++i];
        else if (!strcmp(argv[i], "-r") && i + 1 < argc)
            out_rate = (uint32_t)strtoul(argv[++i], NULL, 0);
        else
            in_path = argv[i];
    }
    if (!in_path) {
        fprintf(stderr, "usage: %s [-o out.wav] [-r rate] <file.a16>\n", argv[0]);
        return 1;
    }

    image = (uint16_t *)calloc(A1600_IMAGE_WORDS, sizeof(uint16_t));
    if (!image) {
        fprintf(stderr, "out of memory\n");
        return 1;
    }
    /* copy the firmware words we need into the emulated address space */
    memcpy(image + (a1600_image_first - A1600_ROM_BASE), a1600_image,
           a1600_image_count * sizeof(uint16_t));

    f = fopen(in_path, "rb");
    if (!f) {
        fprintf(stderr, "cannot open %s\n", in_path);
        return 1;
    }
    fseek(f, 0, SEEK_END);
    size = ftell(f);
    fseek(f, 0, SEEK_SET);
    raw = (uint8_t *)malloc((size_t)size);
    if (fread(raw, 1, (size_t)size, f) != (size_t)size) {
        fprintf(stderr, "short read\n");
        return 1;
    }
    fclose(f);

    a1600_init(&dec, image);
    rc = a1600_load(&dec, image, raw, (uint32_t)size);
    if (rc) {
        if (rc == -4)
            fprintf(stderr,
                    "%s: not an A1600 stream - the parameter word must be "
                    "\"xx 80\" with xx = 04..09\n", in_path);
        else if (rc == -3)
            fprintf(stderr, "%s: stream too large for the 53 KB window\n", in_path);
        else
            fprintf(stderr, "%s: cannot load (rc=%d)\n", in_path, rc);
        return 1;
    }
    fprintf(stderr, "%s: %ld bytes, header \"%02X 80\", bitrate index %d\n",
            in_path, size, (unsigned)(dec.param_index + A1600_PARAM_BIAS),
            dec.param_index);

    if (out_path) {
        wav_t wav;
        if (wav_open(&wav, out_path, out_rate)) {
            fprintf(stderr, "cannot write %s\n", out_path);
            return 1;
        }
        pcm_len = 0;
        for (;;) {
            int n = a1600_decode(&dec, pcm);
            if (n <= 0)
                break;
            wav_write(&wav, pcm, (uint32_t)n);
            pcm_len += (uint32_t)n;
        }
        wav_close(&wav);
        fprintf(stderr, "decoded %u frames, %u samples (%.2f s @%u Hz)\n",
                (unsigned)dec.frames, pcm_len, (double)pcm_len / out_rate, out_rate);
        fprintf(stderr, "wrote %s\n", out_path);
    } else {
#if defined(__linux__) && !defined(NO_ALSA)
        uint32_t total = 0;
        for (;;) {
            int n = a1600_decode(&dec, pcm);
            if (n <= 0)
                break;
            if (play_alsa(pcm, (uint32_t)n, out_rate))
                return 1;
            total += (uint32_t)n;
        }
        fprintf(stderr, "played %u frames, %u samples (%.2f s)\n",
                (unsigned)dec.frames, total, (double)total / out_rate);
#else
        fprintf(stderr, "no audio backend on this platform; use -o out.wav\n");
#endif
    }
    free(raw);
    free(image);
    return 0;
}
