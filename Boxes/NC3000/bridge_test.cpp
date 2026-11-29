// Smoke test for the wqx::nc3000 bridge: drives the vendored core only
// through the public bridge API and writes a PGM of the LCD.
//   bridge_test <nor> <nand> <nand0> <ms> <out.pgm>
#include "nc3000_bridge.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>

int main(int argc, char** argv) {
    if (argc < 6) {
        std::fprintf(stderr, "usage: %s <nor> <nand> <nand0> <ms> <out.pgm>\n", argv[0]);
        return 2;
    }
    wqx::nc3000::NC3000Config cfg;
    cfg.nor_path = argv[1];
    cfg.nand_path = argv[2];
    cfg.nand0_path = argv[3];
    wqx::nc3000::Initialize(cfg);

    int ms = std::atoi(argv[4]);
    for (int i = 0; i < ms; ++i) {
        wqx::nc3000::RunTimeSlice(1, false);
    }

    // Exercise the audio tap: without a real 061.dat it yields silence.
    int16_t pcm[512];
    size_t got = wqx::nc3000::ReadAudio(pcm, 512);
    std::printf("audio: rate=%u frames=%zu firmware=%s\n",
                wqx::nc3000::AudioSampleRate(), got,
                wqx::nc3000::HasFirmware() ? "yes" : "stub");

    uint8_t lcd[1600];
    if (!wqx::nc3000::CopyLcdBuffer(lcd)) {
        std::fprintf(stderr, "CopyLcdBuffer failed\n");
        return 1;
    }
    FILE* f = std::fopen(argv[5], "wb");
    if (!f) {
        std::perror("fopen");
        return 1;
    }
    std::fprintf(f, "P5\n160 80\n255\n");
    // Match the reference headless dump convention: a set LCD bit is a black
    // (lit) dot, so it is written as 0x00 in the PGM.
    for (int i = 0; i < 1600; ++i) {
        for (int bit = 7; bit >= 0; --bit) {
            unsigned char pixel = (lcd[i] & (1u << bit)) ? 0x00 : 0xFF;
            std::fwrite(&pixel, 1, 1, f);
        }
    }
    std::fclose(f);
    std::printf("bridge test: %d ms -> %s\n", ms, argv[5]);
    return 0;
}
