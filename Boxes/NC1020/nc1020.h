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

#endif /* NC1020_H_ */
