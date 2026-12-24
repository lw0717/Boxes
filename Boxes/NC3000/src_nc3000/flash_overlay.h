#pragma once

// Boxes-specific addition to the vendored NC3000 core.
//
// The stock core writes flash modifications straight back into the user's
// NOR/NAND dumps (save_flash()).  That is not acceptable for Boxes: the dumps
// are immutable imports shared through the ROM pool.  Instead we track which
// NOR banks / NAND pages / info-block bytes the emulated firmware changed and
// persist only those pages into a small per-archive overlay file.  On the next
// start the overlay is layered on top of the pristine dumps.

#include <stddef.h>
#include <string>

// Install the overlay path for a fresh emulator session and forget all dirty
// marks.  Call BEFORE LoadNC2k() so LoadFlashOverlay() starts from a clean map.
void LWBeginFlashSession(const std::string& path);
// Change the path without touching the dirty map (used when the backend
// switches between manual/auto snapshot paths).
void LWSetFlashOverlayPath(const std::string& path);

// Apply the overlay registered by LWBeginFlashSession() after the master
// dumps have been loaded.  Pages present in the overlay stay marked dirty so
// they are written back by later saves.
void LWApplyFlashOverlay();
// Apply an arbitrary overlay file (used when loading a manual snapshot).
void LWApplyFlashOverlayFrom(const std::string& path);
// Pure read-only check of an overlay file's header, entry lengths and page
// indices. A missing file is valid (no differences from master dumps).
bool LWValidateFlashOverlayFile(const std::string& path);
// Lightweight O(1) variant for UI slot badges on the main thread: checks only
// the 25-byte header (magic/version/page-count bounds) and exact file length,
// never reading entry payloads or touching shared dirty-tracking vectors.
// A missing file is valid. Duplicate page indices are only checked by the
// full LWValidateFlashOverlayFile() above.
bool LWValidateFlashOverlayHeaderSize(const std::string& path);
// Reload pristine master NOR/NAND/info-block into RAM (same sequence as
// LoadNC2k) and clear dirty tracking. Must precede applying a target
// snapshot's overlay so pages modified in the previous session cannot leak.
void LWReloadMasterFlashBaseline();

// Write the current dirty pages to `path` (or the registered path) atomically.
bool LWSaveFlashOverlayTo(const std::string& path);
bool LWSaveCurrentFlashOverlay();

// Writable base pointers used by the overlay and by tests.
uint8_t* LWNorWritableBase();

// Dirty marking.  Called from the core's flash write/erase paths.
void LWMarkNorDirty(uint8_t* ptr, size_t length);
void LWMarkInfoBlockDirty(size_t offset, size_t length);
void LWMarkNandDirty(size_t byteOffset, size_t length);
