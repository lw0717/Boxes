#ifndef NC3000_BRIDGE_H_
#define NC3000_BRIDGE_H_

// C++ bridge that exposes the vendored GPL-3.0 NC3000 core through the same
// minimal API shape used by Boxes' nc1020.h.  The core itself is in
// Boxes/NC3000/src_nc3000; this header is the only file Boxes needs to include.
//
// NOTE (licensing): linking this bridge makes the calling binary a derivative
// work of GPL-3.0 code.  See Boxes/NC3000/README.md.

#include <stddef.h>
#include <stdint.h>
#include <string>

namespace wqx {
namespace nc3000 {

// Files: NOR dump path, NAND dump path, optional nand0 path, optional state path.
// An empty nand0 path makes the core synthesize a 64-page all-FF image.
struct NC3000Config {
    std::string nor_path;
    std::string nand_path;
    std::string nand0_path;
    std::string state_path;
};

// Initialize the core with explicit dump paths and start from a clean reset.
// When autoResume is false, master flash and dirty maps are left clean and no
// state or overlay file is pre-loaded (caller drives resume explicitly via
// LoadState(true), avoiding double-loading state and master flash).
void Initialize(const NC3000Config& config, bool autoResume = true);

// Run one millisecond of emulated time.  `speed_up` is accepted for API
// parity with nc1020; the reference core controls speed via its own globals.
void RunTimeSlice(size_t milliseconds, bool speed_up);

/// Set the core's cycle multiplier.  1.0 is normal speed; values > 1 run the
/// CPU and its timers faster.  The app uses 4.0 for its speed-up button.
void SetSpeedMultiplier(double multiplier);

// Inject a key by matrix coordinate (row 0..7, col 0..15).
void SetKeyMatrix(int row, int col, bool down);

// Inject a key by the NC3000 firmware key code used by the app's keyboard
// views (e.g. Q=0x20, Y=0x25, N=0x35, Z=0x30).  The bridge maps the key code
// to the real matrix (row, col) using the reference core's authoritative
// key table (src_nc3000/key_new.cpp), then calls SetKeyMatrix().
void SetKey(uint8_t key_code, bool down);

// Load a factory 061.dat firmware dump from `path` (64 KB, header 283D).
// Returns true if accepted.  No firmware bytes are stored by the bridge beyond
// the in-memory copy inside the DSP core.  Must be called before Initialize().
bool LoadFirmware(const std::string& path);
// Forget a firmware injected for a previous emulator.  Call before loading a
// new archive so a missing/invalid 061.dat cannot reuse stale DSP state.
void ClearFirmware();
// True if a real 061.dat firmware has been injected.
bool HasFirmware();

// Pull mixed PCM (16-bit signed mono) decoded by the core.  Returns the number
// of frames actually written (frames with no decoded audio are written as 0).
// Sample rate is reported by AudioSampleRate() (44100 Hz fixed output).
size_t ReadAudio(int16_t* out, size_t frames);
uint32_t AudioSampleRate();

// Copy the LCD into `buffer`.  Callers MUST provide at least 3200 bytes.
// Normal 1bpp mode writes 1600 bytes; NC3000/NC2000 grey mode (lcd_addr==0x1380)
// writes 3200 bytes of 2bpp data.  LWWQXLCDView allocates 3200 (WQX_LCD_CAPACITY)
// and decodes either 1bpp (first 1600 bytes) or 2bpp (all 3200 bytes) per
// IsGreyMode().
bool CopyLcdBuffer(uint8_t* buffer);

/// True while the emulated CPU is halted because IO 0x05 CKS == 7 (clk off).
/// This is the NC3000 core's equivalent of machine sleep.
bool IsMachineSleeping();

// True when the core is rendering the 4-grey 2bpp framebuffer (lcd_addr==0x1380).
// Query this together with CopyLcdBuffer under the same backend lock so the
// mode cannot change between the copy and the decode.
bool IsGreyMode();

// Load / save the emulator state from/to config.state_path.
// LoadState() validates BOTH the state file and its .flash overlay before
// touching live state, then reloads pristine master flash and layers this
// snapshot's overlay on top. Returns false without modifying CPU/RAM or
// flash if either file is missing/corrupt.
// Pass masterFlashAlreadyClean = true ONLY right after Initialize(cfg, false)
// with no intervening successful load: flash RAM is already pristine master
// and failed LoadState attempts are side-effect free, so baseline reload can
// be skipped. Normal callers leave it false.
bool LoadState(bool masterFlashAlreadyClean = false);
void SaveState();
// Same as SaveState(), but writes through a temporary file and also persists
// the machine's writable flash changes into <state path>.flash.  Returns NO
// if either file could not be written.
bool SaveStateAtomic();
// Persist only the flash overlay (e.g. when powering off without saving state).
bool SaveCurrentFlashOverlay();
// Persist the overlay to an explicit path (the auto-resume side-car).
bool SaveFlashOverlayTo(const std::string& path);
// Set the state file path used by LoadState/SaveState, and point the writable
// flash side-car path at "<path>.flash". The backend calls this to target a
// specific snapshot slot and then restores it back to AUTO afterwards.
void SetStatePath(const std::string& path);

// Reset the machine (warm reset).
void Reset();

}  // namespace nc3000
}  // namespace wqx

/// Lightweight C-linkage UI integrity checks (main-thread safe, O(1) size
/// checks with no full payload read): state magic/version + minimum length
/// (trailing bytes are accepted, matching load_state()), and overlay header +
/// exact file length (a missing overlay file is valid: it means pristine
/// master flash). Duplicate overlay page indices are only caught by the full
/// LWValidateFlashOverlayFile() used on load.
extern "C" bool LWNC3000StateLooksValid(const char *path);
extern "C" bool LWNC3000FlashOverlayLooksValid(const char *path);

#endif /* NC3000_BRIDGE_H_ */
