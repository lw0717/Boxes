/*
 * Stub SPCE061A firmware symbols for builds without a real 061.dat dump.
 *
 * Upstream requires a 64KB 283D firmware dump converted to firmware_061.c
 * (which its .gitignore excludes, being copyrighted Sunplus code).  Boxes does
 * not ship that firmware; the headless/iOS builds link this all-zero stub so
 * the main 6502 core and LCD/display path can run.  Audio decoding is
 * therefore inactive — only display and keys are supported in this port.
 *
 * This file is part of the GPL-3.0 vendored core (see ../../README.md).
 */
const unsigned short firmware_061[32768] = {0};
const unsigned int firmware_061_count = 32768;
const unsigned short firmware_061_nand[32768] = {0};
const unsigned int firmware_061_nand_count = 32768;
