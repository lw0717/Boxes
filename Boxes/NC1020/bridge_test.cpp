// Headless smoke test for the wqx::nc1020 core. Drives the core only through
// the public nc1020.h API and writes the 160x80 1bpp LCD as a PGM.
//
//   bridge_test <romPath> <norFlashPath> <statesPath> <ms> <out.pgm>
//   bridge_test --savetest <romPath> <norFlashPath> <statesPath> <ms>
//
// <norFlashPath> and <statesPath> MUST be writable scratch paths: SaveNC1020Atomic
// stages temp files next to them. Never point them at an imported ROM dump.
#include "nc1020.h"

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>

namespace {

constexpr int kLcdWidth = 160;
constexpr int kLcdHeight = 80;
constexpr size_t kLcdBytes = kLcdWidth * kLcdHeight / 8;  // 1600

// Deterministic key sequence: power on, then a few navigation keys.
// Frame indices are 1-based; keys are released 8 frames later.
struct KeyEvent {
    int frame;
    uint8_t code;
};
const KeyEvent kKeyEvents[] = {
    {10, 0x0F},  // ON/OFF
    {60, 0x1A},  // Up
    {80, 0x18},  // Down
    {100, 0x1D}, // Enter / select
};

uint64_t HashLcd(const uint8_t *lcd) {
    uint64_t h = 14695981039346656037ULL;
    for (size_t i = 0; i < kLcdBytes; ++i) {
        h ^= lcd[i];
        h *= 1099511628211ULL;
    }
    return h;
}

unsigned CountLitDots(const uint8_t *lcd) {
    unsigned count = 0;
    for (size_t i = 0; i < kLcdBytes; ++i) {
        uint8_t b = lcd[i];
        while (b) {
            count += (b & 1u);
            b >>= 1;
        }
    }
    return count;
}

// Run a deterministic scenario and return the LCD hash and lit-dot count.
bool RunScenario(const char *romPath, const char *norPath, const char *statesPath,
                 int ms, uint64_t *outHash, unsigned *outLit, uint8_t *outLcd) {
    wqx::WqxRom cfg;
    cfg.romPath = romPath;
    cfg.norFlashPath = norPath;
    cfg.statesPath = statesPath;
    wqx::Initialize(cfg);
    wqx::LoadNC1020();

    constexpr int kKeyHoldFrames = 8;
    for (int frame = 1; frame <= ms; ++frame) {
        for (const auto &ev : kKeyEvents) {
            if (frame == ev.frame) wqx::SetKey(ev.code, true);
            if (frame == ev.frame + kKeyHoldFrames) wqx::SetKey(ev.code, false);
        }
        wqx::RunTimeSlice(1, false);
    }
    // Release any key still held when ms is shorter than the last event.
    for (const auto &ev : kKeyEvents) wqx::SetKey(ev.code, false);

    if (!wqx::CopyLcdBuffer(outLcd)) {
        std::fprintf(stderr, "nc1020 smoke: CopyLcdBuffer failed\n");
        return false;
    }
    *outHash = HashLcd(outLcd);
    *outLit = CountLitDots(outLcd);
    return true;
}

bool WritePgm(const char *path, const uint8_t *lcd) {
    FILE *f = std::fopen(path, "wb");
    if (!f) {
        std::perror("fopen");
        return false;
    }
    std::fprintf(f, "P5\n%d %d\n255\n", kLcdWidth, kLcdHeight);
    for (size_t i = 0; i < kLcdBytes; ++i) {
        for (int bit = 7; bit >= 0; --bit) {
            unsigned char pixel = (lcd[i] & (1u << bit)) ? 0x00 : 0xFF;
            std::fwrite(&pixel, 1, 1, f);
        }
    }
    return std::fclose(f) == 0;
}

}  // namespace

int main(int argc, char **argv) {
    bool savetest = false;
    int arg = 1;
    if (argc >= 2 && std::strcmp(argv[1], "--savetest") == 0) {
        savetest = true;
        arg = 2;
    }
    const int need = savetest ? 4 : 5;
    if (argc < arg + need) {
        std::fprintf(stderr,
                     "usage: %s [--savetest] <romPath> <norFlashPath> <statesPath> <ms> [out.pgm]\n",
                     argv[0]);
        return 2;
    }
    const char *romPath = argv[arg];
    const char *norPath = argv[arg + 1];
    const char *statesPath = argv[arg + 2];
    int ms = std::atoi(argv[arg + 3]);
    const char *pgmPath = savetest ? nullptr : argv[arg + 4];

    uint8_t lcd[kLcdBytes];
    uint64_t hash = 0;
    unsigned lit = 0;
    if (!RunScenario(romPath, norPath, statesPath, ms, &hash, &lit, lcd)) return 1;

    if (savetest) {
        // Atomic save of state + NOR backup, then reload from scratch and
        // verify the deterministic scenario reproduces the exact same LCD.
        if (!wqx::SaveNC1020Atomic()) {
            std::fprintf(stderr, "savetest: SaveNC1020Atomic failed\n");
            return 1;
        }
        uint64_t hash2 = 0;
        unsigned lit2 = 0;
        uint8_t lcd2[kLcdBytes];
        if (!RunScenario(romPath, norPath, statesPath, ms, &hash2, &lit2, lcd2)) return 1;
        if (hash2 != hash || lit2 != lit) {
            std::fprintf(stderr, "savetest: LCD mismatch after reload: %016llx vs %016llx\n",
                         static_cast<unsigned long long>(hash), static_cast<unsigned long long>(hash2));
            return 1;
        }
        std::printf("savetest PASS: %d ms, state+nor round-tripped, hash=%016llx\n",
                    ms, static_cast<unsigned long long>(hash));
        return 0;
    }

    if (!WritePgm(pgmPath, lcd)) return 1;
    std::printf("nc1020 smoke: %d ms -> %s lit_dots=%u/%u hash=%016llx\n",
                ms, pgmPath, lit, kLcdWidth * kLcdHeight,
                static_cast<unsigned long long>(hash));
    return 0;
}
