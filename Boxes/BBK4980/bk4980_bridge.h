// Bridge for the vendored gam4980 libretro core.
//
// The vendored core is kept byte-for-byte identical to upstream. This bridge
// acts as a minimal libretro host: it installs callback stubs, points the core
// at a ROM directory, and exposes the same API shape as nc1020.h so Boxes can
// drive 4980 through LWWQXMachineBackend.
//
// Only C++11 is required.

#ifndef WQX_BBK4980_BRIDGE_H
#define WQX_BBK4980_BRIDGE_H

#include <cstddef>
#include <cstdint>

namespace wqx {
namespace bk4980 {

// 4980 LCD is 159x96 1bpp; the core renders RGB565 with pitch (159+1)*2.
static const int LCD_WIDTH  = 159;
static const int LCD_HEIGHT = 96;
// 1 byte per 8 pixels, rows padded to whole bytes: 20 bytes * 96 rows.
static const int LCD_BUFFER_SIZE = 20 * 96;

struct BK4980Config {
    // Directory that contains gam4980/8.BIN and gam4980/E.BIN.
    // The core appends "/gam4980" and opens "<romdir>/gam4980/{8,E}.BIN".
    const char *system_dir;

    // Optional: explicit font/system ROM file paths. When both are non-null,
    // the bridge stages them into a private temp system dir as gam4980/8.BIN
    // and gam4980/E.BIN, and ignores `system_dir`. This lets the App point
    // directly at files in its Documents/rom_pool without copying archives.
    const char *font_rom_path = nullptr;   // 8.BIN
    const char *system_rom_path = nullptr; // E.BIN

