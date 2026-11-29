#!/usr/bin/env python3
# DEPRECATED (2026-11-29): pbxproj is now generated from project.yml via
# `xcodegen generate`.  UUID anchors are stale; historical reference only. DO NOT RUN.
"""Add the vendored NC3000 GPL core sources to the Boxes Xcode target.

Classic (explicit file-ref) pbxproj: edits PBXBuildFile, PBXFileReference,
PBXGroup, PBXSourcesBuildPhase and the target Debug/Release buildSettings.

Idempotent: refuses to run twice (detects the NC3000 build-file marker).
Run from anywhere:  python3 tools/patch_pbxproj_nc3000.py
"""
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PBX = os.path.join(ROOT, "Boxes.xcodeproj", "project.pbxproj")
s = open(PBX, encoding="utf-8").read()

MARKER = "NC3000 Bridge"
if MARKER in s:
    print("pbxproj already patched; nothing to do")
    sys.exit(0)

# ---------------------------------------------------------------------------
# Deterministic UUIDs. Prefix 22 hex chars + 2 hex digits (up to 255 ids).
# ---------------------------------------------------------------------------
_counter = [0]

def new_id():
    _counter[0] += 1
    return "AA55C3%016X%02X" % (_counter[0] >> 8, _counter[0] & 0xFF)

# ---------------------------------------------------------------------------
# Source inventory: (group_path, filename, is_cpp)
# group_path is relative to Boxes/NC3000/ and maps to a PBXGroup we create.
# ---------------------------------------------------------------------------
ROOT_CPP = ["nc3000_bridge.cpp"]
ROOT_H = ["nc3000_bridge.h"]
SRC_ROOT = [
    "nc2000.cpp", "cpu_loop.cpp", "cpu_loop_new.cpp", "cpu.cpp", "comm.cpp",
    "mem.cpp", "io.cpp", "io_new.cpp", "rom.cpp", "nor.cpp", "nand.cpp",
    "ram.cpp", "sound.cpp", "cmd.cpp", "console.cpp", "NekoDriverIO.cpp",
    "key_new.cpp", "key.cpp", "settings.cpp", "spce061_bridge.cpp",
    "iv_uart.cpp",
]
SRC_MISC = ["disassembler.cpp", "disassembler_new.cpp", "bin_dec.cpp", "irda_link.cpp"]
SRC_ANSI = ["w65c02cpu.cpp", "w65c02op.cpp"]
SRC_COMPARE = ["c6502.cpp", "pc1000bus.cpp"]
SRC_DSP = ["dsp.cpp"]
SP_EMU_C = ["unsp.c", "unsp_jit_x64.c", "spce061a.c", "firmware_stub.c"]
SP_HOST_C = ["nc3000_dsp.c"]

# Build the list of (group_key, filename, is_cpp) for compiled sources.
sources = []
for f in ROOT_CPP:
    sources.append(("root", f, True))
for f in SRC_ROOT:
    sources.append(("src", f, True))
for f in SRC_MISC:
    sources.append(("misc", f, True))
for f in SRC_ANSI:
    sources.append(("ansi", f, True))
for f in SRC_COMPARE:
    sources.append(("compare", f, True))
for f in SRC_DSP:
    sources.append(("dsp", f, True))
for f in SP_EMU_C:
    sources.append(("emu", f, False))
for f in SP_HOST_C:
    sources.append(("host", f, False))

# group_key -> on-disk subpath under Boxes/NC3000/
group_path = {
    "root": "", "src": "src_nc3000", "misc": "src_nc3000/misc",
    "ansi": "src_nc3000/ansi", "compare": "src_nc3000/compare",
    "dsp": "src_nc3000/dsp", "emu": "spce061a/emu", "host": "spce061a/host",
}
for key, sub in group_path.items():
    for _, fname, _ in [x for x in sources if x[0] == key]:
        p = os.path.join(ROOT, "Boxes", "NC3000", sub, fname)
        if not os.path.exists(p):
            sys.exit("missing source: " + p)

