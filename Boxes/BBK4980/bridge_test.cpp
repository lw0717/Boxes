// Headless smoke test for the wqx::bk4980 bridge. Drives the vendored core
// only through the public bridge API and writes the 159x96 LCD as a PBM.
//
//   bridge_test <systemdir> <frames> <out.pbm> [keycode]
//   bridge_test --keymap <systemdir>
//   bridge_test --keys <systemdir> <frames> <out.pbm>
//   bridge_test --game <systemdir> <gam-path> <frames> <out.pbm>
//   bridge_test --savetest <systemdir> <gam-path> <workdir>
//   bridge_test --verify <systemdir> <workdir>
//
// <systemdir> is the directory that CONTAINS gam4980/8.BIN and gam4980/E.BIN.
// ROMs are never read from anywhere under the repository.
#include "bk4980_bridge.h"

#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
#include <sys/stat.h>
#include <unistd.h>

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

// Create <workdir> if missing so --savetest / --verify work with a fresh path.
static bool EnsureDir(const char *path) {
    if (!path || !*path) return false;
    struct stat st;
    if (::stat(path, &st) == 0) return S_ISDIR(st.st_mode);
    if (errno != ENOENT) return false;
    if (::mkdir(path, 0700) == 0) return true;
    // Another process may have created it; EEXIST is only OK for a directory.
    return errno == EEXIST && ::stat(path, &st) == 0 && S_ISDIR(st.st_mode);
}