    BK4980Config() : system_dir(nullptr) {}
};

// The vendored core keeps all state in process-global statics; the bridge is
// likewise single-instance and NOT thread-safe. Initialize() resets the core
// and the staged ROM directory, so do not run two 4980 backends concurrently
// or call bridge APIs from multiple threads without external serialization.
//
// Install libretro callback stubs, then call retro_init(). Loads 8.BIN/E.BIN
// from <system_dir>/gam4980/ (or the staged explicit paths) and runs the core's
// initialization loop. Returns false on staging failure, wrong-sized ROMs
// (both must be exactly 2 MiB), or if the core calls SHUTDOWN (e.g. missing
// ROM); in both cases ShutdownRequested() becomes true and RunTimeSlice() is
// blocked so the uninitialized core is never entered.
bool Initialize(const BK4980Config &cfg);

// Advance one 1/60s video frame (core runs at fixed 60fps timing).
void RunTimeSlice();

// Advance n frames.
void RunFrames(int frames);

// Advance approximately ms milliseconds, carrying fractional frames across
// calls to match the core's fixed 60fps timing.
void RunTimeSliceMs(int ms);

// Inject a 4980 keycode (0x00..0x3f, see enum _key in libretro.c) as a key
// press. The core maps keycode -> keycode-in-RAM and raises the key IRQ;
// 0x00 (KEY_ON_OFF) is ignored by the core's sys_keydown() and is handled by
// the App's power path instead.
void SetKey(uint8_t code);

// Load a .gam game/data file into the core's flash and jump to its entry.
// This is the libretro retro_load_game() path (sys_load). Must be called
// after Initialize(). Core rejects files larger than 0x1e0000 (1920 KiB);
// the bridge also requires at least 0x46 bytes, the minimum header sys_load()
// reads.
// Returns false on null/short/oversized data or before Initialize().
bool LoadGameFromData(const uint8_t *data, size_t size);
bool LoadGameFromFile(const char *path);

// Copy the current LCD as 1bpp, row-major, MSB-first, 20 bytes per row.
// A set bit means lit (black dot), matching the PGM convention used by the
// nc3000 bridge. Returns false before Initialize().
bool CopyLcdBuffer(uint8_t out[LCD_BUFFER_SIZE]);

// Save/load full emulator state (RAM + CPU + bank registers + flash cmd).
// Size is stable; query via StateSize(), and SaveState/LoadState reject any
// other size. Loads also redraw the LCD immediately without advancing the
// frame counter. A snapshot whose CPU sits on the 0x0260 BRK trap with
// RAM[0x260] == 0 is rejected (it would immediately exit on the next frame).
// NOTE: this snapshot excludes the flash *contents*; use the flash helpers
// below to persist in-game progress.
size_t StateSize();
bool SaveState(void *dst, size_t size);
bool LoadState(const void *src, size_t size);

// File-level state helpers for the App backend (writes/reads StateSize()
// bytes). Both use an atomic temp-file + rename on save.
bool SaveStateToFile(const char *path);
bool LoadStateFromFile(const char *path);
// Load a (state, flash) pair together. Both files are fully read and validated
// before either is applied, so a corrupt/missing sidecar never pairs an old
// CPU/RAM state with current flash. Returns false without changing live state
// or flash when either file is unreadable, has the wrong size, or is a BRK
// trap snapshot.
bool LoadSnapshotPairFromFile(const char *statePath, const char *flashPath);

// Full writable flash image. The core's sys.flash is 0x200000 bytes; it only
// exposes the first 0x14000 as RETRO_MEMORY_SAVE_RAM, but in-game saves live
// higher up (sys.flash+0xf000..0x17000), so snapshot the whole image. A
// complete machine snapshot is the state file PLUS a flash sidecar.
static const size_t FLASH_SIZE = 0x200000;

// Save/load the entire flash image to/from a sidecar file. Save is atomic
// (temp file + rename); load rejects files whose size != FLASH_SIZE. Both
// address the flash through retro_get_memory_data(RETRO_MEMORY_SAVE_RAM).
bool SaveFlashToFile(const char *path);
bool LoadFlashFromFile(const char *path);

// Save a complete snapshot as a PAIR: state file + flash sidecar. Both are
// staged to temp files first; if either stage fails, neither destination is
// touched. On commit, if the state rename succeeds but the flash rename fails,
// the state is rolled back to its previous bytes (or removed if none existed)
// so a failed save does not leave a new state paired with an old flash. This
// mirrors NC1020's SaveNC1020Atomic(), minus true cross-file transactionality.
// Returns false without writing when the live CPU is on the BRK trap.
bool SaveSnapshotAtomic(const char *statePath, const char *flashPath);

// Save the state captured immediately before the last key injection, paired
// with the current flash, as an atomic state+sidecar pair. Used when the core
// exits a .gam via BRK_HOOK: saving the live (post-BRK) state would put PC in
// the 0x0260 BRK trap and make the next launch exit immediately. Returns false
// if no pre-key state was captured, or if shutdown happened more than 600
// emulated frames (10s at 1x) after the key press (avoiding a stale snapshot
// for event-driven BRKs without truncating slow game exits).
bool SavePreKeySnapshotAtomic(const char *statePath, const char *flashPath);

// The core has no audio output callback wired up (confirmed by source
// inspection). Kept for API parity with nc1020.h; always returns 0 / false.
size_t ReadAudio(int16_t *dst, size_t frames);
bool HasAudio();

// Remove the temp dir created by staging (if any). Safe to call repeatedly;
// the next Initialize() also cleans up. Call from the backend's dealloc so a
// final staged ROM dir does not survive process exit.
void CleanupStagedRomFiles();

// True if the core requested libretro SHUTDOWN (e.g. missing ROM).
bool ShutdownRequested();

// Number of retro_run() frames executed since Initialize().
uint64_t FrameCount();

}  // namespace bk4980
}  // namespace wqx

/// Snapshot integrity checks for the UI: exact byte-size checks matching
/// LoadSnapshotPairFromFile's size requirements, without reading the full
/// payload on the main thread. Strict loading still validates the full files.
/// A missing flash sidecar is valid (legacy state-only saves).
extern "C" bool LWBK4980StateLooksValid(const char *path);
extern "C" bool LWBK4980FlashLooksValid(const char *path);

#endif  // WQX_BBK4980_BRIDGE_H
