#!/usr/bin/env python3
# DEPRECATED (2026-11-29): pbxproj is now generated from project.yml via
# `xcodegen generate`.  This script's UUID anchors are stale and it is no
# longer runnable; kept only for historical reference.  DO NOT RUN.
"""One-shot, idempotent integration of all NC3000 pieces into Boxes.xcodeproj.

From a clean `master` project.pbxproj this applies, in order:
  1. NC3000 GPL core sources + header search paths   (formerly patch_pbxproj_nc3000.py)
  2. LWAudioOutput + AVFoundation.framework          (formerly patch_pbxproj_audio.py)
  3. LWWQXMachineBackend facade                     (formerly patch_pbxproj_backend.py)

Each step is idempotent: already-applied steps are skipped.  The three legacy
scripts are kept for reference but this is the single supported entry point.

Usage:  python3 tools/patch_pbxproj.py [path/to/project.pbxproj]
        (default: <repo>/Boxes.xcodeproj/project.pbxproj)

Afterwards `plutil -lint` is suggested to validate the result.
"""
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PBX = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "Boxes.xcodeproj", "project.pbxproj")
THIRDPARTY = os.path.join(ROOT, "Boxes", "NC3000")

with open(PBX, encoding="utf-8") as f:
    s = f.read()

# Deterministic UUID allocator (same scheme as the original scripts).
_counter = [0]
def new_id():
    _counter[0] += 1
    return "AA55C3%016X%02X" % (_counter[0] >> 8, _counter[0] & 0xFF)

def replace_once(old, new, what):
    global s
    if old not in s:
        sys.exit("patch anchor not found (%s)" % what)
    s = s.replace(old, new, 1)

def insert_before(section_end, block, what):
    replace_once(section_end, block + section_end, what)

# ===========================================================================
# Step 1 — NC3000 GPL core
# ===========================================================================
ROOT_CPP = ["nc3000_bridge.cpp"]
ROOT_H = ["nc3000_bridge.h"]
SRC_ROOT = [
    "nc2000.cpp", "cpu_loop.cpp", "cpu_loop_new.cpp", "cpu.cpp", "comm.cpp",
    "mem.cpp", "io.cpp", "io_new.cpp", "rom.cpp", "nor.cpp", "nand.cpp",
    "ram.cpp", "sound.cpp", "cmd.cpp", "console.cpp", "NekoDriverIO.cpp",
    "key_new.cpp", "key.cpp", "settings.cpp", "spce061_bridge.cpp", "iv_uart.cpp",
]
SRC_MISC = ["disassembler.cpp", "disassembler_new.cpp", "bin_dec.cpp", "irda_link.cpp"]
SRC_ANSI = ["w65c02cpu.cpp", "w65c02op.cpp"]
SRC_COMPARE = ["c6502.cpp", "pc1000bus.cpp"]
SRC_DSP = ["dsp.cpp"]
SP_EMU_C = ["unsp.c", "unsp_jit_x64.c", "spce061a.c", "firmware_stub.c"]
SP_HOST_C = ["nc3000_dsp.c"]

sources = []
for f in ROOT_CPP: sources.append(("root", f, True))
for f in SRC_ROOT: sources.append(("src", f, True))
for f in SRC_MISC: sources.append(("misc", f, True))
for f in SRC_ANSI: sources.append(("ansi", f, True))
for f in SRC_COMPARE: sources.append(("compare", f, True))
for f in SRC_DSP: sources.append(("dsp", f, True))
for f in SP_EMU_C: sources.append(("emu", f, False))
for f in SP_HOST_C: sources.append(("host", f, False))

group_path = {
    "root": "", "src": "src_nc3000", "misc": "src_nc3000/misc",
    "ansi": "src_nc3000/ansi", "compare": "src_nc3000/compare",
    "dsp": "src_nc3000/dsp", "emu": "spce061a/emu", "host": "spce061a/host",
}