# ---------------------------------------------------------------------------
# Allocate UUIDs
# ---------------------------------------------------------------------------
ids = {}
for key in group_path:
    ids["group_" + key] = new_id()
for i, (key, fname, is_cpp) in enumerate(sources):
    ids["ref_%d" % i] = new_id()
    ids["build_%d" % i] = new_id()
for i, fname in enumerate(ROOT_H):
    ids["href_%d" % i] = new_id()

# ---------------------------------------------------------------------------
# 1) PBXBuildFile section
# ---------------------------------------------------------------------------
build_lines = []
for i, (key, fname, is_cpp) in enumerate(sources):
    build_lines.append(
        '\t\t%s /* %s in Sources */ = {isa = PBXBuildFile; fileRef = %s /* %s */; };'
        % (ids["build_%d" % i], fname, ids["ref_%d" % i], fname))
s = s.replace("/* End PBXBuildFile section */",
              "\n".join(build_lines) + "\n/* End PBXBuildFile section */", 1)

# ---------------------------------------------------------------------------
# 2) PBXFileReference section
# ---------------------------------------------------------------------------
ref_lines = []
for i, (key, fname, is_cpp) in enumerate(sources):
    ftype = "sourcecode.cpp.cpp" if is_cpp else "sourcecode.c.c"
    ref_lines.append(
        '\t\t%s /* %s */ = {isa = PBXFileReference; lastKnownFileType = %s; path = %s; sourceTree = "<group>"; };'
        % (ids["ref_%d" % i], fname, ftype, fname))
for i, fname in enumerate(ROOT_H):
    ref_lines.append(
        '\t\t%s /* %s */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.c.h; path = %s; sourceTree = "<group>"; };'
        % (ids["href_%d" % i], fname, fname))
s = s.replace("/* End PBXFileReference section */",
              "\n".join(ref_lines) + "\n/* End PBXFileReference section */", 1)

# ---------------------------------------------------------------------------
# 3) PBXGroup section: NC3000 root + nested groups
# ---------------------------------------------------------------------------
def children_for(key):
    out = []
    for i, (k, fname, _) in enumerate(sources):
        if k == key:
            out.append('\t\t\t\t%s /* %s */,' % (ids["ref_%d" % i], fname))
    if key == "root":
        for i, fname in enumerate(ROOT_H):
            out.append('\t\t\t\t%s /* %s */,' % (ids["href_%d" % i], fname))
    return "\n".join(out)

group_blocks = []
# NC3000 root group: children = bridge files + nested groups
root_children = children_for("root")
for child_key, child_name in [
    ("src", "src_nc3000"),
    ("emu", "spce061a_emu"), ("host", "spce061a_host"),
]:
    root_children += "\n\t\t\t\t%s /* %s */," % (ids["group_" + child_key], child_name)
group_blocks.append(
    '\t\t%s /* NC3000 */ = {\n'
    '\t\t\tisa = PBXGroup;\n'
    '\t\t\tchildren = (\n%s\n\t\t\t);\n'
    '\t\t\tpath = Boxes/NC3000;\n'
    '\t\t\tsourceTree = "<group>";\n'
    '\t\t};' % (ids["group_root"], root_children))

# nested group dirs (relative to their PARENT group)
# src/emu/host are children of NC3000 root; misc/ansi/compare/dsp are
# children of src_nc3000, so their paths are relative to src_nc3000/.
nested_paths = {
    "src": "src_nc3000", "misc": "misc",
    "ansi": "ansi", "compare": "compare",
    "dsp": "dsp", "emu": "spce061a/emu", "host": "spce061a/host",
}
group_names = {
    "src": "src_nc3000", "misc": "misc", "ansi": "ansi", "compare": "compare",
    "dsp": "dsp", "emu": "emu", "host": "host",
}
# For src group, add subgroup references to its children
src_children = children_for("src")
for child_key in ["misc", "ansi", "compare", "dsp"]:
    src_children += "\n\t\t\t\t%s /* %s */," % (ids["group_" + child_key], group_names[child_key])
