#include "nc3000_bridge.h"
#include "LWRuntimeProbe.h"

// Vendored GPL-3.0 core.  These headers are included with the same clang
// portability patches that tools/build_nc3000_ref.sh applies to its scratch
// copy; see that script for the exact transformations.
#include "comm.h"
#include "nc2000.h"
#include "state.h"
#include "cpu.h"
#include "display.h"
#include "spce061_bridge.h"
#include "sound.h"
#include "nc3000_keymap.h"
#include "flash_overlay.h"

#include <cstdio>
#include <cstring>
#include <vector>

// The core defines these globals in comm.cpp / key_new.cpp.
extern WqxRom nc2k_rom;
extern std::string rom_path;
extern struct nc2k_states_t nc2k_states;
void SetKeyWayback(int code_y, int code_x, bool down_or_up);
bool is_clk_off();
void warm_reset();
void super_switch();
void init_parameters();
void handle_rom();
void cold_reset();

// Globals the core expects its host to provide (main_headless.cpp normally
// defines these; the bridge replaces that host).
struct SDL_Window;
SDL_Window* window = nullptr;
uint8_t lcd_buf[SCREEN_WIDTH * SCREEN_HEIGHT / 8 * 2];

namespace wqx {
namespace nc3000 {

static NC3000Config g_config;

// NC1020's LoadStates() auto-wakes a saved sleep state so restoring never
// leaves a blank halted machine.  Do the equivalent here after any load.
static void AutoWakeAfterLoadIfNeeded() {
    if (is_clk_off()) {
        warm_reset();
    }
}

void Initialize(const NC3000Config& config, bool autoResume) {
    g_config = config;

    // Select NC3000 mode and the validated CPU/IO backends used by headless.
    nc3000mode = true;
    nc2000mode = false;
    nc1020mode = false;
    pc1000mode = false;
    cpu_version = CPU_HANDYPSP;
    cpu_loop_version = CPU_RUN3;
    io_version = IO_V2;
    // Load the saved state on startup when one exists.  save_state() writes to
    // nc2k_rom.statesPath (config.state_path); LoadNC2k() only calls
    // load_state() when this flag is set, so leaving it false made every
    // "Save" appear to do nothing after a power-cycle.
    enable_load_state = false;
    save_flash_on_exit = false;
    save_state_on_exit = false;
    fast_forward = false;
    speed_multiplier = 1.0;
    oc_factor = 1.0;
    enable_auto_time_sync = false;

    // The core derives <rom_path>.nor/.nand/.nand0/.state.  Pass a base path
    // whose .nor is our NOR dump; then override every field explicitly.
    rom_path = config.nor_path.substr(0, config.nor_path.size() - 4); // strip ".nor"
    init_parameters();
    handle_rom();

    nc2k_rom.norFlashPath = config.nor_path;
    nc2k_rom.nandFlashPath = config.nand_path;
    nc2k_rom.nand0Path = config.nand0_path;
    nc2k_rom.statesPath = config.state_path;
    if (nc2k_rom.statesPath.empty()) {
        nc2k_rom.statesPath = rom_path + ".state";
    }
    // Boxes: per-archive writable flash lives beside the resume snapshot.
    // Start a session with a clean dirty map, then LoadNC2k() layers the file
    // (if any) on top of the imported NOR/NAND dumps.
    // Empty overlay path when !autoResume so LoadNC2k() skips applying any
    // sidecar overlay on top of the freshly loaded master flash.
    LWBeginFlashSession(autoResume ? (nc2k_rom.statesPath + ".flash") : std::string());

    // Resume from the saved state if the user previously saved one.
    if (autoResume) {
        FILE* f = std::fopen(nc2k_rom.statesPath.c_str(), "rb");
        if (f) {
            std::fclose(f);
            enable_load_state = true;
        }
    }

    LoadNC2k();
    if (autoResume) AutoWakeAfterLoadIfNeeded();
}

void RunTimeSlice(size_t milliseconds, bool speed_up) {
    (void)speed_up;
    if (milliseconds == 0) return;
    ::RunTimeSlice(static_cast<uint32_t>(milliseconds));
}

void SetSpeedMultiplier(double multiplier) {
    // speed_multiplier is consumed by nc2000.cpp::RunTimeSlice on the same
    // simulation thread that calls this from the backend.
    speed_multiplier = (multiplier > 0.0) ? multiplier : 1.0;
}

void SetKeyMatrix(int row, int col, bool down) {
    SetKeyWayback(row, col, down);
}

void SetKey(uint8_t key_code, bool down) {
    int row, col;
    if (NC3000KeyCodeToMatrix(key_code, &row, &col)) {
        std::printf("[nc3000 key] code=$%02X %s -> matrix(row=%d,col=%d)\n",
                    key_code, down ? "DOWN" : "UP", row, col);
        std::fflush(stdout);
        SetKeyMatrix(row, col, down);
    } else {
        std::printf("[nc3000 key] code=$%02X unmapped (ignored)\n", key_code);
        std::fflush(stdout);
    }
}

bool CopyLcdBuffer(uint8_t* buffer) {
    return ::CopyLcdBuffer(buffer);
}

bool IsMachineSleeping() {
    return is_clk_off();
}

bool IsGreyMode() {
    return ::is_grey_mode();
}

bool LoadState(bool masterFlashAlreadyClean) {
    if (!g_config.state_path.empty()) {
        nc2k_rom.statesPath = g_config.state_path;
    }
    // Validate BOTH files before applying either: a corrupt overlay must not
    // pair a restored CPU/RAM snapshot with unrelated flash contents.
    const std::string overlayPath = nc2k_rom.statesPath + ".flash";
    if (!LWValidateFlashOverlayFile(overlayPath)) return false;
    if (!load_state()) return false;
    // Restore master flash baseline before applying this snapshot's overlay
    // so dirty pages from the pre-load session do not leak into it.
    if (!masterFlashAlreadyClean) LWReloadMasterFlashBaseline();
    LWApplyFlashOverlayFrom(overlayPath);
    // Rebuild memmap pointers from the restored IO bank registers. load_state()
    // only memcpy's nc2k_states; without super_switch() memmap keeps the pre-load
    // mapping (e.g. memmap[2] pointing at RAM instead of the snapshot's bank) and
    // the CPU immediately fetches garbage. Mirrors LoadNC2k()'s post-load step.
    super_switch();
    AutoWakeAfterLoadIfNeeded();
    return true;
}

void SaveState() {
    if (!g_config.state_path.empty()) {
        nc2k_rom.statesPath = g_config.state_path;
    }
    save_state("");
}

bool SaveStateAtomic() {
    if (!g_config.state_path.empty()) {
        nc2k_rom.statesPath = g_config.state_path;
    }
    // save_state() appends ".state" to any non-empty argument (legacy CLI
    // convention).  Pass an empty string so it uses nc2k_rom.statesPath as-is.
    bool stateOK = save_state("");
    bool flashOK = LWSaveCurrentFlashOverlay();
    return stateOK && flashOK;
}

bool SaveCurrentFlashOverlay() {
    return LWSaveCurrentFlashOverlay();
}

bool SaveFlashOverlayTo(const std::string& path) {
    return LWSaveFlashOverlayTo(path);
}

void SetStatePath(const std::string& path) {
    // The backend switches this before manual save/load so those operations
    // target the manual snapshot while auto-resume keeps using g_config's path.
    nc2k_rom.statesPath = path;
    g_config.state_path = path;
    // Keep flash side-car in sync without clearing dirty pages already marked.
    LWSetFlashOverlayPath(path + ".flash");
}

void Reset() {
    cold_reset();
}

bool LoadFirmware(const std::string& path) {
    FILE* f = std::fopen(path.c_str(), "rb");
    if (!f) return false;
    std::vector<uint8_t> bytes(64 * 1024);
    size_t n = std::fread(bytes.data(), 1, bytes.size(), f);
    std::fclose(f);
    if (n != bytes.size()) return false;
    if (!nc3_dsp_set_firmware(bytes.data(), static_cast<uint32_t>(n))) {
        return false;  // bad signature (not factory 283D)
    }
    return true;
}

void ClearFirmware() {
    nc3_dsp_clear_firmware();
}

bool HasFirmware() {
    return nc3_dsp_has_firmware() != 0;
}

size_t ReadAudio(int16_t* out, size_t frames) {
    if (!out) return 0;
    // Without a real factory 061.dat firmware the emulated 061 runs on the
    // all-zero stub image and spits out garbage samples — audible as a harsh
    // "crackle/hiss" on every key press.  Keep the audio path silent until a
    // genuine firmware is injected, then mix the real DSP/beeper samples.
    if (!nc3_dsp_has_firmware()) {
        std::memset(out, 0, frames * sizeof(int16_t));
        return frames;
    }
    // mix_audio_into() draws from the DSP/061 queues that RunTimeSlice() fills.
    // It synthesizes `frames` samples at the fixed 44100 Hz output rate.
    mix_audio_into(out, static_cast<int>(frames));
    return frames;
}

uint32_t AudioSampleRate() {
    return BEEPER_AUDIO_HZ;  // 44100 Hz, fixed output of the mixer
}

}  // namespace nc3000
}  // namespace wqx

extern "C" bool LWNC3000StateLooksValid(const char *path) {
    return state_file_looks_valid(path);
}

extern "C" bool LWNC3000FlashOverlayLooksValid(const char *path) {
    if (!path || !*path) return false;
    return LWValidateFlashOverlayHeaderSize(path);
}

extern "C" LWRuntimeProbeData LWNC3000RuntimeProbe(void) {
    LWRuntimeProbeData probe = {0};
    probe.pc = cpu ? (uint32_t)cpu->PC : 0;
    probe.ticks = (uint64_t)tick;
    probe.lcdAddr = nc2k_states.lcdbuffaddr;
    probe.lcdMask = nc2k_states.lcdbuffaddrmask;
    probe.flags = is_clk_off() ? 1u : 0u;
    return probe;
}

