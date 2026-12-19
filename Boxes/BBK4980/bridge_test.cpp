// Headless smoke test for the wqx::bk4980 bridge. Drives the vendored core
// only through the public bridge API and writes the 159x96 LCD as a PBM.
//
//   bridge_test <systemdir> <frames> <out.pbm> [keycode]
//   bridge_test --keymap <systemdir>
//   bridge_test --game <systemdir> <gam-path> <frames> <out.pbm>
//
// <systemdir> is the directory that CONTAINS gam4980/8.BIN and gam4980/E.BIN.
// ROMs are never read from anywhere under the repository.
#include "bk4980_bridge.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <vector>

// Verify every 4980 keycode injected through the bridge reaches the core.
// sys_keydown writes either _KEYCODE (0x24e, key-IRQ off) or the key buffer
// tail (0x2017, key-IRQ on). Check both; 0x00 (power) is excluded as it shuts
// the core down.
static int RunKeymapTest(const char *systemDir) {
    wqx::bk4980::BK4980Config cfg;
    cfg.system_dir = systemDir;
    if (!wqx::bk4980::Initialize(cfg)) {
        std::fprintf(stderr, "keymap: init failed (missing ROM?)\n");
        return 1;
    }
    size_t n = wqx::bk4980::StateSize();
    std::vector<unsigned char> state(n);
    int ok = 0, bad = 0;
    for (int code = 0x01; code <= 0x3b; ++code) {
        wqx::bk4980::SetKey((uint8_t)code);
        wqx::bk4980::SaveState(&state[0], n);
        uint8_t latched = state[0x24e], buffered = state[0x2017];
        bool hit = (latched == (uint8_t)(code | 0x80)) ||
                   (buffered == (uint8_t)(code & 0x3f));
        if (hit) ++ok;
        else {
            std::fprintf(stderr, "keymap MISS 0x%02x: _KEYCODE=0x%02x keybuf=0x%02x\n",
                         code, latched, buffered);
            ++bad;
        }
    }
    std::printf("keymap test: ok=%d bad=%d total=%d\n", ok, bad, ok + bad);
    return bad ? 1 : 0;
}

int main(int argc, char **argv) {
    if (argc >= 2 && std::strcmp(argv[1], "--keymap") == 0) {
        if (argc < 3) {
            std::fprintf(stderr, "usage: %s --keymap <systemdir>\n", argv[0]);
            return 2;
        }
        return RunKeymapTest(argv[2]);
    }
    if (argc >= 2 && std::strcmp(argv[1], "--game") == 0) {
        if (argc < 6) {
            std::fprintf(stderr,
                "usage: %s --game <systemdir> <gam-path> <frames> <out.pbm>\n", argv[0]);
            return 2;
        }
        wqx::bk4980::BK4980Config cfg;
        cfg.system_dir = argv[2];
        if (!wqx::bk4980::Initialize(cfg)) {
            std::fprintf(stderr, "init failed (missing ROM?)\n");
            return 1;
        }
        if (!wqx::bk4980::LoadGameFromFile(argv[3])) {
            std::fprintf(stderr, "LoadGame failed: %s\n", argv[3]);
            return 1;
        }
        int frames = std::atoi(argv[4]);
        wqx::bk4980::RunFrames(frames);
        uint8_t lcd[wqx::bk4980::LCD_BUFFER_SIZE];
        if (!wqx::bk4980::CopyLcdBuffer(lcd)) {
            std::fprintf(stderr, "no video frame\n");
            return 1;
        }
        FILE *f = std::fopen(argv[5], "wb");
        if (!f) { std::perror("fopen"); return 1; }
        std::fprintf(f, "P4\n%d %d\n", wqx::bk4980::LCD_WIDTH, wqx::bk4980::LCD_HEIGHT);
        std::fwrite(lcd, 1, sizeof(lcd), f);
        std::fclose(f);
        int lit = 0;
        for (size_t i = 0; i < sizeof(lcd); ++i) {
            uint8_t b = lcd[i];
            while (b) { lit += (b & 1); b >>= 1; }
        }
        std::printf("game loaded: %s, %d frames, lit=%d -> %s\n",
                    argv[3], frames, lit, argv[5]);
        return 0;
    }
    if (argc < 4) {
        std::fprintf(stderr,
            "usage: %s <systemdir> <frames> <out.pbm> [keycode]\n"
            "       %s --keymap <systemdir>\n"
            "  systemdir must contain gam4980/8.BIN and gam4980/E.BIN\n",
            argv[0], argv[0]);
        return 2;
    }
    wqx::bk4980::BK4980Config cfg;
    cfg.system_dir = argv[1];
    int frames = std::atoi(argv[2]);

    if (!wqx::bk4980::Initialize(cfg)) {
        std::fprintf(stderr, "Initialize failed (missing ROM?)\n");
        return 1;
    }
    std::printf("init: state=%zu bytes, frames=%llu, shutdown=%d\n",
                wqx::bk4980::StateSize(),
                (unsigned long long)wqx::bk4980::FrameCount(),
                (int)wqx::bk4980::ShutdownRequested());

    if (argc >= 5) {
        int key = std::strtol(argv[4], nullptr, 0);
        std::printf("inject key 0x%02x\n", key);
        wqx::bk4980::SetKey((uint8_t)key);
    }

    wqx::bk4980::RunFrames(frames);

    uint8_t lcd[wqx::bk4980::LCD_BUFFER_SIZE];
    if (!wqx::bk4980::CopyLcdBuffer(lcd)) {
        std::fprintf(stderr, "CopyLcdBuffer failed (no video frame?)\n");
        return 1;
    }
    FILE *f = std::fopen(argv[3], "wb");
    if (!f) { std::perror("fopen"); return 1; }
    // P4 (1bpp PBM): a set bit is a lit/black dot.
    std::fprintf(f, "P4\n%d %d\n", wqx::bk4980::LCD_WIDTH, wqx::bk4980::LCD_HEIGHT);
    std::fwrite(lcd, 1, sizeof(lcd), f);
    std::fclose(f);

    // Count lit dots as a cheap "is the screen alive" signal.
    int lit = 0;
    for (int i = 0; i < (int)sizeof(lcd); ++i) {
        uint8_t b = lcd[i];
        while (b) { lit += (b & 1); b >>= 1; }
    }
    std::printf("run: frames=%llu lit_dots=%d/%d audio=%s -> %s\n",
                (unsigned long long)wqx::bk4980::FrameCount(),
                lit, wqx::bk4980::LCD_WIDTH * wqx::bk4980::LCD_HEIGHT,
                wqx::bk4980::HasAudio() ? "yes" : "none", argv[3]);
    return 0;
}
