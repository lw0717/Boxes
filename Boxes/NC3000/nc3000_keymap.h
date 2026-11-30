#ifndef NC3000_KEYMAP_H_
#define NC3000_KEYMAP_H_

// Single source of truth for the App-keycode -> NC3000 matrix mapping.
//
// The vendored core's key_new.cpp maps SDL keys to matrix positions via
// TKeyItem, which is a different domain than the app's WQX key codes.  This
// table is the explicit bridge mapping.  Coordinates are derived from the
// core's authoritative layout (items3000_col1 override + base table) and were
// verified against the previous formula byte-for-byte.
//
// Each entry: { keycode, row (code_y), col (code_x), label }.  -1 row means
// the entry is a range start handled below.  Kept as data (not a formula) so a
// future keymap change is obvious and reviewable rather than hiding in switch
// arithmetic.

#include <stdint.h>

struct NC3000KeyMapEntry {
    uint8_t code;
    int8_t row;
    int8_t col;
    const char *label;
};

// NC3000-specific column-1 override (items3000_col1) and the 0x0F special.
// These are checked before the contiguous ranges below.
static const NC3000KeyMapEntry kNC3000KeyOverrides[] = {
    {0x18, 0, 1, "O"},        {0x19, 1, 1, "L"},
    {0x1A, 2, 1, "up"},       {0x1B, 3, 1, "down"},
    {0x1C, 4, 1, "P"},        {0x1D, 5, 1, "Enter"},
    {0x1E, 6, 1, "PgDn"},     {0x1F, 7, 1, "right"},
    {0x0F, 2, 3, "pause"},

    // NC3000-only UI codes (0x40..0x4C) for keys that share keycode 0x00 in
    // the reference core's items3000_special table.  Values mirror
    // `WQXNC3000KeyCode` in LWKeyItem.h.  Coordinates follow the documented
    // NC3000 front-panel layout (key_new.cpp) — notably ON/OFF is row 4, NOT
    // row 0; swapping them makes the firmware see ONOFF when 网络 is pressed.
    {0x40, 0, 0, "network"},      {0x41, 1, 0, "PDA"},
    {0x42, 2, 0, "calculator"},   {0x43, 3, 0, "time"},
    {0x44, 4, 0, "ON/OFF"},       {0x45, 5, 0, "EN/CN"},
    {0x46, 6, 0, "AHD"},          {0x47, 7, 0, "Cambridge"},
    {0x48, 0, 3, "record"},       {0x49, 1, 3, "repeat"},
    {0x4A, 2, 3, "pause"},        {0x4B, 3, 3, "infrared"},
    {0x4C, 4, 2, "follow-read"},
};

// Contiguous blocks: code range [first,last] maps to a fixed column, with
// row = code - first.
struct NC3000KeyRange {
    uint8_t first;
    uint8_t last;
    int8_t col;
    const char *label;
};
static const NC3000KeyRange kNC3000KeyRanges[] = {
    {0x20, 0x27, 4, "Q..I"},
    {0x28, 0x2F, 5, "A..K"},
    {0x30, 0x37, 6, "Z..PgUp"},
    {0x38, 0x3F, 7, "help..left"},
    {0x10, 0x15, 2, "F1..voice"},
    {0x08, 0x0E, 1, "function keys"},
};

// Resolve an app keycode to the NC3000 matrix coordinate.  Returns false for
// unmapped codes.  Overrides are checked first, then contiguous ranges.
static inline bool NC3000KeyCodeToMatrix(uint8_t code, int *row, int *col) {
    for (unsigned i = 0; i < sizeof(kNC3000KeyOverrides) / sizeof(kNC3000KeyOverrides[0]); ++i) {
        if (kNC3000KeyOverrides[i].code == code) {
            *row = kNC3000KeyOverrides[i].row;
            *col = kNC3000KeyOverrides[i].col;
            return true;
        }
    }
    for (unsigned i = 0; i < sizeof(kNC3000KeyRanges) / sizeof(kNC3000KeyRanges[0]); ++i) {
        const NC3000KeyRange &r = kNC3000KeyRanges[i];
        if (code >= r.first && code <= r.last) {
            *row = code - r.first;
            *col = r.col;
            return true;
        }
    }
    return false;
}

#endif /* NC3000_KEYMAP_H_ */
