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

static bool ReadFileBytes(const char *path, std::vector<uint8_t> &out) {
    FILE *f = std::fopen(path, "rb");
    if (!f) return false;
    std::fseek(f, 0, SEEK_END);
    long len = std::ftell(f);
    std::fseek(f, 0, SEEK_SET);
    if (len <= 0) { std::fclose(f); return false; }
    out.resize((size_t)len);
    size_t got = std::fread(&out[0], 1, out.size(), f);
    std::fclose(f);
    return got == out.size();
}

static bool WriteFileBytes(const char *path, const std::vector<uint8_t> &data) {
    FILE *f = std::fopen(path, "wb");
    if (!f) return false;
    size_t wrote = std::fwrite(&data[0], 1, data.size(), f);
    std::fclose(f);
    return wrote == data.size();
}

// Verify that a snapshot (state + flash sidecar) really round-trips in-game
// progress. The core's state excludes flash, so a game progress byte written
// into flash must come back via LoadFlashFromFile. We inject a marker into a
// game-data flash page, save, wipe the live flash, reload state+flash in the
// same order the App backend uses, then confirm the marker is restored.
static int RunSaveTest(const char *systemDir, const char *gamPath, const char *workDir) {
    wqx::bk4980::BK4980Config cfg;
    cfg.system_dir = systemDir;
    if (!wqx::bk4980::Initialize(cfg)) {
        std::fprintf(stderr, "savetest: init failed (missing ROM?)\n");
        return 1;
    }
    if (!wqx::bk4980::LoadGameFromFile(gamPath)) {
        std::fprintf(stderr, "savetest: load game failed: %s\n", gamPath);
        return 1;
    }
    wqx::bk4980::RunFrames(300);

    const std::string base(workDir);
    const std::string state = base + "/s.state";
    const std::string flash = base + "/s.flash";
    if (!wqx::bk4980::SaveSnapshotAtomic(state.c_str(), flash.c_str())) {
        std::fprintf(stderr, "savetest: initial save failed\n");
        return 1;
    }
    std::vector<uint8_t> bytes;
    if (!ReadFileBytes(flash.c_str(), bytes) ||
        bytes.size() != wqx::bk4980::FLASH_SIZE) {
        std::fprintf(stderr, "savetest: bad flash size %zu (want %zu)\n",
                     bytes.size(), wqx::bk4980::FLASH_SIZE);
        return 1;
    }

    // Simulate the firmware writing progress into flash (a game-data page).
    const char *marker = "PROGRESS-SAVE-42";
    const size_t kOffset = 0x20000;  // inside the loaded game area
    std::memset(&bytes[kOffset], 0, 64);
    std::memcpy(&bytes[kOffset], marker, std::strlen(marker));
    const std::string marked = base + "/marked.flash";
    if (!WriteFileBytes(marked.c_str(), bytes) ||
        !wqx::bk4980::LoadFlashFromFile(marked.c_str())) {
        std::fprintf(stderr, "savetest: inject marker failed\n");
        return 1;
    }

    // Save again with progress present, then wipe the live flash.
    const std::string state2 = base + "/s2.state";
    const std::string flash2 = base + "/s2.flash";
    if (!wqx::bk4980::SaveSnapshotAtomic(state2.c_str(), flash2.c_str())) {
        std::fprintf(stderr, "savetest: second save failed\n");
        return 1;
    }
    if (!wqx::bk4980::LoadFlashFromFile(flash.c_str())) {
        std::fprintf(stderr, "savetest: wipe flash failed\n");
        return 1;
    }

    // Atomicity: a failed second write (unwritable flash path) must NOT leave
    // a new state file paired with the old flash. Give the flash path a
    // directory that doesn't exist so staging fails, then check the existing
    // good pair (state/flash) is untouched.
    std::vector<uint8_t> beforeState, beforeFlash;
    if (!ReadFileBytes(state.c_str(), beforeState) ||
        !ReadFileBytes(flash.c_str(), beforeFlash)) {
        std::fprintf(stderr, "savetest: read baseline failed\n");
        return 1;
    }
    const std::string badDirFlash = base + "/no_such_dir/s.flash";
    if (wqx::bk4980::SaveSnapshotAtomic(state.c_str(), badDirFlash.c_str())) {
        std::fprintf(stderr, "savetest: atomic save with bad flash path succeeded\n");
        return 1;
    }
    std::vector<uint8_t> afterState, afterFlash;
    if (!ReadFileBytes(state.c_str(), afterState) ||
        !ReadFileBytes(flash.c_str(), afterFlash) ||
        afterState != beforeState || afterFlash != beforeFlash) {
        std::fprintf(stderr, "savetest: failed save corrupted the old pair\n");
        return 1;
    }

    // Reload exactly like the App: state first (rebuilds bank pointers), then
    // flash. Confirm both the marker and the whole image come back.
    if (!wqx::bk4980::LoadStateFromFile(state2.c_str()) ||
        !wqx::bk4980::LoadFlashFromFile(flash2.c_str())) {
        std::fprintf(stderr, "savetest: reload failed\n");
        return 1;
    }
    const std::string verify = base + "/verify.flash";
    if (!wqx::bk4980::SaveFlashToFile(verify.c_str())) {
        std::fprintf(stderr, "savetest: verify dump failed\n");
        return 1;
    }
    std::vector<uint8_t> restored, saved;
    if (!ReadFileBytes(verify.c_str(), restored) ||
        !ReadFileBytes(flash2.c_str(), saved) || restored != saved) {
        std::fprintf(stderr, "savetest: flash image mismatch after reload\n");
        return 1;
    }
    if (std::memcmp(&restored[kOffset], marker, std::strlen(marker)) != 0) {
        std::fprintf(stderr, "savetest: progress marker LOST after reload\n");
        return 1;
    }

    // Negative check: a rejected flash load must leave the live flash intact.
    // Dump the current live image, try a truncated file, then confirm nothing
    // changed — the core keeps running on the last good flash on failure.
    const std::string beforeBad = base + "/before_bad.flash";
    const std::string afterBad = base + "/after_bad.flash";
    if (!wqx::bk4980::SaveFlashToFile(beforeBad.c_str())) {
        std::fprintf(stderr, "savetest: dump before bad load failed\n");
        return 1;
    }
    const std::string bad = base + "/bad.flash";
    WriteFileBytes(bad.c_str(), std::vector<uint8_t>(16, 0xff));
    if (wqx::bk4980::LoadFlashFromFile(bad.c_str())) {
        std::fprintf(stderr, "savetest: truncated flash was accepted\n");
        return 1;
    }
    if (!wqx::bk4980::SaveFlashToFile(afterBad.c_str())) {
        std::fprintf(stderr, "savetest: dump after bad load failed\n");
        return 1;
    }
    std::vector<uint8_t> beforeBytes, afterBytes;
    if (!ReadFileBytes(beforeBad.c_str(), beforeBytes) ||
        !ReadFileBytes(afterBad.c_str(), afterBytes) ||
        beforeBytes != afterBytes) {
        std::fprintf(stderr, "savetest: rejected load corrupted live flash\n");
        return 1;
    }

    std::printf("savetest PASS: state=%zu flash=%zu bytes, progress round-tripped\n",
                wqx::bk4980::StateSize(), wqx::bk4980::FLASH_SIZE);
    return 0;
}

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
    if (argc >= 2 && std::strcmp(argv[1], "--savetest") == 0) {
        if (argc < 5) {
            std::fprintf(stderr,
                "usage: %s --savetest <systemdir> <gam-path> <workdir>\n", argv[0]);
            return 2;
        }
        return RunSaveTest(argv[2], argv[3], argv[4]);
    }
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