if "AA55C3" not in s:  # step-1 UUID prefix; absent in a clean master pbxproj
    for key, sub in group_path.items():
        for _, fname, _ in [x for x in sources if x[0] == key]:
            p = os.path.join(THIRDPARTY, sub, fname)
            if not os.path.exists(p):
                sys.exit("missing source: " + p)

    ids = {}
    for key in group_path: ids["group_" + key] = new_id()
    for i, _ in enumerate(sources):
        ids["ref_%d" % i] = new_id()
        ids["build_%d" % i] = new_id()
    for i, _ in enumerate(ROOT_H): ids["href_%d" % i] = new_id()

    # 1) PBXBuildFile
    build_lines = [
        '\t\t%s /* %s in Sources */ = {isa = PBXBuildFile; fileRef = %s /* %s */; };'
        % (ids["build_%d" % i], fname, ids["ref_%d" % i], fname)
        for i, (_, fname, _) in enumerate(sources)
    ]
    insert_before("/* End PBXBuildFile section */", "\n".join(build_lines) + "\n", "build files")

    # 2) PBXFileReference
    ref_lines = []
    for i, (_, fname, is_cpp) in enumerate(sources):
        ftype = "sourcecode.cpp.cpp" if is_cpp else "sourcecode.c.c"
        ref_lines.append('\t\t%s /* %s */ = {isa = PBXFileReference; lastKnownFileType = %s; path = %s; sourceTree = "<group>"; };'
                         % (ids["ref_%d" % i], fname, ftype, fname))
    for i, fname in enumerate(ROOT_H):
        ref_lines.append('\t\t%s /* %s */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.c.h; path = %s; sourceTree = "<group>"; };'
                         % (ids["href_%d" % i], fname, fname))
    insert_before("/* End PBXFileReference section */", "\n".join(ref_lines) + "\n", "file refs")

    # 3) PBXGroup
    def children_for(key):
        out = ['\t\t\t\t%s /* %s */,' % (ids["ref_%d" % i], fname)
               for i, (k, fname, _) in enumerate(sources) if k == key]
        if key == "root":
            out += ['\t\t\t\t%s /* %s */,' % (ids["href_%d" % i], fname)
                    for i, fname in enumerate(ROOT_H)]
        return "\n".join(out)

    root_children = children_for("root")
    for child_key, child_name in [("src", "src_nc3000"), ("emu", "spce061a_emu"), ("host", "spce061a_host")]:
        root_children += "\n\t\t\t\t%s /* %s */," % (ids["group_" + child_key], child_name)
    group_blocks = ['\t\t%s /* NC3000 */ = {\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = (\n%s\n\t\t\t);\n\t\t\tpath = NC3000;\n\t\t\tsourceTree = "<group>";\n\t\t};'
                    % (ids["group_root"], root_children)]
    nested_paths = {"src": "src_nc3000", "misc": "misc", "ansi": "ansi",
                    "compare": "compare", "dsp": "dsp", "emu": "spce061a/emu", "host": "spce061a/host"}
    group_names = {"src": "src_nc3000", "misc": "misc", "ansi": "ansi",
                   "compare": "compare", "dsp": "dsp", "emu": "emu", "host": "host"}
    src_children = children_for("src")
    for ck in ["misc", "ansi", "compare", "dsp"]:
        src_children += "\n\t\t\t\t%s /* %s */," % (ids["group_" + ck], group_names[ck])
    for key in ["src", "misc", "ansi", "compare", "dsp", "emu", "host"]:
        ch = src_children if key == "src" else children_for(key)
        group_blocks.append('\t\t%s /* %s */ = {\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = (\n%s\n\t\t\t);\n\t\t\tpath = %s;\n\t\t\tsourceTree = "<group>";\n\t\t};'
                            % (ids["group_" + key], group_names[key], ch, nested_paths[key]))
    insert_before("/* End PBXGroup section */", "\n".join(group_blocks) + "\n", "groups")

    # Attach the NC3000 group inside the main Boxes group, next to NC1020, so
    # Xcode shows NC1020 / NC3000 as siblings.  path=NC3000 is then relative to
    # the Boxes group (Boxes/NC3000 on disk).
    nc1020_group_line = "\t\t\t\t07F88A351B8C4B6600B205DA /* NC1020 */,\n"
    replace_once(nc1020_group_line, nc1020_group_line + "\t\t\t\t%s /* NC3000 */,\n" % ids["group_root"], "Boxes child")

    # 4) sources
    source_lines = ['\t\t\t\t%s /* %s in Sources */,' % (ids["build_%d" % i], fname)
                    for i, (_, fname, _) in enumerate(sources)]
    anchor = "\t\t\t\t26803C102BD110CD00656002 /* LWTableView.m in Sources */,\n"
    replace_once(anchor, anchor + "\n".join(source_lines) + "\n", "sources anchor")

    # 5) build settings
    header_paths = "\n".join([
        '\t\t\t\tHEADER_SEARCH_PATHS = (', '\t\t\t\t\t"$(inherited)",',
        '\t\t\t\t\t"$(SRCROOT)/Boxes/NC3000",', '\t\t\t\t\t"$(SRCROOT)/Boxes/NC3000/src_nc3000",',
        '\t\t\t\t\t"$(SRCROOT)/Boxes/NC3000/src_nc3000/ansi",', '\t\t\t\t\t"$(SRCROOT)/Boxes/NC3000/src_nc3000/compare",',
        '\t\t\t\t\t"$(SRCROOT)/Boxes/NC3000/src_nc3000/misc",', '\t\t\t\t\t"$(SRCROOT)/Boxes/NC3000/spce061a/emu",',
        '\t\t\t\t\t"$(SRCROOT)/Boxes/NC3000/spce061a/host",', '\t\t\t\t\t"$(SRCROOT)/Boxes/NC3000/sdlshim",',
        '\t\t\t\t\t"$(SRCROOT)/Boxes/NC3000/sdlshim/SDL2",', '\t\t\t\t);',
        '\t\t\t\tGCC_PREPROCESSOR_DEFINITIONS = (', '\t\t\t\t\t"$(inherited)",', '\t\t\t\t\tHANDYPSP,', '\t\t\t\t);',
    ])
    for cfg_id in ["075192531B85CFBE00D38120", "075192541B85CFBE00D38120"]:
        start = s.find(cfg_id + " /* ")
        if start < 0: sys.exit("config not found: " + cfg_id)
        end = s.find("\t\t\tname = ", start)
        block = s[start:end]
        marker = '\t\t\t\tCODE_SIGN_IDENTITY = "Apple Development";\n'
        if marker not in block: sys.exit("marker not found in " + cfg_id)
        block = block.replace(marker, header_paths + "\n" + marker, 1)
        s = s[:start] + block + s[end:]
    print("step 1: NC3000 core integrated")

