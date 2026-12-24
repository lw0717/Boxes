#ifndef NC1020_H_
#define NC1020_H_

#include <stddef.h>
#include <stdint.h>
#include <string>
namespace wqx {
struct WqxRom {
    std::string romPath;
    std::string norFlashPath;
    std::string statesPath;
};
typedef struct WqxRom WqxRom;
extern void Initialize(WqxRom);
extern void Reset();
extern void SetKey(uint8_t, bool);
extern void RunTimeSlice(size_t, bool);
extern bool CopyLcdBuffer(uint8_t*);
/// True while the emulated machine is in firmware sleep (IO 0x05 bit 3 clear).
extern bool IsMachineSleeping();
extern void LoadNC1020();
/// Load only the writable NOR backup from nc1020_rom.norFlashPath.
extern void LoadNor();
/// Override the writable NOR path used by LoadNC1020Checked/SaveNC1020Atomic.
/// Backend points this at <state>.nor for a snapshot slot and back to the
/// session NOR path afterwards.
extern void SetNorFlashPath(const char* path);
/// Non-destructive snapshot pair load: validates the exact-size state file
/// (size + version, no trailing bytes) and, if present at norFlashPath, the
/// exact-size NOR file (no trailing bytes) BEFORE touching any live RAM,
/// CPU registers or NOR bytes.
/// When no NOR file exists at norFlashPath, current nor_buff is kept (the
/// backend points legacy state-only slots at the archive's shared NOR path
/// instead). Returns false without side effects on failure.
extern bool LoadNC1020Checked();
extern void SaveNC1020();
/// Boxes: atomic variant used by the app.  Writes NOR backup and state through
/// temporary files; returns NO if either could not be persisted.
extern bool SaveNC1020Atomic();
/// Persist only the writable NOR backup, without touching either state file.
extern bool SaveNorAtomic();
/// Override the state file path used by LoadNC1020/SaveNC1020.  The backend
/// switches this to route auto-resume and manual snapshots to separate files.
extern void SetStatesPath(const char* path);

}

/// Lightweight C-linkage UI integrity checks: exact state size + version
/// field (reads only a few bytes), and NOR backup size. A missing .nor file
/// is valid (legacy state-only save or best-effort fallback).
extern "C" bool LWNC1020StateLooksValid(const char *path);
extern "C" bool LWNC1020NorLooksValid(const char *path);

#endif /* NC1020_H_ */
