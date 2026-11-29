#!/usr/bin/env python3
# DEPRECATED (2026-11-29): pbxproj is now generated from project.yml via
# `xcodegen generate`.  UUID anchors are stale; historical reference only. DO NOT RUN.
"""Add LWWQXMachineBackend.{h,mm} (unified machine facade) to the Boxes target.
Idempotent. Run after patch_pbxproj_nc3000.py / patch_pbxproj_audio.py.
"""
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PBX = os.path.join(ROOT, "Boxes.xcodeproj", "project.pbxproj")
s = open(PBX, encoding="utf-8").read()

if "LWWQXMachineBackend.mm in Sources" in s:
    print("backend files already in pbxproj; nothing to do")
    sys.exit(0)

BUILD_ID = "CC88B2000000000000000001"
REF_MM = "CC88B2000000000000000002"
REF_H = "CC88B2000000000000000003"

# 1) PBXBuildFile
s = s.replace(
    "/* End PBXBuildFile section */",
    '\t\t%s /* LWWQXMachineBackend.mm in Sources */ = {isa = PBXBuildFile; fileRef = %s /* LWWQXMachineBackend.mm */; };\n/* End PBXBuildFile section */' % (BUILD_ID, REF_MM),
    1)

# 2) PBXFileReference
refs = (
    '\t\t%s /* LWWQXMachineBackend.mm */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.cpp.objcpp; path = LWWQXMachineBackend.mm; sourceTree = "<group>"; };\n'
    '\t\t%s /* LWWQXMachineBackend.h */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.c.h; path = LWWQXMachineBackend.h; sourceTree = "<group>"; };\n'
    % (REF_MM, REF_H))
s = s.replace("/* End PBXFileReference section */", refs + "/* End PBXFileReference section */", 1)

# 3) Add to WQX group (find the WQX group's children)
wqx_marker = "26803BFB2BCE4FF300656002 /* WQX */ = {"
pos = s.find(wqx_marker)
if pos < 0:
    sys.exit("WQX group not found")
end = s.find("\t\t};", pos)
block = s[pos:end]
child_line = "\t\t\tchildren = (\n"
cp = block.find(child_line)
if cp < 0:
    sys.exit("WQX children not found")
cp += len(child_line)
block = block[:cp] + "\t\t\t\t%s /* LWWQXMachineBackend.h */,\n\t\t\t\t%s /* LWWQXMachineBackend.mm */,\n" % (REF_H, REF_MM) + block[cp:]
s = s[:pos] + block + s[end:]

# 4) PBXSourcesBuildPhase
s = s.replace(
    "\t\t\t\t26803C102BD110CD00656002 /* LWTableView.m in Sources */,\n",
    "\t\t\t\t26803C102BD110CD00656002 /* LWTableView.m in Sources */,\n"
    "\t\t\t\t%s /* LWWQXMachineBackend.mm in Sources */,\n" % BUILD_ID,
    1)

open(PBX, "w", encoding="utf-8").write(s)
print("added LWWQXMachineBackend to pbxproj")