# ===========================================================================
# Step 2 — LWAudioOutput + AVFoundation
# ===========================================================================
if "LWAudioOutput.mm in Sources" not in s:
    B = "BB77A1000000000000000001"; RM = "BB77A1000000000000000002"; RH = "BB77A1000000000000000003"
    FB = "BB77A1000000000000000005"; FR = "BB77A1000000000000000006"; GI = "BB77A1000000000000000004"
    insert_before("/* End PBXBuildFile section */",
        '\t\t%s /* LWAudioOutput.mm in Sources */ = {isa = PBXBuildFile; fileRef = %s /* LWAudioOutput.mm */; };\n'
        '\t\t%s /* AVFoundation.framework in Frameworks */ = {isa = PBXBuildFile; fileRef = %s /* AVFoundation.framework */; };\n'
        % (B, RM, FB, FR), "audio build files")
    refs = ('\t\t%s /* LWAudioOutput.mm */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.cpp.objcpp; path = LWAudioOutput.mm; sourceTree = "<group>"; };\n'
            '\t\t%s /* LWAudioOutput.h */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.c.h; path = LWAudioOutput.h; sourceTree = "<group>"; };\n'
            '\t\t%s /* AVFoundation.framework */ = {isa = PBXFileReference; lastKnownFileType = wrapper.framework; name = AVFoundation.framework; path = System/Library/Frameworks/AVFoundation.framework; sourceTree = SDKROOT; };\n'
            % (RM, RH, FR))
    insert_before("/* End PBXFileReference section */", refs, "audio refs")
    audio_group = ('\t\t%s /* Audio */ = {\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = (\n\t\t\t\t%s /* LWAudioOutput.h */,\n\t\t\t\t%s /* LWAudioOutput.mm */,\n\t\t\t);\n\t\t\tpath = Audio;\n\t\t\tsourceTree = "<group>";\n\t\t};\n' % (GI, RH, RM))
    insert_before("/* End PBXGroup section */", audio_group, "audio group")
    pos = s.find("07BD82B31B8EC2DB00D19CD2 /* Utils */ = {")
    if pos < 0: sys.exit("Utils group not found")
    end = s.find("\t\t};", pos); block = s[pos:end]
    cl = "\t\t\tchildren = (\n"; cp = block.find(cl)
    if cp < 0: sys.exit("Utils children not found")
    cp += len(cl)
    block = block[:cp] + "\t\t\t\t%s /* Audio */,\n" % GI + block[cp:]
    s = s[:pos] + block + s[end:]
    a = "\t\t\t\t26803C102BD110CD00656002 /* LWTableView.m in Sources */,\n"
    replace_once(a, a + "\t\t\t\t%s /* LWAudioOutput.mm in Sources */,\n" % B, "audio sources")
    f = "\t\t\t\tA3054C5837A189CE784D49C0 /* libPods-Boxes.a in Frameworks */,\n"
    replace_once(f, f + "\t\t\t\t%s /* AVFoundation.framework in Frameworks */,\n" % FB, "avfoundation frameworks")
    print("step 2: audio integrated")

