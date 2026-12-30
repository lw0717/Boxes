// Minimal libretro host for the vendored gam4980 core. See bk4980_bridge.h.
//
// Design: the vendored core (src/libretro.c) is left byte-for-byte identical to
// upstream. We install all four libretro callback sets, then drive the core
// through its public retro_* API. Key injection reuses the keyboard callback
// the core registers with SET_KEYBOARD_CALLBACK, so sys_keydown() (static in the
// core) is reached without patching the core.

#include "bk4980_bridge.h"
#include "LWRuntimeProbe.h"

#include "src/libretro.h"

#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
#include <sys/stat.h>  // FileExists() uses stat/_stat on all platforms

#if defined(__APPLE__) || defined(__linux__)
#include <unistd.h>
#endif
#if defined(_WIN32)
#include <direct.h>
#endif

namespace wqx {
namespace bk4980 {

size_t StateSize();

// When explicit ROM paths are given we stage them into a private temp dir;
// its path is kept alive for the lifetime of the bridge instance.
std::string g_staged_system_dir;
static const char *g_system_dir = nullptr;

// Remove the previous staging dir (3 files + 2 dirs). Called when a new
// Initialize stages fresh ROMs so repeated App launches / machine resets do
// not leak a 4 MB temp dir each time.
void CleanupStagedRomFiles() {
    if (!g_staged_system_dir.empty()) {
        // Clear g_system_dir before freeing the string it may point into,
        // but only when it actually points at the staged directory (in
        // system_dir mode it may still be in use by the core).
        if (g_system_dir == g_staged_system_dir.c_str()) g_system_dir = nullptr;
        std::string romdir = g_staged_system_dir + "/gam4980";
        std::remove((romdir + "/8.BIN").c_str());
        std::remove((romdir + "/E.BIN").c_str());
        std::remove(romdir.c_str());
        std::remove(g_staged_system_dir.c_str());
        g_staged_system_dir.clear();
    }
}

namespace {

bool g_shutdown = false;
bool g_video_seen = false;
uint64_t g_frames = 0;
uint8_t g_lcd[LCD_BUFFER_SIZE];
retro_keyboard_event_t g_keyboard_cb = nullptr;
retro_frame_time_callback g_frame_time_cb = {nullptr, 0};
// Time accumulator in 1/1000-frame units (60fps -> 1000 units = 16.667ms).
uint64_t g_frame_tick_accum = 0;
// Frames executed since Initialize(), used to derive frame_time usec.
uint64_t g_rtc_frame_index = 0;
// State captured right before each key injection, so a BRK_HOOK game exit can
// be saved as the screen the user was on before pressing the exit key. Frozen
// once shutdown is detected so further keys cannot overwrite it. g_preKeyFrame
// bounds its age: only a shutdown within 600 emulated frames (10s at 1x,
// ~2.5s wall at 4x speedUp) of the key press may consume it, otherwise a
// timer/event-driven BRK would pair an old CPU state with current flash.
std::vector<uint8_t> g_preKeyState;
bool g_preKeyValid = false;
uint64_t g_preKeyFrame = 0;
bool g_exitDetected = false;

// UI integrity checks only need the exact byte length, not the payload: a
// 2 MB flash sidecar must not be fread on the main thread just to check size.
static bool FileSize(const char *path, size_t &out) {
    if (!path || !*path) return false;
    FILE *f = std::fopen(path, "rb");
    if (!f) return false;
    if (std::fseek(f, 0, SEEK_END) != 0) { std::fclose(f); return false; }
    long len = std::ftell(f);
    std::fclose(f);
    if (len < 0) return false;
    out = (size_t)len;
    return true;
}

// Both 4980 ROMs are fixed 2 MiB images. Rejecting short/oversized files before
// staging/retro_init keeps the core's init loop from running on garbage (the
// loop is bounded in the vendored core, but failing early is faster and
// avoids a blank-screen initialization).
static bool RomFileSizeOK(const char *path) {
    size_t size = 0;
    return path && *path && FileSize(path, size) && size == 0x200000;
}

// A state whose CPU sits on the 0x0260 BRK trap with RAM[0x260] == 0 will
// immediately request SHUTDOWN on the next frame. This is what a post-BRK
// snapshot looks like; reject it so loaders can fall back to a usable slot
// instead of booting into an exit loop.
static bool StateIsBrkTrap(const uint8_t *state, size_t size) {
    if (!state || size < 0x8002) return false;
    uint16_t pc = (uint16_t)(state[0x8000] | ((uint16_t)state[0x8001] << 8));
    return pc == 0x0260 && state[0x260] == 0x00;
}

static bool CopyFile(const char *src, const char *dst) {
    if (!src || !*src || !dst || !*dst) return false;
    FILE *in = std::fopen(src, "rb");
    if (!in) return false;
    FILE *out = std::fopen(dst, "wb");
    if (!out) { std::fclose(in); return false; }
    uint8_t buf[65536];
    size_t n;
    bool ok = true;
    while ((n = std::fread(buf, 1, sizeof(buf), in)) > 0) {
        if (std::fwrite(buf, 1, n, out) != n) { ok = false; break; }
    }
    if (std::ferror(in)) ok = false;
    std::fclose(in);
    std::fclose(out);
    if (!ok) std::remove(dst);
    return ok;
}

// Pick a writable root for the staging dir. On iOS devices /tmp is not writable
// from inside the app sandbox (mkdtemp returns NULL), while TMPDIR points at the
// app's own temp directory (with a trailing slash). On the Simulator/macOS both
// work; prefer TMPDIR there too so behaviour is identical on device and
// simulator. The returned path has no trailing slash.
static std::string StagingRoot() {
#if defined(__APPLE__) || defined(__linux__)
    const char *tmpdir = std::getenv("TMPDIR");
    if (tmpdir && *tmpdir) {
        std::string root(tmpdir);
        while (root.size() > 1 && root[root.size() - 1] == '/')
            root.erase(root.size() - 1);
        return root;
    }
#endif
    return "/tmp";
}

// Create a directory, treating "already exists" as success.
static bool MakeDirIfMissing(const char *path) {
#if defined(_WIN32)
    if (::_mkdir(path) == 0) return true;
#else
    if (::mkdir(path, 0700) == 0) return true;
#endif
    return errno == EEXIST;
}

// Build <tmp>/<unique>/gam4980/ containing 8.BIN + E.BIN copied from
// explicit paths. Returns the temp system dir, or nullptr on failure.
static const char *StageRomFiles(const char *font, const char *systemRom) {
    CleanupStagedRomFiles();  // drop the previous staging dir before making a new one
    if (!RomFileSizeOK(font) || !RomFileSizeOK(systemRom)) return nullptr;
    std::string tmpl = StagingRoot() + "/bbk4980_sys_XXXXXX";
#if defined(__APPLE__) || defined(__linux__)
    char *dir = mkdtemp(&tmpl[0]);
    if (!dir) return nullptr;
    g_staged_system_dir = dir;
    std::string romdir = g_staged_system_dir + "/gam4980";
    if (!MakeDirIfMissing(romdir.c_str())) {
        CleanupStagedRomFiles();
        return nullptr;
    }
#else
    // No mkdtemp on this platform: use a fixed dir and (re)create both levels.
    g_staged_system_dir = StagingRoot() + "/bbk4980_sys_stage";
    std::string romdir = g_staged_system_dir + "/gam4980";
    if (!MakeDirIfMissing(g_staged_system_dir.c_str()) ||
        !MakeDirIfMissing(romdir.c_str())) {
        CleanupStagedRomFiles();
        return nullptr;
    }
#endif
    if (!CopyFile(font, (romdir + "/8.BIN").c_str()) ||
        !CopyFile(systemRom, (romdir + "/E.BIN").c_str())) {
        CleanupStagedRomFiles();
        return nullptr;
    }
    return g_staged_system_dir.c_str();
}

// The core never calls audio_cb (source inspection, 2026-12-19): it sets
// sample_rate=44100 but has no audio output path. These stubs exist only to
// satisfy retro_set_audio_*.
void audio_sample(int16_t, int16_t) {}
size_t audio_sample_batch(const int16_t *, size_t frames) { return frames; }
void input_poll() {}
int16_t input_state(unsigned, unsigned, unsigned, unsigned) { return 0; }

bool environ_cb(unsigned cmd, void *data) {
    switch (cmd) {
    case RETRO_ENVIRONMENT_GET_SYSTEM_DIRECTORY:
        *(const char **)data = g_system_dir ? g_system_dir : "";
        return g_system_dir != nullptr;
    case RETRO_ENVIRONMENT_SET_KEYBOARD_CALLBACK: {
        retro_keyboard_callback *kb = (retro_keyboard_callback *)data;
        g_keyboard_cb = kb->callback;
        return true;
    }
    case RETRO_ENVIRONMENT_GET_VARIABLE: {
        retro_variable *v = (retro_variable *)data;
        if (!v || !v->key) return false;
        if (!std::strcmp(v->key, "gam4980_lcd_color"))
            v->value = "grey";
        else if (!std::strcmp(v->key, "gam4980_lcd_ghosting"))
            v->value = "0";  // no ghosting -> fb is exactly fg or bg
        else if (!std::strcmp(v->key, "gam4980_cpu_rate"))
            v->value = "1.00";
        else if (!std::strcmp(v->key, "gam4980_timer_rate"))
            v->value = "1.00";
        else if (!std::strcmp(v->key, "gam4980_key_pressed_input_min_interval"))
            v->value = "0";
        else
            return false;
        return true;
    }
    case RETRO_ENVIRONMENT_GET_VARIABLE_UPDATE:
        *(bool *)data = false;
        return true;
    case RETRO_ENVIRONMENT_GET_CORE_OPTIONS_VERSION:
        *(unsigned *)data = 1;
        return true;
    case RETRO_ENVIRONMENT_SET_CORE_OPTIONS:
    case RETRO_ENVIRONMENT_SET_INPUT_DESCRIPTORS:
    case RETRO_ENVIRONMENT_SET_MEMORY_MAPS:
    case RETRO_ENVIRONMENT_SET_PIXEL_FORMAT:
    case RETRO_ENVIRONMENT_SET_SUPPORT_NO_GAME:
    case RETRO_ENVIRONMENT_SET_MESSAGE_EXT:
        return true;
    case RETRO_ENVIRONMENT_SET_FRAME_TIME_CALLBACK:
        if (!data) return false;
        g_frame_time_cb = *(const retro_frame_time_callback *)data;
        return true;
    case RETRO_ENVIRONMENT_GET_LOG_INTERFACE:
        return false;  // keep the core's fallback_log
    case RETRO_ENVIRONMENT_SHUTDOWN:
        g_shutdown = true;
        g_exitDetected = true;  // freeze the pre-exit snapshot
        return true;
    default:
        return false;
    }
}

// Convert the core's RGB565 frame into 1bpp. With ghosting disabled the frame
// holds only two colors: fg=0x0000 (lit) and bg=0xd6da (unlit).
void video_cb(const void *data, unsigned width, unsigned height, size_t pitch) {
    std::memset(g_lcd, 0, sizeof(g_lcd));
    if (!data) return;
    const uint8_t *base = (const uint8_t *)data;
    if (height > (unsigned)LCD_HEIGHT) height = LCD_HEIGHT;
    if (width > (unsigned)LCD_WIDTH) width = LCD_WIDTH;
    for (unsigned y = 0; y < height; ++y) {
        const uint16_t *row = (const uint16_t *)(base + y * pitch);
        uint8_t *dst = g_lcd + y * (LCD_WIDTH / 8 + 1);
        for (unsigned x = 0; x < width; ++x) {
            // Exact match against the grey theme's lit fg (0x0000), rather
            // than a luminance threshold that silently breaks if the theme
            // option ever changes.
            if (row[x] == 0x0000)
                dst[x >> 3] |= (uint8_t)(1u << (7 - (x & 7)));
        }
    }
    g_video_seen = true;
}

// 4980 keycode -> RETROK. The core maps RETROK -> keycode internally via its
// static _kbdk[]; we invert that table here (aliases pick the first entry).
struct KeyPair { uint8_t code; unsigned retrok; };
static const KeyPair kKeyMap[] = {
    {0x00, RETROK_F1},   {0x01, RETROK_F2},   {0x02, RETROK_F3},   {0x03, RETROK_F4},
    {0x04, RETROK_F5},   {0x05, RETROK_F6},   {0x06, RETROK_F7},   {0x07, RETROK_F8},
    {0x29, RETROK_F9},   {0x2a, RETROK_F10},  {0x2b, RETROK_F11},  {0x2c, RETROK_F12},
    {0x08, RETROK_1},    {0x09, RETROK_2},    {0x0a, RETROK_3},    {0x0b, RETROK_4},
    {0x0c, RETROK_5},    {0x0d, RETROK_6},    {0x0e, RETROK_7},    {0x0f, RETROK_8},
    {0x30, RETROK_9},    {0x31, RETROK_0},
    {0x10, RETROK_q},    {0x11, RETROK_w},    {0x12, RETROK_e},    {0x13, RETROK_r},
    {0x14, RETROK_t},    {0x15, RETROK_y},    {0x16, RETROK_u},    {0x17, RETROK_i},
    {0x32, RETROK_o},    {0x33, RETROK_p},
    {0x18, RETROK_a},    {0x19, RETROK_s},    {0x1a, RETROK_d},    {0x1b, RETROK_f},
    {0x1c, RETROK_g},    {0x1d, RETROK_h},    {0x1e, RETROK_j},    {0x1f, RETROK_k},
    {0x34, RETROK_l},
    {0x20, RETROK_CAPSLOCK}, {0x21, RETROK_z}, {0x22, RETROK_x}, {0x23, RETROK_c},
    {0x24, RETROK_v},    {0x25, RETROK_b},    {0x26, RETROK_n},    {0x27, RETROK_m},
    {0x28, RETROK_LSHIFT},
    {0x2d, RETROK_BACKSPACE}, {0x2e, RETROK_ESCAPE}, {0x2f, RETROK_RETURN},
    {0x35, RETROK_UP},   {0x36, RETROK_SPACE}, {0x37, RETROK_LEFT}, {0x38, RETROK_DOWN},
    {0x39, RETROK_RIGHT}, {0x3a, RETROK_PAGEUP}, {0x3b, RETROK_PAGEDOWN},
};

// Called when Initialize fails so no bridge callback can reach an
// uninitialized core (in particular SetKey -> g_keyboard_cb -> sys.ram,
// RunTimeSlice -> g_frame_time_cb). Callers must set g_shutdown = true first.
// The core's environ_cb cannot be unregistered safely: upstream
// retro_set_environment() dereferences cb unconditionally. g_shutdown blocks
// RunTimeSlice(), so SHUTDOWN has no further effect.
static void ClearCallbacks() {
    g_keyboard_cb = nullptr;
    g_frame_time_cb = retro_frame_time_callback{nullptr, 0};
}

}  // namespace

bool Initialize(const BK4980Config &cfg) {
    // Reset bridge globals before any work that can fail, so a failed staging
    // cannot leave stale flags/frame counters from a previous initialization.
    g_shutdown = false;
    g_video_seen = false;
    g_frames = 0;
    g_system_dir = nullptr;
    g_keyboard_cb = nullptr;
    g_frame_time_cb = retro_frame_time_callback{nullptr, 0};
    g_frame_tick_accum = 0;
    g_rtc_frame_index = 0;
    g_preKeyState.clear();
    g_preKeyValid = false;
    g_preKeyFrame = 0;
    g_exitDetected = false;
    std::memset(g_lcd, 0, sizeof(g_lcd));

    if (cfg.font_rom_path && *cfg.font_rom_path &&
        cfg.system_rom_path && *cfg.system_rom_path) {
        const char *staged = StageRomFiles(cfg.font_rom_path, cfg.system_rom_path);
        if (!staged) {
            // retro_init() was never called: core mem_ir/mem_iw are NULL, so
            // RunTimeSlice() must be blocked just like on a SHUTDOWN.
            g_shutdown = true;
            ClearCallbacks();
            return false;
        }
        g_system_dir = staged;
    } else {
        CleanupStagedRomFiles();  // no staging this time; drop any previous dir
        g_system_dir = cfg.system_dir;
        std::string dir = (cfg.system_dir && *cfg.system_dir)
            ? std::string(cfg.system_dir) : std::string();
        if (dir.empty() ||
            !RomFileSizeOK((dir + "/gam4980/8.BIN").c_str()) ||
            !RomFileSizeOK((dir + "/gam4980/E.BIN").c_str())) {
            g_system_dir = nullptr;
            g_shutdown = true;
            ClearCallbacks();
            return false;
        }
    }

    retro_set_environment(environ_cb);
    retro_set_video_refresh(video_cb);
    retro_set_audio_sample(audio_sample);
    retro_set_audio_sample_batch(audio_sample_batch);
    retro_set_input_poll(input_poll);
    retro_set_input_state(input_state);
    retro_init();  // reads <system_dir>/gam4980/{8,E}.BIN, runs init loop
    if (g_shutdown) {
        ClearCallbacks();
        return false;
    }
    return true;
}

void RunTimeSlice() {
    if (g_shutdown) return;
    retro_run();
    ++g_frames;
    // The core's static frame_cb() is the only caller of sys_rtc() (RTC and
    // alarm). Feed it the simulated milliseconds of this frame (16 or 17ms
    // alternating) so 60 frames advance the core's RTC by exactly 1 second.
    if (g_frame_time_cb.callback && !g_shutdown) {
        uint64_t before = g_rtc_frame_index * 1000 / 60;
        ++g_rtc_frame_index;
        uint64_t after = g_rtc_frame_index * 1000 / 60;
        g_frame_time_cb.callback((retro_usec_t)((after - before) * 1000));
    }
}

void RunFrames(int frames) {
    for (int i = 0; i < frames; ++i) RunTimeSlice();
}

void RunTimeSliceMs(int ms) {
    if (ms <= 0) return;
    // A 60fps frame is 1000/60 ms. Accumulate in 1/1000-frame units so a
    // 20ms runner slice contributes 1 or 2 frames over time instead of always
    // truncating to 1 (which ran the core at 50/60 = 83% of real time).
    g_frame_tick_accum += static_cast<uint64_t>(ms) * 60;
    RunFrames(static_cast<int>(g_frame_tick_accum / 1000));
    g_frame_tick_accum %= 1000;
}

void SetKey(uint8_t code) {
    if (!g_keyboard_cb) return;
    for (const KeyPair &kp : kKeyMap) {
        if (kp.code == code) {
            // Remember the exact pre-key state so a BRK_HOOK exit can restore
            // the screen the user was on instead of the BRK exit trap.
            if (!g_exitDetected && !g_shutdown) {
                size_t n = StateSize();
                g_preKeyValid = false;
                if (n > 0) {
                    g_preKeyState.resize(n);
                    g_preKeyValid = retro_serialize(&g_preKeyState[0], n);
                    if (g_preKeyValid) g_preKeyFrame = g_frames;
                }
            }
            g_keyboard_cb(true, kp.retrok, 0, 0);
            return;
        }
    }
}

bool LoadGameFromData(const uint8_t *data, size_t size) {
    // sys_load() in libretro.c unconditionally reads gam[0x40..0x45] (entry
    // address and data offset) and gam[6..0x0f] (header). Reject anything
    // shorter than 0x46 bytes before it can read past the buffer.
    if (!data || size < 0x46 || size > 0x1e0000) return false;
    if (g_shutdown) return false;
    struct retro_game_info game;
    std::memset(&game, 0, sizeof(game));
    game.path = "";
    game.data = data;
    game.size = size;
    bool ok = retro_load_game(&game);
    if (ok) g_preKeyValid = false;
    return ok;
}

bool LoadGameFromFile(const char *path) {
    if (!path || !*path) return false;
    FILE *f = std::fopen(path, "rb");
    if (!f) return false;
    std::fseek(f, 0, SEEK_END);
    long len = std::ftell(f);
    std::fseek(f, 0, SEEK_SET);
    if (len <= 0 || (size_t)len > 0x1e0000) { std::fclose(f); return false; }
    std::vector<uint8_t> buf((size_t)len);
    size_t got = std::fread(&buf[0], 1, buf.size(), f);
    std::fclose(f);
    if (got != buf.size()) return false;
    return LoadGameFromData(&buf[0], buf.size());
}

bool CopyLcdBuffer(uint8_t out[LCD_BUFFER_SIZE]) {
    if (!g_video_seen) return false;
    std::memcpy(out, g_lcd, LCD_BUFFER_SIZE);
    return true;
}

// Stage a file to <path>.tmp without committing it. On success the temp path
// is returned in outTmp so the caller can commit a pair together.
static bool StageFile(const char *path, const void *data, size_t length,
                      std::string &outTmp) {
    outTmp.clear();
    if (!path || !*path || !data || length == 0) return false;
    std::string tmp = std::string(path) + ".tmp";
    FILE *f = std::fopen(tmp.c_str(), "wb");
    if (!f) return false;
    bool ok = std::fwrite(data, 1, length, f) == length;
    if (ok) ok = std::fflush(f) == 0;
    if (std::fclose(f) != 0) ok = false;
    if (!ok) { std::remove(tmp.c_str()); return false; }
    outTmp = tmp;
    return true;
}

static bool CommitStagedFile(const std::string &tmp, const char *path) {
    if (tmp.empty() || !path || !*path) return false;
    if (std::rename(tmp.c_str(), path) != 0) {
        std::remove(tmp.c_str());
        return false;
    }
    return true;
}

static bool ReadFileBytes(const char *path, std::vector<uint8_t> &out) {
    out.clear();
    if (!path || !*path) return false;
    FILE *f = std::fopen(path, "rb");
    if (!f) return false;
    std::fseek(f, 0, SEEK_END);
    long len = std::ftell(f);
    std::fseek(f, 0, SEEK_SET);
    if (len < 0 || len > 64 * 1024 * 1024) { std::fclose(f); return false; }
    out.resize((size_t)len);
    bool ok = out.empty() || std::fread(&out[0], 1, out.size(), f) == out.size();
    std::fclose(f);
    if (!ok) out.clear();
    return ok;
}

static bool FileExists(const char *path) {
    if (!path || !*path) return false;
#if defined(_WIN32)
    struct _stat st;
    return ::_stat(path, &st) == 0;
#else
    struct stat st;
    return ::stat(path, &st) == 0;
#endif
}

size_t StateSize() { return retro_serialize_size(); }

static uint8_t *FlashBase();

// retro_unserialize() restores RAM/CPU/bank pointers but does not redraw, so
// g_lcd would still show the pre-load frame until the next retro_run(). Run a
// single frame to render the restored display RAM, then put the exact saved
// state back so CPU/RAM/timers are unchanged. g_frames and frame_time are
// intentionally not advanced: this is a redraw, not emulated time. The flash
// image is also restored because retro_unserialize() does not cover its
// contents and the redraw frame could commit a pending flash write.
static void RefreshLcdAfterStateLoad() {
    if (!g_video_seen || g_shutdown) return;
    size_t n = StateSize();
    if (n == 0) return;
    std::vector<uint8_t> saved(n);
    if (!retro_serialize(&saved[0], n)) return;
    uint8_t *flash = FlashBase();
    std::vector<uint8_t> savedFlash;
    if (flash) savedFlash.assign(flash, flash + FLASH_SIZE);
    bool wasShutdown = g_shutdown;
    bool wasExitDetected = g_exitDetected;
    retro_run();
    // A BRK during redraw triggers environ_cb(RETRO_ENVIRONMENT_SHUTDOWN),
    // which sets BOTH flags; restoring only g_shutdown would leave the pre-key
    // snapshot permanently frozen and break future auto-saves.
    g_shutdown = wasShutdown;
    g_exitDetected = wasExitDetected;
    retro_unserialize(&saved[0], n);
    if (flash && !savedFlash.empty())
        std::memcpy(flash, &savedFlash[0], FLASH_SIZE);
}

bool SaveState(void *dst, size_t size) {
    if (!dst || size != StateSize()) return false;
    return retro_serialize(dst, size);
}

bool LoadState(const void *src, size_t size) {
    if (!src || size != StateSize()) return false;
    if (StateIsBrkTrap((const uint8_t *)src, size)) return false;
    if (!retro_unserialize(src, size)) return false;
    g_preKeyValid = false;  // a pre-key snapshot from before the load is stale
    RefreshLcdAfterStateLoad();
    return true;
}

bool SaveStateToFile(const char *path) {
    size_t n = StateSize();
    if (n == 0) return false;
    std::vector<uint8_t> buf(n);
    if (!retro_serialize(&buf[0], n)) return false;
    std::string tmp;
    if (!StageFile(path, &buf[0], n, tmp)) return false;
    return CommitStagedFile(tmp, path);
}

bool LoadStateFromFile(const char *path) {
    size_t n = StateSize();
    if (n == 0) return false;
    std::vector<uint8_t> buf;
    if (!ReadFileBytes(path, buf) || buf.size() != n) return false;
    if (StateIsBrkTrap(&buf[0], n)) return false;
    if (!retro_unserialize(&buf[0], n)) return false;
    g_preKeyValid = false;
    RefreshLcdAfterStateLoad();
    return true;
}

// The state snapshot (sys_state) holds RAM/CPU/bank registers but not the
// flash contents. In-game progress (e.g. 伏魔记 saves) is written into
// sys.flash, which the core exposes at RETRO_MEMORY_SAVE_RAM. Persist that
// whole image as a sidecar so save/load truly round-trips machine progress.
// Always load the state first (retro_unserialize rebuilds bank pointers via
// mem_bs), then the flash sidecar.
static uint8_t *FlashBase() {
    // gam4980 declares RETRO_MEMORY_SAVE_RAM as 0x14000 yet returns the full
    // 2MB sys.flash from retro_get_memory_data(). Pin both declared sizes so
    // an upstream change fails cleanly instead of reading/writing past the
    // exposed buffer; re-check this when upgrading the vendored core.
    if (retro_get_memory_size(RETRO_MEMORY_SAVE_RAM) != 0x14000 ||
        retro_get_memory_size(RETRO_MEMORY_SYSTEM_RAM) != 0x8000) return nullptr;
    return static_cast<uint8_t *>(retro_get_memory_data(RETRO_MEMORY_SAVE_RAM));
}

bool SaveFlashToFile(const char *path) {
    uint8_t *flash = FlashBase();
    if (!flash) return false;
    std::string tmp;
    if (!StageFile(path, flash, FLASH_SIZE, tmp)) return false;
    return CommitStagedFile(tmp, path);
}

bool LoadFlashFromFile(const char *path) {
    uint8_t *flash = FlashBase();
    if (!flash) return false;
    // Read into a staging buffer first: a short read must not leave the live
    // flash half-overwritten (callers treat a false return as "skip restore",
    // which would then run on a corrupted image). Only commit on a full read.
    std::vector<uint8_t> buf;
    if (!ReadFileBytes(path, buf) || buf.size() != FLASH_SIZE) return false;
    std::memcpy(flash, &buf[0], FLASH_SIZE);
    return true;
}

bool LoadSnapshotPairFromFile(const char *statePath, const char *flashPath) {
    size_t n = StateSize();
    if (n == 0 || !statePath || !*statePath || !flashPath || !*flashPath) return false;
    uint8_t *flash = FlashBase();
    if (!flash) return false;
    // Validate BOTH files before touching the core: loading the state first
    // and discovering a corrupt sidecar afterwards would leave CPU/RAM from
    // this pair paired with the previous flash image.
    std::vector<uint8_t> stateBuf, flashBuf;
    if (!ReadFileBytes(statePath, stateBuf) || stateBuf.size() != n) return false;
    if (!ReadFileBytes(flashPath, flashBuf) || flashBuf.size() != FLASH_SIZE) return false;
    if (StateIsBrkTrap(&stateBuf[0], n)) return false;
    if (!retro_unserialize(&stateBuf[0], n)) return false;
    g_preKeyValid = false;
    // Apply the snapshot flash before the redraw frame: RefreshLcdAfterStateLoad
    // preserves whatever flash is live across retro_run(), so swapping it first
    // makes the redraw use the same (state, flash) pair as the snapshot.
    std::memcpy(flash, &flashBuf[0], FLASH_SIZE);
    RefreshLcdAfterStateLoad();
    return true;
}

// See bk4980_bridge.h: stage both files, then commit both. The state and flash
// are captured under the caller's core lock with no slice in between, so the
// pair is a consistent point-in-time snapshot. Two renames are not a cross-file
// transaction, so if the flash commit fails after the state commit, roll back
// the state to its previous bytes (or remove it) to avoid a mismatched pair.
static bool SaveSnapshotPair(const std::vector<uint8_t> &state,
                             const char *statePath, const char *flashPath) {
    if (!statePath || !*statePath || !flashPath || !*flashPath) return false;
    uint8_t *flash = FlashBase();
    if (!flash) return false;

    size_t n = StateSize();
    if (n == 0 || state.size() != n) return false;

    std::string stateTmp, flashTmp;
    bool stagedState = StageFile(statePath, &state[0], n, stateTmp);
    bool stagedFlash = StageFile(flashPath, flash, FLASH_SIZE, flashTmp);
    if (!stagedState || !stagedFlash) {
        if (!stateTmp.empty()) std::remove(stateTmp.c_str());
        if (!flashTmp.empty()) std::remove(flashTmp.c_str());
        return false;
    }

    // Only a complete, readable old state is a rollback baseline. A corrupt
    // or truncated old state must not block saving: replacing it with a fresh
    // consistent pair is how the user repairs a damaged slot. If the flash
    // commit fails afterwards, remove the newly committed state instead of
    // trying to restore a broken baseline.
    std::vector<uint8_t> oldState;
    bool hadOldState = ReadFileBytes(statePath, oldState) && oldState.size() == n;
    if (!hadOldState) oldState.clear();

    bool stateOK = CommitStagedFile(stateTmp, statePath);
    if (!stateOK) {
        std::remove(flashTmp.c_str());
        return false;
    }
    if (!CommitStagedFile(flashTmp, flashPath)) {
        if (hadOldState) {
            std::string rollbackTmp;
            if (!StageFile(statePath, &oldState[0], oldState.size(), rollbackTmp) ||
                !CommitStagedFile(rollbackTmp, statePath)) {
                std::remove(statePath);  // no state beats a mismatched pair
            }
        } else {
            std::remove(statePath);
        }
        return false;
    }
    return true;
}

bool SaveSnapshotAtomic(const char *statePath, const char *flashPath) {
    size_t n = StateSize();
    if (n == 0) return false;
    std::vector<uint8_t> state(n);
    if (!retro_serialize(&state[0], n)) return false;
    if (StateIsBrkTrap(&state[0], n)) return false;
    return SaveSnapshotPair(state, statePath, flashPath);
}

bool SavePreKeySnapshotAtomic(const char *statePath, const char *flashPath) {
    if (!g_preKeyValid || g_preKeyState.empty() ||
        g_preKeyState.size() != StateSize()) return false;
    if (StateIsBrkTrap(&g_preKeyState[0], g_preKeyState.size())) return false;
    // Only consume a snapshot captured within 600 emulated frames of the exit
    // key (10s at 1x, ~2.5s wall at 4x speedUp); a BRK reaching SHUTDOWN much
    // later must not resurrect an old CPU state, while a slow exit animation
    // must not lose the AUTO snapshot.
    if (g_frames - g_preKeyFrame > 600) return false;
    return SaveSnapshotPair(g_preKeyState, statePath, flashPath);
}

size_t ReadAudio(int16_t *, size_t) { return 0; }

bool HasAudio() { return false; }

bool ShutdownRequested() { return g_shutdown; }

uint64_t FrameCount() { return g_frames; }

extern "C" bool LWBK4980StateLooksValid(const char *path) {
    if (!path || !*path) return false;
    size_t n = StateSize();
    if (n == 0) return FileExists(path);  // core not initialized yet; size unknown
    size_t got = 0;
    if (!FileSize(path, got) || got != n) return false;
    // Reject a state sitting on the 0x0260 BRK trap (same check as the
    // loaders) without reading the whole 32 KiB payload on the main thread.
    if (n < 0x8002) return true;
    FILE *f = std::fopen(path, "rb");
    if (!f) return false;
    uint8_t ram260 = 0, pcLo = 0, pcHi = 0;
    bool ok = std::fseek(f, 0x260, SEEK_SET) == 0 &&
              std::fread(&ram260, 1, 1, f) == 1 &&
              std::fseek(f, 0x8000, SEEK_SET) == 0 &&
              std::fread(&pcLo, 1, 1, f) == 1 &&
              std::fread(&pcHi, 1, 1, f) == 1;
    std::fclose(f);
    if (!ok) return false;
    uint16_t pc = (uint16_t)(pcLo | ((uint16_t)pcHi << 8));
    return !(pc == 0x0260 && ram260 == 0x00);
}

extern "C" bool LWBK4980FlashLooksValid(const char *path) {
    if (!path || !*path || !FileExists(path)) return true;  // legacy state-only save
    size_t got = 0;
    return FileSize(path, got) && got == FLASH_SIZE;
}

}  // namespace bk4980
}  // namespace wqx

extern "C" LWRuntimeProbeData LWBK4980RuntimeProbe(void) {
    LWRuntimeProbeData probe = {0};
    probe.ticks = wqx::bk4980::g_frames;
    probe.flags = wqx::bk4980::g_shutdown ? 2u : 0u;
    size_t n = retro_serialize_size();
    if (n >= 0x8002) {
        std::vector<uint8_t> state(n);
        if (retro_serialize(state.data(), n)) {
            probe.pc = (uint32_t)(state[0x8000] | ((uint32_t)state[0x8001] << 8));
        }
    }
    return probe;
}