for key in ["src", "misc", "ansi", "compare", "dsp", "emu", "host"]:
    ch = src_children if key == "src" else children_for(key)
    group_blocks.append(
        '\t\t%s /* %s */ = {\n'
        '\t\t\tisa = PBXGroup;\n'
        '\t\t\tchildren = (\n%s\n\t\t\t);\n'
        '\t\t\tpath = %s;\n'
        '\t\t\tsourceTree = "<group>";\n'
        '\t\t};' % (ids["group_" + key], group_names[key], ch, nested_paths[key]))

s = s.replace("/* End PBXGroup section */",
              "\n".join(group_blocks) + "\n/* End PBXGroup section */", 1)

# Add NC3000 group to root children (after nc1020 group line)
root_group_line = "\t\t\t\t0751922B1B85CFBE00D38120 /* nc1020 */,\n"
if root_group_line not in s:
    sys.exit("root group child line not found")
s = s.replace(root_group_line,
              root_group_line + "\t\t\t\t%s /* NC3000 */,\n" % ids["group_root"], 1)

# ---------------------------------------------------------------------------
# 4) PBXSourcesBuildPhase: add build files
# ---------------------------------------------------------------------------
source_lines = []
for i, (key, fname, _) in enumerate(sources):
    source_lines.append('\t\t\t\t%s /* %s in Sources */,' % (ids["build_%d" % i], fname))
anchor = "\t\t\t\t26803C102BD110CD00656002 /* LWTableView.m in Sources */,\n"
if anchor not in s:
    sys.exit("sources anchor not found")
s = s.replace(anchor, anchor + "\n".join(source_lines) + "\n", 1)

# ---------------------------------------------------------------------------
# 5) Target build settings: HEADER_SEARCH_PATHS, GCC_PREPROCESSOR_DEFINITIONS
# ---------------------------------------------------------------------------
header_paths = "\n".join([
    '\t\t\t\tHEADER_SEARCH_PATHS = (',
    '\t\t\t\t\t"$(inherited)",',
    '\t\t\t\t\t"$(SRCROOT)/Boxes/NC3000",',
    '\t\t\t\t\t"$(SRCROOT)/Boxes/NC3000/src_nc3000",',
    '\t\t\t\t\t"$(SRCROOT)/Boxes/NC3000/src_nc3000/ansi",',
    '\t\t\t\t\t"$(SRCROOT)/Boxes/NC3000/src_nc3000/compare",',
    '\t\t\t\t\t"$(SRCROOT)/Boxes/NC3000/src_nc3000/misc",',
    '\t\t\t\t\t"$(SRCROOT)/Boxes/NC3000/spce061a/emu",',
    '\t\t\t\t\t"$(SRCROOT)/Boxes/NC3000/spce061a/host",',
    '\t\t\t\t\t"$(SRCROOT)/Boxes/NC3000/sdlshim",',
    '\t\t\t\t\t"$(SRCROOT)/Boxes/NC3000/sdlshim/SDL2",',
    '\t\t\t\t);',
    '\t\t\t\tGCC_PREPROCESSOR_DEFINITIONS = (',
    '\t\t\t\t\t"$(inherited)",',
    '\t\t\t\t\tHANDYPSP,',
    '\t\t\t\t);',
])
for cfg_id in ["075192531B85CFBE00D38120",  # Debug
               "075192541B85CFBE00D38120"]:  # Release
    marker = "\t\t\t\tCODE_SIGN_IDENTITY = \"Apple Development\";\n"
    # Scope replacement to the config block.
    start = s.find(cfg_id + " /* ")
    if start < 0:
        sys.exit("config not found: " + cfg_id)
    end = s.find("\t\t\tname = ", start)
    block = s[start:end]
    if marker not in block:
        sys.exit("marker not found in " + cfg_id)
    block = block.replace(marker, header_paths + "\n" + marker, 1)
    s = s[:start] + block + s[end:]

open(PBX, "w", encoding="utf-8").write(s)
print("patched pbxproj with %d compiled sources" % len(sources))
