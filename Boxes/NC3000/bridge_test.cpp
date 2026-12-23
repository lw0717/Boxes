// Smoke test for the wqx::nc3000 bridge: drives the vendored core only
// through the public bridge API and writes a PGM of the LCD.
//   bridge_test <nor> <nand> <nand0> <ms> <out.pgm>
#include "nc3000_bridge.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>

namespace {

// Deterministic key sequence: power on, type a key, then confirm.
// Frame indices are 1-based; keys are held for 30 ms.
struct KeyEvent {
    int frame;
    uint8_t code;
    bool down;
};
const KeyEvent kKeyEvents[] = {
    {250, 0x44, true},   // ON/OFF
    {280, 0x44, false},
    {450, 0x20, true},   // Q
    {480, 0x20, false},
    {700, 0x1D, true},   // Enter
    {730, 0x1D, false},
};

}  // namespace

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
    constexpr int kKeyHoldMs = 30;
    for (int frame = 1; frame <= ms; ++frame) {
        for (const auto &ev : kKeyEvents) {
            if (frame == ev.frame) wqx::nc3000::SetKey(ev.code, ev.down);
            if (ev.down && frame == ev.frame + kKeyHoldMs) {
                wqx::nc3000::SetKey(ev.code, false);
            }
        }
        wqx::nc3000::RunTimeSlice(1, false);
    }
    // Release any key still held when ms is shorter than the last event.
    for (const auto &ev : kKeyEvents) {
        if (ev.down) wqx::nc3000::SetKey(ev.code, false);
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
