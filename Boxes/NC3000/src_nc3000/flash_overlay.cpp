#include "flash_overlay.h"

#include "comm.h"
#include "nor.h"
#include "nand.h"

#include <algorithm>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

namespace {

const uint8_t kMagic[8] = {'B', 'X', 'F', 'L', 'S', 'H', '1', '0'};
const uint32_t kVersion = 1;
const size_t kNorPageSize = 0x8000;
const size_t kInfoBlockSize = 0x100;
const size_t kNandPageSize = 528;

std::string g_overlayPath;
std::vector<uint8_t> g_norDirty(32, 0);  // sizeof(nor_buff) / 0x8000
std::vector<uint8_t> g_nandDirty;         // one bit per NAND page
bool g_infoDirty = false;

void ensureMaps() {
    if (g_norDirty.size() != sizeof(nor_buff) / kNorPageSize) {
        g_norDirty.assign(sizeof(nor_buff) / kNorPageSize, 0);
    }
    size_t bytes = (nand_page_count() + 7) / 8;
    if (g_nandDirty.size() != bytes) g_nandDirty.assign(bytes, 0);
}

void put32(std::vector<uint8_t>& out, uint32_t value) {
    out.push_back((uint8_t)(value & 0xff));
    out.push_back((uint8_t)((value >> 8) & 0xff));
    out.push_back((uint8_t)((value >> 16) & 0xff));
    out.push_back((uint8_t)((value >> 24) & 0xff));
}

uint32_t get32(const uint8_t* p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
           ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

bool writeAtomically(const std::string& path, const std::vector<uint8_t>& bytes) {
    if (path.empty() || bytes.empty()) return false;
    std::string tmp = path + ".tmp";
    FILE* f = std::fopen(tmp.c_str(), "wb");
    if (!f) return false;
    bool ok = std::fwrite(bytes.data(), 1, bytes.size(), f) == bytes.size();
    if (ok) ok = std::fflush(f) == 0;
    if (std::fclose(f) != 0) ok = false;
    if (!ok) {
        std::remove(tmp.c_str());
        return false;
    }
    if (std::rename(tmp.c_str(), path.c_str()) != 0) {
        std::remove(tmp.c_str());
        return false;
    }
    return true;
}

size_t norDirtyCount() {
    size_t count = 0;
    for (uint8_t flag : g_norDirty) count += flag ? 1 : 0;
    return count;
}

size_t nandDirtyCount() {
    size_t count = 0;
    for (size_t page = 0; page < nand_page_count(); ++page) {
        if (g_nandDirty[page / 8] & (1u << (page % 8))) ++count;
    }
    return count;
}

}  // namespace

void LWBeginFlashSession(const std::string& path) {
    g_overlayPath = path;
    ensureMaps();
    std::fill(g_norDirty.begin(), g_norDirty.end(), 0);
    std::fill(g_nandDirty.begin(), g_nandDirty.end(), 0);
    g_infoDirty = false;
}

void LWSetFlashOverlayPath(const std::string& path) {
    g_overlayPath = path;
}

uint8_t* LWNorWritableBase() {
    return nor_buff;
}

void LWMarkNorDirty(uint8_t* ptr, size_t length) {
    if (!ptr || length == 0) return;
    ensureMaps();
    uint8_t* base = nor_buff;
    if (ptr < base || ptr >= base + sizeof(nor_buff)) return;
    size_t start = (size_t)(ptr - base);
    size_t end = start + length;
    if (end > sizeof(nor_buff)) end = sizeof(nor_buff);
    for (size_t page = start / kNorPageSize;
         page < g_norDirty.size() && page <= (end - 1) / kNorPageSize; ++page) {
        g_norDirty[page] = 1;
    }
}

void LWMarkInfoBlockDirty(size_t offset, size_t length) {
    if (offset >= kInfoBlockSize || length == 0) return;
    g_infoDirty = true;
}

void LWMarkNandDirty(size_t byteOffset, size_t length) {
    if (length == 0) return;
    ensureMaps();
    size_t total = nand_page_count() * kNandPageSize;
    if (byteOffset >= total) return;
    size_t end = byteOffset + length;
    if (end > total) end = total;
    for (size_t page = byteOffset / kNandPageSize;
         page < nand_page_count() && page <= (end - 1) / kNandPageSize; ++page) {
        g_nandDirty[page / 8] |= (uint8_t)(1u << (page % 8));
    }
}

void LWReloadMasterFlashBaseline() {
    ensureMaps();
    // Same master-dump load sequence as LoadNC2k(), without touching CPU/RAM
    // state. These loaders do not mark pages dirty; clear maps afterwards.
    init_nor();
    read_nand0_file();
    read_nand_file();
    std::fill(g_norDirty.begin(), g_norDirty.end(), 0);
    std::fill(g_nandDirty.begin(), g_nandDirty.end(), 0);
    g_infoDirty = false;
}

bool LWValidateFlashOverlayFile(const std::string& path) {
    if (path.empty()) return false;
    FILE* f = std::fopen(path.c_str(), "rb");
    if (!f) return true;  // missing overlay: pristine master flash baseline
    bool ok = true;
    uint8_t head[8 + 4 + 4 + 4 + 1 + 4];
    if (std::fread(head, 1, sizeof(head), f) != sizeof(head) ||
        std::memcmp(head, kMagic, sizeof(kMagic)) != 0 ||
        get32(head + 8) != kVersion) {
        ok = false;
    } else {
        uint32_t norCount = get32(head + 12);
        bool hasInfo = head[20] != 0;
        uint32_t nandCount = get32(head + 21);
        ensureMaps();
        const size_t norPages = sizeof(nor_buff) / kNorPageSize;
        const size_t nandPages = nand_page_count();
        std::vector<uint8_t> seenNor(norPages, 0), seenNand(g_nandDirty.size(), 0);
        if (norCount > norPages || nandCount > nandPages) ok = false;

        std::vector<uint8_t> entry(4 + (kNorPageSize > kNandPageSize ? kNorPageSize : kNandPageSize));
        for (uint32_t i = 0; ok && i < norCount; ++i) {
            if (std::fread(entry.data(), 1, 4 + kNorPageSize, f) != 4 + kNorPageSize) { ok = false; break; }
            uint32_t idx = get32(entry.data());
            if (idx >= norPages || seenNor[idx]) { ok = false; break; }
            seenNor[idx] = 1;
        }
        if (ok && hasInfo) {
            if (std::fread(entry.data(), 1, kInfoBlockSize, f) != kInfoBlockSize) ok = false;
        }
        for (uint32_t i = 0; ok && i < nandCount; ++i) {
            if (std::fread(entry.data(), 1, 4 + kNandPageSize, f) != 4 + kNandPageSize) { ok = false; break; }
            uint32_t idx = get32(entry.data());
            if (idx >= nandPages || (seenNand[idx / 8] & (1u << (idx % 8)))) { ok = false; break; }
            seenNand[idx / 8] |= (uint8_t)(1u << (idx % 8));
        }
    }
    // Reject trailing bytes after the declared entries (same exact-length rule
    // as LWValidateFlashOverlayHeaderSize()).
    if (ok && std::fgetc(f) != EOF) ok = false;
    std::fclose(f);
    if (!ok) std::printf("[flash overlay] invalid/corrupt overlay rejected: %s\n", path.c_str());
    return ok;
}

bool LWValidateFlashOverlayHeaderSize(const std::string& path) {
    if (path.empty()) return false;
    FILE* f = std::fopen(path.c_str(), "rb");
    if (!f) return true;  // missing overlay: pristine master flash baseline
    bool ok = false;
    uint8_t head[8 + 4 + 4 + 4 + 1 + 4];
    if (std::fread(head, 1, sizeof(head), f) == sizeof(head) &&
        std::memcmp(head, kMagic, sizeof(kMagic)) == 0 &&
        get32(head + 8) == kVersion) {
        uint32_t norCount = get32(head + 12);
        bool hasInfo = head[20] != 0;
        uint32_t nandCount = get32(head + 21);
        // Deliberately avoid ensureMaps() / g_nandDirty here: this runs on the
        // main thread while the emulation thread may be touching dirty maps.
        const size_t norPages = sizeof(nor_buff) / kNorPageSize;
        const size_t nandPages = nand_page_count();
        if (norCount <= norPages && nandCount <= nandPages) {
            const uint64_t expected =
                (uint64_t)sizeof(head) +
                (uint64_t)norCount * (uint64_t)(4 + kNorPageSize) +
                (hasInfo ? (uint64_t)kInfoBlockSize : 0ULL) +
                (uint64_t)nandCount * (uint64_t)(4 + kNandPageSize);
            if (std::fseek(f, 0, SEEK_END) == 0) {
                long fsize = std::ftell(f);
                ok = (fsize >= 0 && (uint64_t)fsize == expected);
            }
        }
    }
    std::fclose(f);
    return ok;
}

void LWApplyFlashOverlayFrom(const std::string& path) {
    if (path.empty()) return;
    ensureMaps();
    // Loading a different snapshot discards both RAM and flash changes from
    // the previous run; the overlay about to be applied is the new baseline.
    // Callers loading a different session must first restore master dumps
    // via LWReloadMasterFlashBaseline() (bridge LoadState() does).
    std::fill(g_norDirty.begin(), g_norDirty.end(), 0);
    std::fill(g_nandDirty.begin(), g_nandDirty.end(), 0);
    g_infoDirty = false;
    FILE* f = std::fopen(path.c_str(), "rb");
    if (!f) return;  // no overlay yet: pristine dumps are the baseline

    // magic, version, norCount, reserved, info-block flag, nandCount
    uint8_t head[8 + 4 + 4 + 4 + 1 + 4];
    if (std::fread(head, 1, sizeof(head), f) != sizeof(head) ||
        std::memcmp(head, kMagic, sizeof(kMagic)) != 0 ||
        get32(head + 8) != kVersion) {
        std::fclose(f);
        std::printf("[flash overlay] bad header in %s, ignore\n", path.c_str());
        return;
    }
    uint32_t norCount = get32(head + 12);
    bool hasInfo = head[20] != 0;
    uint32_t nandCount = get32(head + 21);

    std::vector<uint8_t> page(kNandPageSize > kNorPageSize ? kNandPageSize : kNorPageSize);
    bool truncated = false;  // never read again after a short read hit EOF/error
    for (uint32_t i = 0; i < norCount && !truncated; ++i) {
        uint8_t idxBytes[4];
        if (std::fread(idxBytes, 1, 4, f) != 4) { truncated = true; break; }
        uint32_t idx = get32(idxBytes);
        if (std::fread(page.data(), 1, kNorPageSize, f) != kNorPageSize) { truncated = true; break; }
        if (idx < g_norDirty.size()) {
            std::memcpy(nor_buff + (size_t)idx * kNorPageSize, page.data(), kNorPageSize);
            g_norDirty[idx] = 1;  // still different from the pristine dump
        }
    }
    if (!truncated && hasInfo) {
        uint8_t info[kInfoBlockSize];
        if (std::fread(info, 1, sizeof(info), f) == sizeof(info)) {
            std::memcpy(nor_info_block, info, sizeof(info));
            g_infoDirty = true;
        } else {
            truncated = true;
        }
    }
    uint8_t* nandBase = nand_writable_base();
    for (uint32_t i = 0; i < nandCount && !truncated; ++i) {
        uint8_t idxBytes[4];
        if (std::fread(idxBytes, 1, 4, f) != 4) break;
        uint32_t idx = get32(idxBytes);
        if (std::fread(page.data(), 1, kNandPageSize, f) != kNandPageSize) break;
        if (idx < nand_page_count() && nandBase) {
            std::memcpy(nandBase + (size_t)idx * kNandPageSize, page.data(), kNandPageSize);
            g_nandDirty[idx / 8] |= (uint8_t)(1u << (idx % 8));
        }
    }
    std::fclose(f);
}

void LWApplyFlashOverlay() {
    LWApplyFlashOverlayFrom(g_overlayPath);
}

bool LWSaveFlashOverlayTo(const std::string& path) {
    if (path.empty()) return false;
    ensureMaps();
    size_t norCount = norDirtyCount();
    size_t nandCount = nandDirtyCount();
    if (norCount == 0 && !g_infoDirty && nandCount == 0) {
        // Nothing differs from the master dumps anymore.
        std::remove(path.c_str());
        return true;
    }

    std::vector<uint8_t> out;
    out.reserve(64 * 1024);
    out.insert(out.end(), kMagic, kMagic + sizeof(kMagic));
    put32(out, kVersion);
    put32(out, (uint32_t)norCount);
    put32(out, 0);  // reserved
    out.push_back(g_infoDirty ? 1 : 0);
    put32(out, (uint32_t)nandCount);
    for (size_t page = 0; page < g_norDirty.size(); ++page) {
        if (!g_norDirty[page]) continue;
        put32(out, (uint32_t)page);
        const uint8_t* src = nor_buff + page * kNorPageSize;
        out.insert(out.end(), src, src + kNorPageSize);
    }
    if (g_infoDirty) {
        out.insert(out.end(), nor_info_block, nor_info_block + kInfoBlockSize);
    }
    uint8_t* nandBase = nand_writable_base();
    for (size_t page = 0; page < nand_page_count(); ++page) {
        if (!(g_nandDirty[page / 8] & (1u << (page % 8)))) continue;
        put32(out, (uint32_t)page);
        const uint8_t* src = nandBase + page * kNandPageSize;
        out.insert(out.end(), src, src + kNandPageSize);
    }
    return writeAtomically(path, out);
}

bool LWSaveCurrentFlashOverlay() {
    return LWSaveFlashOverlayTo(g_overlayPath);
}
