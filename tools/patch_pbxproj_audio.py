#!/usr/bin/env python3
# DEPRECATED (2026-11-29): pbxproj is now generated from project.yml via
# `xcodegen generate`.  UUID anchors are stale; historical reference only. DO NOT RUN.
"""Add LWAudioOutput.{h,mm} (NC3000 AVAudioEngine output) to the Boxes target.
Idempotent. Run after patch_pbxproj_nc3000.py.
"""
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PBX = os.path.join(ROOT, "Boxes.xcodeproj", "project.pbxproj")
s = open(PBX, encoding="utf-8").read()

if "LWAudioOutput.mm in Sources" in s:
    print("audio files already in pbxproj; nothing to do")
    sys.exit(0)

# File refs / build file IDs (deterministic, not colliding with AA55C3* ids).
BUILD_ID = "BB77A1000000000000000001"
REF_MM = "BB77A1000000000000000002"
REF_H = "BB77A1000000000000000003"
GROUP_ID = "BB77A1000000000000000004"  # Audio group under Utils
FW_BUILD = "BB77A1000000000000000005"  # AVFoundation in Frameworks
FW_REF = "BB77A1000000000000000006"    # AVFoundation.framework file ref

# 1) PBXBuildFile
s = s.replace(
    "/* End PBXBuildFile section */",
    '\t\t%s /* LWAudioOutput.mm in Sources */ = {isa = PBXBuildFile; fileRef = %s /* LWAudioOutput.mm */; };\n'
    '\t\t%s /* AVFoundation.framework in Frameworks */ = {isa = PBXBuildFile; fileRef = %s /* AVFoundation.framework */; };\n'
    '/* End PBXBuildFile section */' % (BUILD_ID, REF_MM, FW_BUILD, FW_REF),
    1)

# 2) PBXFileReference
refs = (
    '\t\t%s /* LWAudioOutput.mm */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.cpp.objcpp; path = LWAudioOutput.mm; sourceTree = "<group>"; };\n'
    '\t\t%s /* LWAudioOutput.h */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.c.h; path = LWAudioOutput.h; sourceTree = "<group>"; };\n'
    % (REF_MM, REF_H))
refs += ('\t\t%s /* AVFoundation.framework */ = {isa = PBXFileReference; lastKnownFileType = wrapper.framework; name = AVFoundation.framework; path = System/Library/Frameworks/AVFoundation.framework; sourceTree = SDKROOT; };\n' % FW_REF)
s = s.replace("/* End PBXFileReference section */", refs + "/* End PBXFileReference section */", 1)

# 3) PBXGroup: create Audio group, add it to the Utils group.
audio_group = (
    '\t\t%s /* Audio */ = {\n'
    '\t\t\tisa = PBXGroup;\n'
    '\t\t\tchildren = (\n'
    '\t\t\t\t%s /* LWAudioOutput.h */,\n'
    '\t\t\t\t%s /* LWAudioOutput.mm */,\n'
    '\t\t\t);\n'
    '\t\t\tpath = Audio;\n'
    '\t\t\tsourceTree = "<group>";\n'
    '\t\t};\n' % (GROUP_ID, REF_H, REF_MM))
s = s.replace("/* End PBXGroup section */", audio_group + "/* End PBXGroup section */", 1)

# Find the Utils group and add the Audio subgroup to its children.
utils_marker = "07BD82B31B8EC2DB00D19CD2 /* Utils */ = {"
pos = s.find(utils_marker)
if pos < 0:
    sys.exit("Utils group not found")
end = s.find("\t\t};", pos)
block = s[pos:end]
# Insert after the children = ( line of the Utils group
child_line = "\t\t\tchildren = (\n"
cp = block.find(child_line)
if cp < 0:
    sys.exit("Utils children not found")
cp += len(child_line)
block = block[:cp] + "\t\t\t\t%s /* Audio */,\n" % GROUP_ID + block[cp:]
s = s[:pos] + block + s[end:]

# 4) PBXSourcesBuildPhase
s = s.replace(
    "\t\t\t\t26803C102BD110CD00656002 /* LWTableView.m in Sources */,\n",
    "\t\t\t\t26803C102BD110CD00656002 /* LWTableView.m in Sources */,\n"
    "\t\t\t\t%s /* LWAudioOutput.mm in Sources */,\n" % BUILD_ID,
    1)

# 5) Frameworks build phase: link AVFoundation.framework
s = s.replace(
    "\t\t\t\tA3054C5837A189CE784D49C0 /* libPods-Boxes.a in Frameworks */,\n",
    "\t\t\t\tA3054C5837A189CE784D49C0 /* libPods-Boxes.a in Frameworks */,\n"
    "\t\t\t\t%s /* AVFoundation.framework in Frameworks */,\n" % FW_BUILD,
    1)

open(PBX, "w", encoding="utf-8").write(s)
print("added LWAudioOutput to pbxproj")
