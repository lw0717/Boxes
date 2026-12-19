// Minimal libretro host for the vendored gam4980 core. See bk4980_bridge.h.
//
// Design: the vendored core (src/libretro.c) is left byte-for-byte identical to
// upstream. We install all four libretro callback sets, then drive the core
// through its public retro_* API. Key injection reuses the keyboard callback
// the core registers with SET_KEYBOARD_CALLBACK, so sys_keydown() (static in the
// core) is reached without patching the core.

#include "bk4980_bridge.h"

#include "src/libretro.h"

#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#if defined(__APPLE__) || defined(__linux__)
#include <unistd.h>
#include <sys/stat.h>
#endif
#if defined(_WIN32)
#include <direct.h>
#endif

namespace wqx {
namespace bk4980 {

// When explicit ROM paths are given we stage them into a private temp dir;
// its path is kept alive for the lifetime of the bridge instance.
std::string g_staged_system_dir;

// Remove the previous staging dir (3 files + 2 dirs). Called when a new
// Initialize stages fresh ROMs so repeated App launches / machine resets do
// not leak a 4 MB temp dir each time.
void CleanupStagedRomFiles() {
    if (g_staged_system_dir.empty()) return;
    std::string romdir = g_staged_system_dir + "/gam4980";
    std::remove((romdir + "/8.BIN").c_str());
    std::remove((romdir + "/E.BIN").c_str());
    std::remove(romdir.c_str());
    std::remove(g_staged_system_dir.c_str());
    g_staged_system_dir.clear();
}

namespace {

const char *g_system_dir = nullptr;
bool g_shutdown = false;
bool g_video_seen = false;
uint64_t g_frames = 0;
uint8_t g_lcd[LCD_BUFFER_SIZE];
retro_keyboard_event_t g_keyboard_cb = nullptr;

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
    std::string tmpl = StagingRoot() + "/bbk4980_sys_XXXXXX";
#if defined(__APPLE__) || defined(__linux__)
    char *dir = mkdtemp(&tmpl[0]);
    if (!dir) return nullptr;
    g_staged_system_dir = dir;
    std::string romdir = g_staged_system_dir + "/gam4980";
    if (!MakeDirIfMissing(romdir.c_str())) return nullptr;
#else
    // No mkdtemp on this platform: use a fixed dir and (re)create both levels.
    g_staged_system_dir = StagingRoot() + "/bbk4980_sys_stage";
    std::string romdir = g_staged_system_dir + "/gam4980";
    if (!MakeDirIfMissing(g_staged_system_dir.c_str()) ||
        !MakeDirIfMissing(romdir.c_str()))
        return nullptr;
#endif
    if (!CopyFile(font, (romdir + "/8.BIN").c_str()) ||
        !CopyFile(systemRom, (romdir + "/E.BIN").c_str()))
        return nullptr;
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
    case RETRO_ENVIRONMENT_SET_FRAME_TIME_CALLBACK:
    case RETRO_ENVIRONMENT_SET_MESSAGE_EXT:
        return true;
    case RETRO_ENVIRONMENT_GET_LOG_INTERFACE:
        return false;  // keep the core's fallback_log
    case RETRO_ENVIRONMENT_SHUTDOWN:
        g_shutdown = true;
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
            uint16_t p = row[x];
            unsigned r = (p >> 11) & 0x1f, g = (p >> 6) & 0x1f, b = p & 0x1f;
            if (r + g + b < 50)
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

}  // namespace

bool Initialize(const BK4980Config &cfg) {
    if (cfg.font_rom_path && *cfg.font_rom_path &&
        cfg.system_rom_path && *cfg.system_rom_path) {
        const char *staged = StageRomFiles(cfg.font_rom_path, cfg.system_rom_path);
        if (!staged) return false;
        g_system_dir = staged;
    } else {
        CleanupStagedRomFiles();  // no staging this time; drop any previous dir
        g_system_dir = cfg.system_dir;
    }
    g_shutdown = false;
    g_video_seen = false;
    g_frames = 0;
    g_keyboard_cb = nullptr;
    std::memset(g_lcd, 0, sizeof(g_lcd));

    retro_set_environment(environ_cb);
    retro_set_video_refresh(video_cb);
    retro_set_audio_sample(audio_sample);
    retro_set_audio_sample_batch(audio_sample_batch);
    retro_set_input_poll(input_poll);
    retro_set_input_state(input_state);
    retro_init();  // reads <system_dir>/gam4980/{8,E}.BIN, runs init loop
    return !g_shutdown;
}

void RunTimeSlice() {
    retro_run();
    ++g_frames;
}

void RunFrames(int frames) {
    for (int i = 0; i < frames; ++i) RunTimeSlice();
}

void RunTimeSliceMs(int ms) {
    RunFrames((ms * 60 + 500) / 1000);
}

void SetKey(uint8_t code) {
    if (!g_keyboard_cb) return;
    for (const KeyPair &kp : kKeyMap) {
        if (kp.code == code) {
            g_keyboard_cb(true, kp.retrok, 0, 0);
            return;
        }
    }
}

bool LoadGameFromData(const uint8_t *data, size_t size) {
    if (!data || size == 0 || size > 0x1e0000) return false;
    if (g_shutdown) return false;
    struct retro_game_info game;
    std::memset(&game, 0, sizeof(game));
    game.path = "";
    game.data = data;
    game.size = size;
    return retro_load_game(&game);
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

size_t StateSize() { return retro_serialize_size(); }

bool SaveState(void *dst, size_t size) { return retro_serialize(dst, size); }

bool LoadState(const void *src, size_t size) { return retro_unserialize(src, size); }

bool SaveStateToFile(const char *path) {
    if (!path || !*path) return false;
    size_t n = StateSize();
    std::vector<uint8_t> buf(n);
    if (!retro_serialize(&buf[0], n)) return false;
    std::string tmp = std::string(path) + ".tmp";
    FILE *f = std::fopen(tmp.c_str(), "wb");
    if (!f) return false;
    size_t wrote = std::fwrite(&buf[0], 1, n, f);
    std::fclose(f);
    if (wrote != n) { std::remove(tmp.c_str()); return false; }
    if (std::rename(tmp.c_str(), path) != 0) {
        std::remove(tmp.c_str());
        return false;
    }
    return true;
}

bool LoadStateFromFile(const char *path) {
    if (!path || !*path) return false;
    FILE *f = std::fopen(path, "rb");
    if (!f) return false;
    std::fseek(f, 0, SEEK_END);
    long len = std::ftell(f);
    std::fseek(f, 0, SEEK_SET);
    size_t n = StateSize();
    if (len < 0 || (size_t)len != n) { std::fclose(f); return false; }
    std::vector<uint8_t> buf(n);
    size_t got = std::fread(&buf[0], 1, n, f);
    std::fclose(f);
    if (got != n) return false;
    return retro_unserialize(&buf[0], n);
}

// The state snapshot (sys_state) holds RAM/CPU/bank registers but not the
// flash contents. In-game progress (e.g. 伏魔记 saves) is written into
// sys.flash, which the core exposes at RETRO_MEMORY_SAVE_RAM. Persist that
// whole image as a sidecar so save/load truly round-trips machine progress.
// Always load the state first (retro_unserialize rebuilds bank pointers via
// mem_bs), then the flash sidecar.
static uint8_t *FlashBase() {
    return static_cast<uint8_t *>(retro_get_memory_data(RETRO_MEMORY_SAVE_RAM));
}

bool SaveFlashToFile(const char *path) {
    if (!path || !*path) return false;
    uint8_t *flash = FlashBase();
    if (!flash) return false;
    std::string tmp = std::string(path) + ".tmp";
    FILE *f = std::fopen(tmp.c_str(), "wb");
    if (!f) return false;
    size_t wrote = std::fwrite(flash, 1, FLASH_SIZE, f);
    std::fclose(f);
    if (wrote != FLASH_SIZE) { std::remove(tmp.c_str()); return false; }
    if (std::rename(tmp.c_str(), path) != 0) {
        std::remove(tmp.c_str());
        return false;
    }
    return true;
}

bool LoadFlashFromFile(const char *path) {
    if (!path || !*path) return false;
    uint8_t *flash = FlashBase();
    if (!flash) return false;
    FILE *f = std::fopen(path, "rb");
    if (!f) return false;
    std::fseek(f, 0, SEEK_END);
    long len = std::ftell(f);
    std::fseek(f, 0, SEEK_SET);
    if (len < 0 || (size_t)len != FLASH_SIZE) { std::fclose(f); return false; }
    // Read into a staging buffer first: a short read must not leave the live
    // flash half-overwritten (callers treat a false return as "skip restore",
    // which would then run on a corrupted image). Only commit on a full read.
    std::vector<uint8_t> buf(FLASH_SIZE);
    size_t got = std::fread(&buf[0], 1, FLASH_SIZE, f);
    std::fclose(f);
    if (got != FLASH_SIZE) return false;
    std::memcpy(flash, &buf[0], FLASH_SIZE);
    return true;
}

// Stage a file to <path>.tmp without committing it. On success the temp path
// is returned in outTmp so the caller can commit a whole pair together.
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

// See bk4980_bridge.h: stage both files, then commit both. The state and flash
// are captured under the caller's core lock with no slice in between, so the
// pair is a consistent point-in-time snapshot.
bool SaveSnapshotAtomic(const char *statePath, const char *flashPath) {
    if (!statePath || !*statePath || !flashPath || !*flashPath) return false;
    uint8_t *flash = FlashBase();
    if (!flash) return false;

    size_t n = StateSize();
    std::vector<uint8_t> state(n);
    if (!retro_serialize(&state[0], n)) return false;

    std::string stateTmp, flashTmp;
    bool stagedState = StageFile(statePath, &state[0], n, stateTmp);
    bool stagedFlash = StageFile(flashPath, flash, FLASH_SIZE, flashTmp);
    if (!stagedState || !stagedFlash) {
        if (!stateTmp.empty()) std::remove(stateTmp.c_str());
        if (!flashTmp.empty()) std::remove(flashTmp.c_str());
        return false;
    }
    bool stateOK = CommitStagedFile(stateTmp, statePath);
    bool flashOK = CommitStagedFile(flashTmp, flashPath);
    return stateOK && flashOK;
}

size_t ReadAudio(int16_t *, size_t) { return 0; }

bool HasAudio() { return false; }

bool ShutdownRequested() { return g_shutdown; }

uint64_t FrameCount() { return g_frames; }

}  // namespace bk4980
}  // namespace wqx
