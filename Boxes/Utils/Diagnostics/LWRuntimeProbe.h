//
//  LWRuntimeProbe.h
//  Boxes
//
//  Read-only runtime state snapshot shared by the three emulator bridges.
//  Called only while the backend holds its core lock; never mutates core state.
//  Detailed diagnostics mode samples this every ~200ms.
//

#ifndef LWRUNTIME_PROBE_H
#define LWRUNTIME_PROBE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    uint32_t pc;       // CPU program counter (0 when unavailable)
    uint64_t ticks;    // core ticks / executed frames (0 when unavailable)
    uint32_t lcdAddr;  // LCD buffer address (0 when unavailable)
    uint32_t lcdMask;  // LCD address mask (0 when unavailable)
    uint32_t flags;    // bit0 = sleeping, bit1 = shutdownRequested
} LWRuntimeProbeData;

LWRuntimeProbeData LWNC1020RuntimeProbe(void);
LWRuntimeProbeData LWNC3000RuntimeProbe(void);
LWRuntimeProbeData LWBK4980RuntimeProbe(void);

#ifdef __cplusplus
}
#endif

#endif /* LWRUNTIME_PROBE_H */