# ===========================================================================
# Step 3 — LWWQXMachineBackend
# ===========================================================================
if "LWWQXMachineBackend.mm in Sources" not in s:
    B = "CC88B2000000000000000001"; RM = "CC88B2000000000000000002"; RH = "CC88B2000000000000000003"
    insert_before("/* End PBXBuildFile section */",
        '\t\t%s /* LWWQXMachineBackend.mm in Sources */ = {isa = PBXBuildFile; fileRef = %s /* LWWQXMachineBackend.mm */; };\n' % (B, RM), "backend build file")
    refs = ('\t\t%s /* LWWQXMachineBackend.mm */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.cpp.objcpp; path = LWWQXMachineBackend.mm; sourceTree = "<group>"; };\n'
            '\t\t%s /* LWWQXMachineBackend.h */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.c.h; path = LWWQXMachineBackend.h; sourceTree = "<group>"; };\n' % (RM, RH))
    insert_before("/* End PBXFileReference section */", refs, "backend refs")
    pos = s.find("26803BFB2BCE4FF300656002 /* WQX */ = {")
    if pos < 0: sys.exit("WQX group not found")
    end = s.find("\t\t};", pos); block = s[pos:end]
    cl = "\t\t\tchildren = (\n"; cp = block.find(cl)
    if cp < 0: sys.exit("WQX children not found")
    cp += len(cl)
    block = block[:cp] + "\t\t\t\t%s /* LWWQXMachineBackend.h */,\n\t\t\t\t%s /* LWWQXMachineBackend.mm */,\n" % (RH, RM) + block[cp:]
    s = s[:pos] + block + s[end:]
    a = "\t\t\t\t26803C102BD110CD00656002 /* LWTableView.m in Sources */,\n"
    replace_once(a, a + "\t\t\t\t%s /* LWWQXMachineBackend.mm in Sources */,\n" % B, "backend sources")
    print("step 3: backend integrated")

with open(PBX, "w", encoding="utf-8") as f:
    f.write(s)

# --- structural validation (cheap, no Xcode needed) ------------------------
for token in ["/* Begin PBXBuildFile section */", "/* Begin PBXFileReference section */",
              "/* Begin PBXGroup section */", "/* Begin PBXSourcesBuildPhase section */",
              "/* Begin PBXFrameworksBuildPhase section */", "/* Begin XCBuildConfiguration section */"]:
    if token not in s:
        sys.exit("validation failed: missing " + token)
print("pbxproj patched and structurally validated:", PBX)
