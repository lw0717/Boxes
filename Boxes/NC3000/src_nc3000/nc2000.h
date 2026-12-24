#pragma once

#include "comm.h"

/*
===================
emulator api
===================
*/
//void Initialize();
//void Reset();
void SetKey(uint8_t, bool);
void RunTimeSlice(uint32_t);
bool CopyLcdBuffer(uint8_t*);
void LoadNC2k();
void SaveNC2kIfNeed();

void save_flash(string file);

bool save_state(string file_name);
void delete_state(string file_name);
// Boxes: reads and validates into a temporary buffer first; returns true and
// updates nc2k_states only when the whole payload is valid, so a failed load
// never leaves a partially overwritten live machine state.
bool load_state();
// Read-only header/length sanity check without reading the payload.
bool state_file_looks_valid(const char* path);

bool is_grey_mode();