// Verify that a snapshot (state + flash sidecar) really round-trips in-game
// progress. The core's state excludes flash, so a game progress byte written
// into flash must come back via LoadFlashFromFile. We inject a marker into a
// game-data flash page, save, wipe the live flash, reload state+flash in the
// same order the App backend uses, then confirm the marker is restored.
static int RunSaveTest(const char *systemDir, const char *gamPath, const char *workDir) {
    if (!EnsureDir(workDir)) {
        std::fprintf(stderr, "savetest: cannot create workdir: %s\n", workDir);
        return 1;
    }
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
// tail (0x2017, key-IRQ on). 0x00 (power) is ignored by sys_keydown (the App
// handles power-off itself), so verify separately that it is a no-op.
static int RunKeymapTest(const char *systemDir) {
    wqx::bk4980::BK4980Config cfg;
    cfg.system_dir = systemDir;
    if (!wqx::bk4980::Initialize(cfg)) {
        std::fprintf(stderr, "keymap: init failed (missing ROM?)\n");
        return 1;
    }
    size_t n = wqx::bk4980::StateSize();
    std::vector<unsigned char> state(n), before(n), after(n);
    if (!wqx::bk4980::SaveState(&before[0], n)) return 1;
    wqx::bk4980::SetKey(0x00);
    if (!wqx::bk4980::SaveState(&after[0], n)) return 1;
    if (before[0x24e] != after[0x24e] || before[0x2017] != after[0x2017]) {
        std::fprintf(stderr, "keymap: 0x00 (power) must be ignored by the core\n");
        return 1;
    }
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

// Regression test for timing, RTC, snapshot rollback and staged ROM cleanup.
// Uses only the public bridge API; sys_state offsets match src/libretro.c:
// _STCTCON=0x22e, _RTCSEC=0x234, _RTCMIN=0x235, _RTCHR=0x236.
static int RunVerifyTest(const char *systemDir, const char *workDir) {
    if (!EnsureDir(workDir)) {
        std::fprintf(stderr, "verify: cannot create workdir: %s\n", workDir);
        return 1;
    }
    wqx::bk4980::BK4980Config cfg;
    cfg.system_dir = systemDir;
    if (!wqx::bk4980::Initialize(cfg)) {
        std::fprintf(stderr, "verify: init failed (missing ROM?)\n");
        return 1;
    }
    size_t n = wqx::bk4980::StateSize();
    std::vector<uint8_t> state(n);
    if (!wqx::bk4980::SaveState(&state[0], n)) return 1;
    state[0x22e] |= 0x40;  // enable RTC in _STCTCON
    state[0x234] = 10;     // _RTCSEC
    state[0x235] = 20;     // _RTCMIN
    state[0x236] = 12;     // _RTCHR
    if (!wqx::bk4980::LoadState(&state[0], n)) return 1;

    // 50 x 20ms = 1000ms -> 60 frames at 60fps (the old quantizer gave 50).
    for (int i = 0; i < 50; ++i) wqx::bk4980::RunTimeSliceMs(20);
    if (wqx::bk4980::FrameCount() != 60) {
        std::fprintf(stderr, "verify: 50x20ms gave %llu frames (want 60)\n",
                     (unsigned long long)wqx::bk4980::FrameCount());
        return 1;
    }
    if (!wqx::bk4980::SaveState(&state[0], n)) return 1;
    uint8_t sec60 = state[0x234];

    // Another 50 x 20ms -> 120 frames; frame_time callback -> sys_rtc() +1s.
    for (int i = 0; i < 50; ++i) wqx::bk4980::RunTimeSliceMs(20);
    if (wqx::bk4980::FrameCount() != 120) {
        std::fprintf(stderr, "verify: 100x20ms gave %llu frames (want 120)\n",
                     (unsigned long long)wqx::bk4980::FrameCount());
        return 1;
    }
    if (!wqx::bk4980::SaveState(&state[0], n)) return 1;
    if (state[0x234] != (uint8_t)(sec60 + 1)) {
        std::fprintf(stderr, "verify: RTC did not advance 1s (sec %u -> %u)\n",
                     sec60, state[0x234]);
        return 1;
    }
    // 5 more 20ms slices -> 6 frames (sub-frame time carried across slices).
    for (int i = 0; i < 5; ++i) wqx::bk4980::RunTimeSliceMs(20);
    if (wqx::bk4980::FrameCount() != 126) {
        std::fprintf(stderr, "verify: 5x20ms gave %llu frames (want 6)\n",
                     (unsigned long long)(wqx::bk4980::FrameCount() - 120));
        return 1;
    }

    // Bare state API must reject a mismatched size (upstream memcpy's size).
    std::vector<uint8_t> wrong(n + 1, 0);
    if (wqx::bk4980::SaveState(&wrong[0], n + 1) ||
        wqx::bk4980::LoadState(&wrong[0], n + 1) ||
        wqx::bk4980::SaveState(nullptr, 0) ||
        wqx::bk4980::LoadState(nullptr, 0) ||
        wqx::bk4980::SaveState(nullptr, n) ||
        wqx::bk4980::LoadState(nullptr, n)) {
        std::fprintf(stderr, "verify: bare state API accepted bad size/null\n");
        return 1;
    }
    if (n > 1) {
        std::vector<uint8_t> shortBuf(n - 1, 0);
        if (wqx::bk4980::SaveState(&shortBuf[0], n - 1) ||
            wqx::bk4980::LoadState(&shortBuf[0], n - 1)) {
            std::fprintf(stderr, "verify: bare state API accepted short size\n");
            return 1;
        }
    }

    // Loading a state must redraw the LCD immediately without advancing
    // FrameCount: blank the display RAM in a snapshot and compare the LCD.
    uint8_t lcdBefore[wqx::bk4980::LCD_BUFFER_SIZE];
    uint8_t lcdAfter[wqx::bk4980::LCD_BUFFER_SIZE];
    if (!wqx::bk4980::CopyLcdBuffer(lcdBefore)) return 1;
    std::vector<uint8_t> blanked(n);
    if (!wqx::bk4980::SaveState(&blanked[0], n)) return 1;
    std::memset(&blanked[0x400], 0, 0x1000);
    uint64_t framesBefore = wqx::bk4980::FrameCount();
    if (!wqx::bk4980::LoadState(&blanked[0], n) ||
        !wqx::bk4980::CopyLcdBuffer(lcdAfter)) return 1;
    if (wqx::bk4980::FrameCount() != framesBefore ||
        std::memcmp(lcdBefore, lcdAfter, sizeof(lcdBefore)) == 0) {
        std::fprintf(stderr, "verify: LCD not refreshed on state load\n");
        return 1;
    }

    // Snapshot rollback: make the flash path a directory so staging succeeds
    // but the commit rename fails after the state commit. The prior state must
    // be restored byte-for-byte.
    const std::string base(workDir);
    const std::string statePath = base + "/verify.state";
    const std::string flashPath = base + "/verify.flash";
    wqx::bk4980::SetKey(0x01);
    if (!wqx::bk4980::SaveSnapshotAtomic(statePath.c_str(), flashPath.c_str())) {
        std::fprintf(stderr, "verify: baseline snapshot failed\n");
        return 1;
    }
    std::vector<uint8_t> oldState;
    if (!ReadFileBytes(statePath.c_str(), oldState)) return 1;
    std::remove(flashPath.c_str());
    if (::mkdir(flashPath.c_str(), 0700) != 0) {
        std::fprintf(stderr, "verify: could not create flash dir\n");
        return 1;
    }
    wqx::bk4980::SetKey(0x02);
    if (wqx::bk4980::SaveSnapshotAtomic(statePath.c_str(), flashPath.c_str())) {
        std::fprintf(stderr, "verify: save with unwritable flash path succeeded\n");
        return 1;
    }
    std::vector<uint8_t> afterState;
    if (!ReadFileBytes(statePath.c_str(), afterState) || afterState != oldState) {
        std::fprintf(stderr, "verify: state not rolled back after flash commit failure\n");
        return 1;
    }
    ::rmdir(flashPath.c_str());

    // A corrupt flash sidecar must reject the entire pair load without
    // applying the new CPU/RAM state (which would pair with the old flash).
    {
        wqx::bk4980::SetKey(0x03);
        if (!wqx::bk4980::SaveSnapshotAtomic(statePath.c_str(), flashPath.c_str())) {
            std::fprintf(stderr, "verify: pair baseline snapshot failed\n");
            return 1;
        }
        const std::string liveState = base + "/verify_live.state";
        const std::string liveFlash = base + "/verify_live.flash";
        std::vector<uint8_t> beforeState, beforeFlash, badFlash;
        if (!wqx::bk4980::SaveStateToFile(liveState.c_str()) ||
            !wqx::bk4980::SaveFlashToFile(liveFlash.c_str()) ||
            !ReadFileBytes(liveState.c_str(), beforeState) ||
            !ReadFileBytes(liveFlash.c_str(), beforeFlash) ||
            !ReadFileBytes(flashPath.c_str(), badFlash)) {
            return 1;
        }
        badFlash.resize(wqx::bk4980::FLASH_SIZE - 1);
        FILE *f = std::fopen(flashPath.c_str(), "wb");
        if (!f) return 1;
        bool wrote = std::fwrite(&badFlash[0], 1, badFlash.size(), f) == badFlash.size();
        if (std::fclose(f) != 0 || !wrote) return 1;
        if (wqx::bk4980::LoadSnapshotPairFromFile(statePath.c_str(),
                                                  flashPath.c_str())) {
            std::fprintf(stderr, "verify: corrupt sidecar pair was accepted\n");
            return 1;
        }
        if (!wqx::bk4980::SaveStateToFile(liveState.c_str()) ||
            !wqx::bk4980::SaveFlashToFile(liveFlash.c_str())) return 1;
        std::vector<uint8_t> afterState, afterFlash;
        if (!ReadFileBytes(liveState.c_str(), afterState) ||
            !ReadFileBytes(liveFlash.c_str(), afterFlash) ||
            afterState != beforeState || afterFlash != beforeFlash) {
            std::fprintf(stderr, "verify: corrupt sidecar modified live state/flash\n");
            return 1;
        }
        // Restore a valid pair and confirm it loads together.
        if (!wqx::bk4980::SaveSnapshotAtomic(statePath.c_str(), flashPath.c_str()) ||
            !LWBK4980StateLooksValid(statePath.c_str()) ||
            !LWBK4980FlashLooksValid(flashPath.c_str()) ||
            !wqx::bk4980::LoadSnapshotPairFromFile(statePath.c_str(),
                                                   flashPath.c_str())) {
            std::fprintf(stderr, "verify: valid snapshot pair failed to load\n");
            return 1;
        }
        // A truncated old state must not block saving: overwriting it with a
        // fresh consistent pair is how the user repairs a damaged slot.
        {
            FILE *f = std::fopen(statePath.c_str(), "wb");
            if (!f) return 1;
            bool wrote = std::fwrite(&badFlash[0], 1, n - 1, f) == n - 1;
            if (std::fclose(f) != 0 || !wrote) return 1;
        }
        if (LWBK4980StateLooksValid(statePath.c_str()) ||
            !LWBK4980FlashLooksValid(flashPath.c_str()) ||
            !wqx::bk4980::SaveSnapshotAtomic(statePath.c_str(), flashPath.c_str()) ||
            !LWBK4980StateLooksValid(statePath.c_str()) ||
            !wqx::bk4980::LoadSnapshotPairFromFile(statePath.c_str(),
                                                   flashPath.c_str())) {
            std::fprintf(stderr, "verify: could not repair a corrupt state/flash pair\n");
            return 1;
        }
        std::remove(liveState.c_str());
        std::remove(liveFlash.c_str());
    }

    // sys_load() reads gam[0x40..0x45] and gam[6..0x0f] unconditionally; a
    // short .gam must be rejected before the core can read past the buffer.
    {
        std::vector<uint8_t> tiny(0x45, 0);
        if (wqx::bk4980::LoadGameFromData(&tiny[0], tiny.size()) ||
            wqx::bk4980::LoadGameFromData(nullptr, 0x46) ||
            wqx::bk4980::ShutdownRequested()) {
            std::fprintf(stderr, "verify: short .gam was not rejected cleanly\n");
            return 1;
        }
    }

    // A BRK during the redraw frame of LoadState must not leave g_exitDetected
    // set (only g_shutdown was restored before): craft a state with PC at a
    // 0x00 (BRK) opcode in page 1 (sys.ram), then verify a normal key press
    // can still capture a pre-key snapshot afterwards.
    {
        std::vector<uint8_t> brk(n, 0);
        if (!wqx::bk4980::SaveState(&brk[0], n)) return 1;
        brk[0x0100] = 0x00;  // BRK opcode
        brk[0x8000] = 0x00;  // cpu.pc = 0x0100 (sys_state: ram[0x8000] + s6502_t)
        brk[0x8001] = 0x01;
        if (!wqx::bk4980::LoadState(&brk[0], n) ||
            wqx::bk4980::ShutdownRequested()) {
            std::fprintf(stderr, "verify: BRK during redraw killed the load\n");
            return 1;
        }
        const std::string preState = base + "/prekey.state";
        const std::string preFlash = base + "/prekey.flash";
        wqx::bk4980::SetKey(0x01);
        if (!wqx::bk4980::SavePreKeySnapshotAtomic(preState.c_str(),
                                                   preFlash.c_str())) {
            std::fprintf(stderr, "verify: pre-key snapshot frozen after redraw BRK\n");
            return 1;
        }
    }

    // A pre-key snapshot must expire: a BRK long after the key press must not
    // resurrect an old CPU state paired with current flash. Re-init first so
    // the core is no longer sitting on the crafted BRK state above.
    if (!wqx::bk4980::Initialize(cfg)) {
        std::fprintf(stderr, "verify: re-init before pre-key expiry failed\n");
        return 1;
    }
    {
        const std::string preState = base + "/prekey_expired.state";
        const std::string preFlash = base + "/prekey_expired.flash";
        // A slower exit (e.g. 60 frames of exit animation, or 4x speedUp)
        // must still be able to save the AUTO snapshot.
        wqx::bk4980::SetKey(0x01);
        wqx::bk4980::RunFrames(60);
        if (!wqx::bk4980::SavePreKeySnapshotAtomic(preState.c_str(),
                                                   preFlash.c_str())) {
            std::fprintf(stderr, "verify: in-window pre-key snapshot was rejected\n");
            return 1;
        }
        wqx::bk4980::SetKey(0x01);
        wqx::bk4980::RunFrames(601);
        if (wqx::bk4980::SavePreKeySnapshotAtomic(preState.c_str(),
                                                  preFlash.c_str())) {
            std::fprintf(stderr, "verify: stale pre-key snapshot was accepted\n");
            return 1;
        }
    }

    // A state sitting on the 0x0260 BRK trap must be rejected by every loader
    // (this is what a post-BRK AUTO snapshot looks like) without modifying the
    // live state.
    {
        std::vector<uint8_t> live(n), trap(n);
        if (!wqx::bk4980::SaveState(&live[0], n) ||
            !wqx::bk4980::SaveState(&trap[0], n)) return 1;
        trap[0x260] = 0x00;
        trap[0x8000] = 0x60;
        trap[0x8001] = 0x02;
        const std::string trapState = base + "/trap.state";
        const std::string trapFlash = base + "/trap.flash";
        FILE *f = std::fopen(trapState.c_str(), "wb");
        if (!f) return 1;
        bool wrote = std::fwrite(&trap[0], 1, n, f) == n;
        if (std::fclose(f) != 0 || !wrote) return 1;
        if (!wqx::bk4980::SaveFlashToFile(trapFlash.c_str())) return 1;
        if (wqx::bk4980::LoadState(&trap[0], n) ||
            wqx::bk4980::LoadStateFromFile(trapState.c_str()) ||
            wqx::bk4980::LoadSnapshotPairFromFile(trapState.c_str(),
                                                  trapFlash.c_str()) ||
            LWBK4980StateLooksValid(trapState.c_str())) {
            std::fprintf(stderr, "verify: BRK trap state was accepted\n");
            return 1;
        }
        std::vector<uint8_t> after(n);
        if (!wqx::bk4980::SaveState(&after[0], n) || after != live) {
            std::fprintf(stderr, "verify: rejected trap state modified live state\n");
            return 1;
        }
    }

    // Staged ROM cleanup must not leave a dangling g_system_dir for retro_init.
    const std::string font = std::string(systemDir) + "/gam4980/8.BIN";
    const std::string sysrom = std::string(systemDir) + "/gam4980/E.BIN";
    wqx::bk4980::BK4980Config stagedCfg;
    stagedCfg.font_rom_path = font.c_str();
    stagedCfg.system_rom_path = sysrom.c_str();
    if (!wqx::bk4980::Initialize(stagedCfg)) {
        std::fprintf(stderr, "verify: staged ROM init failed\n");
        return 1;
    }
    wqx::bk4980::CleanupStagedRomFiles();
    if (!wqx::bk4980::Initialize(cfg)) {
        std::fprintf(stderr, "verify: re-init after staged ROM cleanup failed\n");
        return 1;
    }

    // A failed Initialize must report shutdown via ShutdownRequested() and
    // must not let SetKey/RunTimeSlice reach an uninitialized core. Cover both
    // failure paths: ROM staging failure (retro_init never ran, so core
    // mem_ir/mem_iw are NULL) and missing ROM inside retro_init().
    // ClearCallbacks() is defense-in-depth; its cleared frame-time callback is
    // not observable through the public API while g_shutdown is set.
    {
        // Wrong-sized E.BIN must be rejected before retro_init (the core's
        // init loop is bounded, but a 1-byte ROM must fail immediately).
        const std::string badE = std::string(workDir) + "/bad_E.BIN";
        std::vector<uint8_t> oneByte(1, 0);
        FILE *f = std::fopen(badE.c_str(), "wb");
        if (!f) return 1;
        bool wrote = std::fwrite(&oneByte[0], 1, 1, f) == 1;
        if (std::fclose(f) != 0 || !wrote) return 1;
        wqx::bk4980::BK4980Config badSized;
        badSized.font_rom_path = font.c_str();
        badSized.system_rom_path = badE.c_str();
        if (wqx::bk4980::Initialize(badSized) ||
            !wqx::bk4980::ShutdownRequested()) {
            std::fprintf(stderr, "verify: wrong-sized E.BIN was not rejected\n");
            return 1;
        }
    }
    {
        wqx::bk4980::BK4980Config badCfg;
        badCfg.system_dir = "/nonexistent/bbk4980_missing_roms";
        if (wqx::bk4980::Initialize(badCfg) ||
            !wqx::bk4980::ShutdownRequested()) {
            std::fprintf(stderr, "verify: failed init (missing ROM) did not report shutdown\n");
            return 1;
        }
        wqx::bk4980::SetKey(0x01);
        wqx::bk4980::RunTimeSlice();
    }
    {
        wqx::bk4980::BK4980Config badCfg;
        badCfg.system_dir = "";
        badCfg.font_rom_path = "/nonexistent/bbk4980_missing_8.BIN";
        badCfg.system_rom_path = "/nonexistent/bbk4980_missing_E.BIN";
        if (wqx::bk4980::Initialize(badCfg) ||
            !wqx::bk4980::ShutdownRequested()) {
            std::fprintf(stderr, "verify: failed init (staging) did not report shutdown\n");
            return 1;
        }
        wqx::bk4980::SetKey(0x01);
        wqx::bk4980::RunTimeSlice();
        wqx::bk4980::RunTimeSliceMs(20);
    }

    std::printf("verify PASS: 60fps accumulator, RTC tick, state API guards, "
                "immediate LCD refresh, snapshot rollback, pair load guard, "
                "short .gam guard, BRK trap rejection, wrong-sized ROM guard, "
                "redraw BRK recovery, pre-key expiry, staged ROM cleanup, "
                "failed init shutdown & safety\n");
    return 0;
}

int main(int argc, char **argv) {
    if (argc >= 2 && std::strcmp(argv[1], "--verify") == 0) {
        if (argc < 4) {
            std::fprintf(stderr,
                "usage: %s --verify <systemdir> <workdir>\n", argv[0]);
            return 2;
        }
        return RunVerifyTest(argv[2], argv[3]);
    }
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
    if (argc >= 2 && std::strcmp(argv[1], "--keys") == 0) {
        if (argc < 5) {
            std::fprintf(stderr, "usage: %s --keys <systemdir> <frames> <out.pbm>\n", argv[0]);
            return 2;
        }
        wqx::bk4980::BK4980Config cfg;
        cfg.system_dir = argv[2];
        int frames = std::atoi(argv[3]);
        if (frames <= 0) {
            std::fprintf(stderr, "keys test: invalid frame count %d\n", frames);
            return 2;
        }
        if (!wqx::bk4980::Initialize(cfg)) {
            std::fprintf(stderr, "keys test: init failed (missing ROM?)\n");
            return 1;
        }
        // Deterministic key events at frame fractions; the core treats every
        // SetKey as a keydown event (no key-up path in libretro keyboard_cb).
        struct KeyEvent { int frame; uint8_t code; };
        const KeyEvent events[] = {
            { frames / 4, 0x00 },       // ON/OFF
            { frames / 2, 0x2F },       // 输入
            { frames * 3 / 4, 0x2E },   // 跳出
        };
        int injected = 0;
        for (int frame = 1; frame <= frames; ++frame) {
            for (const auto &ev : events) {
                if (ev.frame > 0 && frame == ev.frame) {
                    wqx::bk4980::SetKey(ev.code);
                    ++injected;
                }
            }
            wqx::bk4980::RunFrames(1);
        }
        uint8_t lcd[wqx::bk4980::LCD_BUFFER_SIZE];
        if (!wqx::bk4980::CopyLcdBuffer(lcd)) {
            std::fprintf(stderr, "keys test: no video frame\n");
            return 1;
        }
        FILE *f = std::fopen(argv[4], "wb");
        if (!f) { std::perror("fopen"); return 1; }
        std::fprintf(f, "P4\n%d %d\n", wqx::bk4980::LCD_WIDTH, wqx::bk4980::LCD_HEIGHT);
        std::fwrite(lcd, 1, sizeof(lcd), f);
        std::fclose(f);
        int lit = 0;
        for (size_t i = 0; i < sizeof(lcd); ++i) {
            uint8_t b = lcd[i];
            while (b) { lit += (b & 1); b >>= 1; }
        }
        std::printf("keys test: frames=%llu injected=%d lit_dots=%d/%d -> %s\n",
                    (unsigned long long)wqx::bk4980::FrameCount(), injected,
                    lit, wqx::bk4980::LCD_WIDTH * wqx::bk4980::LCD_HEIGHT, argv[4]);
        return 0;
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
