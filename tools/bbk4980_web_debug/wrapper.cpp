#include "bk4980_bridge.h"
#include <cstdint>
#include <cstring>
static char g_romdir[1024];
extern "C" {
int bbk_init(const char *romdir, const char *gamepath) {
    std::strncpy(g_romdir, romdir ? romdir : "", sizeof(g_romdir)-1);
    wqx::bk4980::BK4980Config cfg;
    cfg.system_dir = romdir;
    if (!wqx::bk4980::Initialize(cfg)) return 0;
    if (gamepath && *gamepath) return wqx::bk4980::LoadGameFromFile(gamepath) ? 1 : -1;
    return 1;
}
void bbk_step(int frames) { wqx::bk4980::RunFrames(frames); }
void bbk_key(uint8_t code) { wqx::bk4980::SetKey(code); }
void bbk_lcd(uint8_t *out) { wqx::bk4980::CopyLcdBuffer(out); }
int bbk_save(const char *statePath, const char *flashPath) {
    return wqx::bk4980::SaveSnapshotAtomic(statePath, flashPath) ? 1 : 0;
}
int bbk_load(const char *statePath, const char *flashPath) {
    return wqx::bk4980::LoadStateFromFile(statePath) &&
           wqx::bk4980::LoadFlashFromFile(flashPath) ? 1 : 0;
}
unsigned long long bbk_frames(void) { return wqx::bk4980::FrameCount(); }
int bbk_shutdown(void) { return wqx::bk4980::ShutdownRequested() ? 1 : 0; }
int bbk_recover(void) {
    wqx::bk4980::BK4980Config cfg;
    cfg.system_dir = g_romdir;
    return wqx::bk4980::Initialize(cfg) ? 1 : 0;
}
}
