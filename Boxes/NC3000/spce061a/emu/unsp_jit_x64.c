/* unsp_jit_x64.c - u'nSP (SPCE061A) 的 x86-64 dynarec（基本块翻译器）。
 *
 * 这个文件是**唯一**知道 x86 的地方：接口（unsp_jit.h）与架构无关，
 * 非 x86-64 主机（32 位 WinXP、Linux、ARM）在这里编成空实现，unsp_jit_run()
 * 返回 0，调用方整片走解释器 —— 行为逐字节不变。以后要上 AArch64：
 * 新加一个 unsp_jit_arm64.c（同样的接口 + 同样的块策略 + 同样的三条验收），
 * 由构建脚本按目标挑一个，别处一行都不用动。
 *
 * 与解释器**逐字节等价**的做法（本文件所有规则都服务于这一条）：
 *
 *  1. 只翻译 **ROM 里的代码**（取指时逐字检查来源；win/RAM/IO/0xFFFF 一律不翻译，
 *     该指令结束块、交回解释器）。ROM 启动后不可写（unsp_write 对 ROM 区间的写
 *     直接丢弃）⇒ 翻译出来的块永远有效，不需要失效/脏页机制；换固件时
 *     unsp_jit_reset() 一次即可（bridge 在 boot 里调）。
 *  2. 块 = 从入口线性扫，最多 32 条，遇到“不支持”（MUL/MULS、间接寻址、移位族、
 *     push/pop、F 格式里没实现的那几种）或控制转移为止。块内**每条指令**都有一张
 *     入口 stub（prologue + jmp），所以从任意一条指令地址进来都对。
 *  3. 每条指令 = [预算检查][宿主 pre 钩子][指令语义][PC 更新][宿主 post 钩子]
 *     [条数 +1][PC 校验]。pre/post 就是宿主解释器循环里的那两个钩子
 *     （spce_poll_irq / spce_tick + audio_pace + steps++），**每条指令的前后顺序、
 *     中断时序、音频节拍与解释器完全一致**。钩子把 PC 改掉（进中断）时，紧跟的
 *     PC 校验立刻跳回出口，把控制权交还 C 调度器。
 *  4. 控制转移：只有**条件相对跳转**在块内直接连（回边 = 原生循环，最热的那条）；
 *     其它（call/ret/goto/写 PC 的 load）一律按“PC 已经算好”回 C 调度器，
 *     由它查入口表进目标块的 stub —— 语义最简单，不会丢正确性。
 *  5. 记账：`cpu->cicount` 逐条累加与解释器**相同**的周期数（不是估算）；
 *     `l->steps` 由宿主 post 钩子照旧自增。
 *
 * 宿主 ABI：发射出来的代码按 **Win64** 调 C 函数（rcx/rdx/r8 传参 + 32 字节
 * shadow space），所以本文件只在 Windows x86-64 上启用（见下面的宏）。
 */
#include "unsp_jit.h"

#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32) && (defined(_M_X64) || defined(__x86_64__))
#define UNSP_JIT_X64 1
#endif

/* ==================================================================== */
/* 非 x86-64：空实现（调用方看到 run()==0 就走解释器，行为完全不变）      */
/* ==================================================================== */
#ifndef UNSP_JIT_X64

void *unsp_jit_create(void) { return 0; }
void  unsp_jit_destroy(void *j) { (void)j; }
void  unsp_jit_set_hooks(void *j, void (*pre)(void *), void (*post)(void *), void *ctx)
{ (void)j; (void)pre; (void)post; (void)ctx; }
void  unsp_jit_reset(void *j) { (void)j; }
uint32_t unsp_jit_run(void *j, unsp_t *cpu, uint32_t budget)
{ (void)j; (void)cpu; (void)budget; return 0; }
uint32_t unsp_jit_run_one(void *j, unsp_t *cpu, uint32_t budget)
{ (void)j; (void)cpu; (void)budget; return 0; }
void unsp_jit_stats(void *j, uint32_t *blocks, uint32_t *bytes, uint32_t *flushes)
{ (void)j; if (blocks) *blocks = 0; if (bytes) *bytes = 0; if (flushes) *flushes = 0; }

#else

#include <windows.h>

#define JIT_CODE_BYTES    (8u << 20)     /* 代码缓存 8 MB */
#define JIT_BLOCK_RESERVE 16384u         /* 每个块预留的上限（不够就整块放弃）*/
#define JIT_MAX_BLOCK     32             /* 一个块最多几条指令 */
#define JIT_FIX_MAX       512
#define JIT_IR_MAX        1024           /* 每条指令最多允许发射的字节数 */

/* x86-64 通用寄存器编号 */
enum {
    RAX_ = 0, RCX_ = 1, RDX_ = 2, RBX_ = 3, RSP_ = 4, RBP_ = 5, RSI_ = 6, RDI_ = 7,
    R8_ = 8, R9_ = 9, R10_ = 10, R11_ = 11, R12_ = 12, R13_ = 13, R14_ = 14, R15_ = 15
};

/* 发射代码里的固定分工（prologue 里设好）：
 *   rbx = unsp_t *cpu     r12 = 宿主 ctx     r13d = 剩余预算     r14d = 已执行条数
 * 临时寄存器 rax/rcx/rdx/r8/r9/r10/r11 全是调用者保存，跨钩子调用不作数。 */
#define RC_CPU  RBX_
#define RC_CTX  R12_
#define RC_BUD  R13_
#define RC_CNT  R14_

/* unsp_t 里用到的偏移量（编译期算出，发射成立即数）*/
#define O_R(i) ((int32_t)(offsetof(unsp_t, r) + 2 * (i)))
#define O_RAM  ((int32_t)offsetof(unsp_t, ram))
#define O_CIC  ((int32_t)offsetof(unsp_t, cicount))

/* 条件码 */
#define CC_E  4
#define CC_NE 5
#define CC_S  8
#define CC_AE 3

/* fixup 种类 */
#define FXK_EPI  0     /* 跳到出口（PC 已经算好，交回 C 调度器）*/
#define FXK_PC   1     /* 跳到某个指令地址：块里翻译过就直连，否则回出口 */
#define FXK_FALL 2     /* 顺序落到下一条：块里有就补成 5 字节 nop，否则回出口 */

typedef struct { uint8_t *site; uint16_t target; uint8_t kind; } jit_fix;

struct unsp_jit {
    uint8_t  *base, *code, *lim;      /* 代码缓存（bump 分配）*/
    uint8_t  *entry[0x10000];         /* 地址 → 入口 stub（(uint8_t*)1 = 已知翻不了）*/
    void    (*pre)(void *);
    void    (*post)(void *);
    void     *ctx;
    int       on;
    uint32_t  blocks, flushes;
};

typedef struct {
    struct unsp_jit *j;
    uint8_t *p;                       /* 写指针 */
    uint8_t *lim;                     /* 本块预留区末端 */
    uint8_t *epi;                     /* 出口地址（收尾时才确定）*/
    jit_fix  fx[JIT_FIX_MAX];
    int      nfx;
    uint8_t *lab_site[4];             /* 块内前向跳转的补丁点（每条指令体内用完即清）*/
    int      fail;
    uint16_t bpc[JIT_MAX_BLOCK];      /* 块内每条指令的地址 */
    uint8_t *body[JIT_MAX_BLOCK];     /* 块内每条指令体的入口 */
    int      nbody;
} bctx;

typedef uint32_t (*jit_fn)(unsp_t *, void *, uint32_t);

/* ==================== 编码原语 ==================== */

static void eb(bctx *bc, unsigned v) { *bc->p++ = (uint8_t)v; }
static void ew(bctx *bc, unsigned v) { eb(bc, v); eb(bc, (v >> 8) & 0xFF); }
static void ed(bctx *bc, uint32_t v) { ew(bc, v & 0xFFFF); ew(bc, (v >> 16) & 0xFFFF); }
static void eq(bctx *bc, uint64_t v) { ed(bc, (uint32_t)v); ed(bc, (uint32_t)(v >> 32)); }

static void rex(bctx *bc, int w, int r, int x, int b)
{
    unsigned v = 0x40u | (w ? 8u : 0u) | ((r & 8) ? 4u : 0u) |
                 ((x & 8) ? 2u : 0u) | ((b & 8) ? 1u : 0u);
    if (v != 0x40u) eb(bc, v);
}
static void mreg(bctx *bc, int reg, int rm) { eb(bc, 0xC0u | ((reg & 7) << 3) | (rm & 7)); }
/* [base + disp32]；base 是 rsp/r12 时要补一个 SIB */
static void mbase(bctx *bc, int reg, int base, int32_t disp)
{
    eb(bc, 0x80u | ((reg & 7) << 3) | (((base & 7) == 4) ? 4 : (base & 7)));
    if ((base & 7) == 4) eb(bc, 0x24);
    ed(bc, (uint32_t)disp);
}
/* [base + index*(1<<sl) + disp32]；index 不能是 rsp/r12 */
static void midx(bctx *bc, int reg, int base, int index, int sl, int32_t disp)
{
    eb(bc, 0x80u | ((reg & 7) << 3) | 4);
    eb(bc, (unsigned)(((sl & 3) << 6) | ((index & 7) << 3) | (base & 7)));
    ed(bc, (uint32_t)disp);
}

static void i_push(bctx *bc, int r) { if (r & 8) eb(bc, 0x41); eb(bc, 0x50 + (r & 7)); }
static void i_pop(bctx *bc, int r) { if (r & 8) eb(bc, 0x41); eb(bc, 0x58 + (r & 7)); }
static void i_ret(bctx *bc) { eb(bc, 0xC3); }
static void i_mov_rr(bctx *bc, int d, int s) { rex(bc, 0, s, 0, d); eb(bc, 0x89); mreg(bc, s, d); }
/* 64 位 mov：**传指针必须用它**（32 位 mov 会把高 32 位清零）*/
static void i_mov_rr64(bctx *bc, int d, int s) { rex(bc, 1, s, 0, d); eb(bc, 0x89); mreg(bc, s, d); }
static void i_mov_ri(bctx *bc, int d, uint32_t v) { rex(bc, 0, 0, 0, d); eb(bc, 0xB8 + (d & 7)); ed(bc, v); }
static void i_mov_r64_i64(bctx *bc, int d, uint64_t v) { rex(bc, 1, 0, 0, d); eb(bc, 0xB8 + (d & 7)); eq(bc, v); }
static void i_movzx_rm16(bctx *bc, int d, int base, int32_t disp)
{ rex(bc, 0, d, 0, base); eb(bc, 0x0F); eb(bc, 0xB7); mbase(bc, d, base, disp); }
static void i_movzx_rm16_idx(bctx *bc, int d, int base, int index, int sl, int32_t disp)
{ rex(bc, 0, d, index, base); eb(bc, 0x0F); eb(bc, 0xB7); midx(bc, d, base, index, sl, disp); }
static void i_movzx_rr8(bctx *bc, int d, int s) { rex(bc, 0, d, 0, s); eb(bc, 0x0F); eb(bc, 0xB6); mreg(bc, d, s); }
static void i_movzx_rr16(bctx *bc, int d, int s) { rex(bc, 0, d, 0, s); eb(bc, 0x0F); eb(bc, 0xB7); mreg(bc, d, s); }
static void i_mov_m16_i16(bctx *bc, int base, int32_t disp, unsigned v)
{ eb(bc, 0x66); rex(bc, 0, 0, 0, base); eb(bc, 0xC7); mbase(bc, 0, base, disp); ew(bc, v); }
static void i_mov_m16_r16(bctx *bc, int base, int32_t disp, int s)
{ eb(bc, 0x66); rex(bc, 0, s, 0, base); eb(bc, 0x89); mbase(bc, s, base, disp); }
static void i_mov_m16_r16_idx(bctx *bc, int base, int index, int sl, int32_t disp, int s)
{ eb(bc, 0x66); rex(bc, 0, s, index, base); eb(bc, 0x89); midx(bc, s, base, index, sl, disp); }
static void i_cmp_m16_i16(bctx *bc, int base, int32_t disp, unsigned v)
{ eb(bc, 0x66); rex(bc, 0, 0, 0, base); eb(bc, 0x81); mbase(bc, 7, base, disp); ew(bc, v); }
static void i_add_m32_i32(bctx *bc, int base, int32_t disp, uint32_t v)
{ rex(bc, 0, 0, 0, base); eb(bc, 0x81); mbase(bc, 0, base, disp); ed(bc, v); }
/* ext: 0=add 1=or 4=and 5=sub 6=xor 7=cmp */
static void i_alu_ri(bctx *bc, int ext, int r, uint32_t v)
{ rex(bc, 0, 0, 0, r); eb(bc, 0x81); mreg(bc, ext, r); ed(bc, v); }
/* op: 0x01=add 0x09=or 0x21=and 0x29=sub 0x31=xor 0x39=cmp */
static void i_alu_rr(bctx *bc, int op, int d, int s) { rex(bc, 0, s, 0, d); eb(bc, op); mreg(bc, s, d); }
static void i_test_rr(bctx *bc, int a, int b) { rex(bc, 0, b, 0, a); eb(bc, 0x85); mreg(bc, b, a); }
static void i_test_ri(bctx *bc, int r, uint32_t v) { rex(bc, 0, 0, 0, r); eb(bc, 0xF7); mreg(bc, 0, r); ed(bc, v); }
static void i_test16_rr(bctx *bc, int r)
{ eb(bc, 0x66); rex(bc, 0, r, 0, r); eb(bc, 0x85); mreg(bc, r, r); }
/* ext: 4=shl 5=shr 7=sar */
static void i_shift_i(bctx *bc, int ext, int r, int imm)
{ rex(bc, 0, 0, 0, r); eb(bc, 0xC1); mreg(bc, ext, r); eb(bc, (unsigned)imm); }
static void i_inc(bctx *bc, int r) { rex(bc, 0, 0, 0, r); eb(bc, 0xFF); mreg(bc, 0, r); }
static void i_sub_i8(bctx *bc, int r, int imm) { rex(bc, 0, 0, 0, r); eb(bc, 0x83); mreg(bc, 5, r); eb(bc, (unsigned)(imm & 0xFF)); }
static void i_setcc(bctx *bc, int cc, int r) { rex(bc, 0, 0, 0, r); eb(bc, 0x0F); eb(bc, 0x90 + cc); mreg(bc, 0, r); }
static void i_call_r(bctx *bc, int r) { rex(bc, 0, 0, 0, r); eb(bc, 0xFF); mreg(bc, 2, r); }
static void i_add_rsp_i8(bctx *bc, int imm) { rex(bc, 1, 0, 0, 0); eb(bc, 0x83); mreg(bc, 0, RSP_); eb(bc, (unsigned)(imm & 0xFF)); }
/* 调 C 函数（第一参数 = cpu）*/
static void i_call_c1(bctx *bc, void *fn)
{ i_mov_r64_i64(bc, RAX_, (uint64_t)(uintptr_t)fn); i_mov_rr64(bc, RCX_, RC_CPU); i_call_r(bc, RAX_); }

/* ==================== fixup / 块内标签 ==================== */

static void fx_add(bctx *bc, uint8_t *site, uint16_t target, int kind)
{
    if (bc->nfx >= JIT_FIX_MAX) { bc->fail = 1; return; }
    bc->fx[bc->nfx].site = site;
    bc->fx[bc->nfx].target = target;
    bc->fx[bc->nfx].kind = (uint8_t)kind;
    bc->nfx++;
}
static void i_jmp_fx(bctx *bc, uint16_t target, int kind)
{
    eb(bc, 0xE9);
    fx_add(bc, bc->p, target, kind);
    ed(bc, 0);
}
static void i_jcc_fx(bctx *bc, int cc, uint16_t target, int kind)
{
    eb(bc, 0x0F); eb(bc, 0x80 + cc);
    fx_add(bc, bc->p, target, kind);
    ed(bc, 0);
}
static void lab_jcc(bctx *bc, int cc, int id)
{
    eb(bc, 0x0F); eb(bc, 0x80 + cc);
    bc->lab_site[id] = bc->p;
    ed(bc, 0);
}
static void lab_jmp(bctx *bc, int id)
{
    eb(bc, 0xE9);
    bc->lab_site[id] = bc->p;
    ed(bc, 0);
}
static void lab_def(bctx *bc, int id)
{
    if (bc->lab_site[id]) {
        int32_t rel = (int32_t)(bc->p - (bc->lab_site[id] + 4));
        memcpy(bc->lab_site[id], &rel, 4);
        bc->lab_site[id] = NULL;
    }
}

/* ==================== 取指：只认 ROM ==================== */

/* 与 unsp_read() 的优先级完全一致（RAM → win → IO → 0xFFFF → ROM），
 * 但只接受“来自 rom[]”这一种情况：其余一律返回 0 = 这条不能翻译。 */
static int jit_fetch(unsp_t *cpu, uint16_t addr, uint16_t *out)
{
    if (addr < 0x800u) return 0;
    if (cpu->win && addr >= cpu->win_base && addr < cpu->win_end) return 0;
    if (addr >= 0x7000u && addr <= 0x7FFFu) return 0;
    if (addr == 0xFFFFu) return 0;
    if (cpu->rom && addr >= cpu->rom_base && addr < cpu->rom_end) {
        *out = cpu->rom[addr - cpu->rom_base];
        return 1;
    }
    return 0;
}

/* ==================== 每指令的公共头尾 ==================== */

/* 预算检查 + 宿主 pre 钩子（顺序与解释器循环一致：poll 在指令之前）*/
static void emit_pre(bctx *bc, uint16_t lpc)
{
    i_sub_i8(bc, RC_BUD, 1);                 /* 预算用完了？ */
    i_jcc_fx(bc, CC_S, 0, FXK_EPI);          /* js 出口 */
    if (bc->j->pre) {
        i_mov_r64_i64(bc, RAX_, (uint64_t)(uintptr_t)bc->j->pre);
        i_mov_rr64(bc, RCX_, RC_CTX);
        i_call_r(bc, RAX_);
        /* 钩子可能取了中断（PC 改到向量）⇒ 这一条不该在块里执行了 */
        i_cmp_m16_i16(bc, RC_CPU, O_R(7), lpc);
        i_jcc_fx(bc, CC_NE, 0, FXK_EPI);
    }
}

/* 宿主 post 钩子（spce_tick + audio_pace + steps++）+ 条数计数 */
static void emit_post(bctx *bc)
{
    if (bc->j->post) {
        i_mov_r64_i64(bc, RAX_, (uint64_t)(uintptr_t)bc->j->post);
        i_mov_rr64(bc, RCX_, RC_CTX);
        i_call_r(bc, RAX_);
    }
    i_inc(bc, RC_CNT);
}

/* r9d = (r10d < 0x800) ? cpu->ram[r10d] : unsp_read(cpu, r10d) */
static void emit_ld(bctx *bc)
{
    i_alu_ri(bc, 7, R10_, 0x800);            /* cmp r10d, 0x800 */
    lab_jcc(bc, CC_AE, 0);                   /* jae 慢路 */
    i_movzx_rm16_idx(bc, R9_, RC_CPU, R10_, 1, O_RAM);   /* r9d = ram[r10] */
    lab_jmp(bc, 1);
    lab_def(bc, 0);
    i_mov_rr(bc, RDX_, R10_);
    i_mov_rr64(bc, RCX_, RC_CPU);
    i_mov_r64_i64(bc, RAX_, (uint64_t)(uintptr_t)unsp_read);
    i_call_r(bc, RAX_);
    i_movzx_rr16(bc, R9_, RAX_);
    lab_def(bc, 1);
}

/* [r10d] = r8w（r8d 里是原始 r0 的 16 位值；慢路走 unsp_write）*/
static void emit_st(bctx *bc)
{
    i_alu_ri(bc, 7, R10_, 0x800);
    lab_jcc(bc, CC_AE, 2);
    i_mov_m16_r16_idx(bc, RC_CPU, R10_, 1, O_RAM, R8_);
    lab_jmp(bc, 3);
    lab_def(bc, 2);
    i_mov_rr64(bc, RCX_, RC_CPU);
    i_mov_rr(bc, RDX_, R10_);
    /* 第三个参数（值）已经在 r8d 里，原样 */
    i_mov_r64_i64(bc, RAX_, (uint64_t)(uintptr_t)unsp_write);
    i_call_r(bc, RAX_);
    lab_def(bc, 3);
}

/* SR 的 N/Z/S/C 更新：值在 edx，源操作数在 r8d 与 breg（都是 16 位零扩展值）*/
static void emit_nzsc(bctx *bc, int breg)
{
    i_mov_rr(bc, RCX_, R8_);
    i_alu_rr(bc, 0x31, RCX_, breg);          /* ecx = a ^ b */
    i_shift_i(bc, 5, RCX_, 15);
    i_mov_rr(bc, R10_, RDX_);
    i_shift_i(bc, 5, R10_, 16);
    i_alu_rr(bc, 0x31, RCX_, R10_);          /* S = bit16(v) ^ bit15(a^b) */
    i_alu_ri(bc, 4, RCX_, 1);
    i_shift_i(bc, 4, RCX_, 7);               /* → 0x80 */
    i_movzx_rm16(bc, RAX_, RC_CPU, O_R(6));
    i_alu_ri(bc, 4, RAX_, 0xFC3Fu);          /* 清 N/Z/S/C */
    i_alu_rr(bc, 0x09, RAX_, RCX_);
    i_mov_rr(bc, R10_, RDX_);
    i_alu_ri(bc, 4, R10_, 0x8000);
    i_shift_i(bc, 5, R10_, 6);               /* N → 0x200 */
    i_alu_rr(bc, 0x09, RAX_, R10_);
    i_mov_rr(bc, R10_, RDX_);
    i_shift_i(bc, 5, R10_, 16);
    i_alu_ri(bc, 4, R10_, 1);
    i_shift_i(bc, 4, R10_, 6);               /* C → 0x40 */
    i_alu_rr(bc, 0x09, RAX_, R10_);
    i_test16_rr(bc, RDX_);
    i_setcc(bc, CC_E, RCX_);
    i_movzx_rr8(bc, RCX_, RCX_);
    i_shift_i(bc, 4, RCX_, 8);               /* Z → 0x100 */
    i_alu_rr(bc, 0x09, RAX_, RCX_);
    i_mov_m16_r16(bc, RC_CPU, O_R(6), RAX_);
}

/* SR 的 N/Z 更新（值在 edx）*/
static void emit_nz(bctx *bc)
{
    i_movzx_rm16(bc, RAX_, RC_CPU, O_R(6));
    i_alu_ri(bc, 4, RAX_, 0xFCFFu);          /* 清 N/Z */
    i_mov_rr(bc, R10_, RDX_);
    i_alu_ri(bc, 4, R10_, 0x8000);
    i_shift_i(bc, 5, R10_, 6);
    i_alu_rr(bc, 0x09, RAX_, R10_);
    i_test16_rr(bc, RDX_);
    i_setcc(bc, CC_E, RCX_);
    i_movzx_rr8(bc, RCX_, RCX_);
    i_shift_i(bc, 4, RCX_, 8);
    i_alu_rr(bc, 0x09, RAX_, RCX_);
    i_mov_m16_r16(bc, RC_CPU, O_R(6), RAX_);
}

/* edx += (SR.C ? 1 : 0) —— addc/subc 用 */
static void emit_carry(bctx *bc)
{
    i_movzx_rm16(bc, RCX_, RC_CPU, O_R(6));
    i_alu_ri(bc, 4, RCX_, 0x40);
    i_shift_i(bc, 5, RCX_, 6);
    i_alu_rr(bc, 0x01, RDX_, RCX_);
}

/* ==================== 一条指令 ==================== */

enum { K_RET, K_CALL, K_GOTO, K_GOTOMR, K_REL, K_GEN };

/* 返回 1 = 翻译成功；0 = 不支持（调用方结束块，交给解释器）。
 * *stop = 1 表示这是块的最后一条（后面不会再顺序执行）。 */
static int emit_insn(bctx *bc, unsp_t *cpu, uint16_t lpc, uint16_t op,
                     uint16_t *pnext, int *pstop)
{
    int op0 = (op >> 12) & 15, opa = (op >> 9) & 7;
    int op1 = (op >> 6) & 7,  opn = (op >> 3) & 7, opb = op & 7;
    int lower = (op1 << 4) | op0;
    uint16_t imm = 0;
    int kind, opa7;

    *pnext = (uint16_t)(lpc + 1);
    *pstop = 0;

    /* ---------- 分类（顺序与 execute() 完全一致）---------- */
    if (op == 0x9A90 || op == 0x9A98) {
        kind = K_RET;
    } else if (op0 == 15) {
        if (op1 == 1 && (op & 0xF3C0u) == 0xF040u) {          /* call imm16 */
            if (!jit_fetch(cpu, (uint16_t)(lpc + 1), &imm)) return 0;
            kind = K_CALL;
        } else if (op1 == 2 && (op & 0xFFC0u) == 0xFE80u) {    /* goto imm16 */
            if (!jit_fetch(cpu, (uint16_t)(lpc + 1), &imm)) return 0;
            kind = K_GOTO;
        } else if (op1 == 3 && (op & 0xFFC0u) == 0xFEC0u) {    /* goto mr */
            kind = K_GOTOMR;
        } else {
            return 0;                                          /* MUL/MULS/系统指令 */
        }
    } else if (op1 < 2 && opa == 7) {
        kind = K_REL;                                          /* 条件相对跳转 */
    } else if (lower == 0x2D || lower == 0x29) {
        return 0;                                              /* push/pop Rx,Ry */
    } else if (op1 == 3 || op1 == 5 || op1 == 6 || op1 == 7) {
        return 0;                                              /* 间接寻址 / 移位 / 直接 6 位 */
    } else if (op1 == 4 && opn >= 4) {
        return 0;                                              /* asr 族 */
    } else if (op1 == 4 && opn >= 1 && opn <= 3) {
        if (!jit_fetch(cpu, (uint16_t)(lpc + 1), &imm)) return 0;
        kind = K_GEN;
    } else {
        kind = K_GEN;
    }
    if (kind == K_GEN && op0 == 0xD && !(op1 == 0 || op1 == 4))
        return 0;                                              /* store 只支持这两种形态 */

    opa7 = (opa == 7 && kind == K_GEN);                        /* 写 PC 的普通指令 */

    /* ---------- 发射 ---------- */
    bc->lab_site[0] = bc->lab_site[1] = bc->lab_site[2] = bc->lab_site[3] = NULL;
    emit_pre(bc, lpc);

    if (kind == K_RET) {
        int is_retf = (op == 0x9A90);
        i_mov_r64_i64(bc, RAX_, (uint64_t)(uintptr_t)(is_retf ? &unsp_op_retf : &unsp_op_reti));
        i_mov_rr64(bc, RCX_, RC_CPU);
        i_call_r(bc, RAX_);
        i_add_m32_i32(bc, RC_CPU, O_CIC, is_retf ? 5u : 8u);
        emit_post(bc);
        i_jmp_fx(bc, 0, FXK_EPI);              /* PC 是弹出来的：回调度器 */
        *pstop = 1;
        return 1;
    }

    if (kind == K_CALL || kind == K_GOTO) {
        int is_call = (kind == K_CALL);
        /* 模型里 execute() 之前 PC 已经是 lpc+1，助手靠它取 imm16 */
        i_mov_m16_i16(bc, RC_CPU, O_R(7), (unsigned)(lpc + 1));
        i_mov_r64_i64(bc, RAX_, (uint64_t)(uintptr_t)(is_call ? &unsp_op_call_imm
                                                                : &unsp_op_goto_imm));
        i_mov_rr64(bc, RCX_, RC_CPU);
        i_mov_ri(bc, RDX_, op);
        i_call_r(bc, RAX_);
        i_add_m32_i32(bc, RC_CPU, O_CIC, is_call ? 9u : 5u);
        emit_post(bc);
        i_cmp_m16_i16(bc, RC_CPU, O_R(7), imm);   /* 钩子没动 PC 就是跳到目标 */
        i_jcc_fx(bc, CC_NE, 0, FXK_EPI);
        i_jmp_fx(bc, imm, FXK_PC);
        *pstop = 1;
        return 1;
    }

    if (kind == K_GOTOMR) {
        i_call_c1(bc, (void *)&unsp_op_goto_mr);
        i_add_m32_i32(bc, RC_CPU, O_CIC, 5);
        emit_post(bc);
        i_jmp_fx(bc, 0, FXK_EPI);
        *pstop = 1;
        return 1;
    }

    if (kind == K_REL) {
        /* 注意：解释器里 execute() 之前 PC 已经推进到 lpc+1，所以相对跳转
         * 是 (lpc+1)±imm6，不是 lpc±imm6（差 1 会让整条回边跳错地址）。 */
        uint16_t tgt = (op1 == 0) ? (uint16_t)(lpc + 1 + (op & 0x3F))
                                  : (uint16_t)(lpc + 1 - (op & 0x3F));
        uint16_t nx  = (uint16_t)(lpc + 1);
        int nt_cc = -1;

        if (op0 != 14) {                        /* op0==14 是 jmp：无条件 */
            i_movzx_rm16(bc, RAX_, RC_CPU, O_R(6));
            switch (op0) {
            case 0:  i_test_ri(bc, RAX_, 0x40);  nt_cc = CC_NE; break;   /* jb  : !C */
            case 1:  i_test_ri(bc, RAX_, 0x40);  nt_cc = CC_E;  break;   /* jae : C  */
            case 2:  i_test_ri(bc, RAX_, 0x80);  nt_cc = CC_NE; break;   /* jge : !S */
            case 3:  i_test_ri(bc, RAX_, 0x80);  nt_cc = CC_E;  break;   /* jl  : S  */
            case 4:  i_test_ri(bc, RAX_, 0x100); nt_cc = CC_NE; break;   /* jne : !Z */
            case 5:  i_test_ri(bc, RAX_, 0x100); nt_cc = CC_E;  break;   /* je  : Z  */
            case 6:  i_test_ri(bc, RAX_, 0x200); nt_cc = CC_NE; break;   /* jpl : !N */
            case 7:  i_test_ri(bc, RAX_, 0x200); nt_cc = CC_E;  break;   /* jmi : N  */
            case 8:                                                      /* jbe */
                i_mov_rr(bc, RCX_, RAX_); i_alu_ri(bc, 4, RCX_, 0x140);
                i_alu_ri(bc, 7, RCX_, 0x40); nt_cc = CC_E; break;
            case 9:                                                      /* ja  */
                i_mov_rr(bc, RCX_, RAX_); i_alu_ri(bc, 4, RCX_, 0x140);
                i_alu_ri(bc, 7, RCX_, 0x40); nt_cc = CC_NE; break;
            case 10:                                                     /* jle */
                i_mov_rr(bc, RCX_, RAX_); i_alu_ri(bc, 4, RCX_, 0x180);
                i_test_rr(bc, RCX_, RCX_);   nt_cc = CC_E;  break;
            case 11:                                                     /* jg  */
                i_mov_rr(bc, RCX_, RAX_); i_alu_ri(bc, 4, RCX_, 0x180);
                i_test_rr(bc, RCX_, RCX_);   nt_cc = CC_NE; break;
            case 12:                                                     /* jvc */
            case 13:                                                     /* jvs */
                i_mov_rr(bc, RCX_, RAX_); i_shift_i(bc, 5, RCX_, 2);
                i_alu_rr(bc, 0x31, RCX_, RAX_);
                i_test_ri(bc, RCX_, 0x80);
                nt_cc = (op0 == 12) ? CC_NE : CC_E; break;
            default:
                return 0;                    /* 不该发生 */
            }
            lab_jcc(bc, nt_cc, 0);           /* 没跳 → 走“不取”那边 */
        }

        /* ---- 取了：PC = 目标，周期 4 ---- */
        i_mov_m16_i16(bc, RC_CPU, O_R(7), tgt);
        i_add_m32_i32(bc, RC_CPU, O_CIC, 4);
        emit_post(bc);
        i_cmp_m16_i16(bc, RC_CPU, O_R(7), tgt);
        i_jcc_fx(bc, CC_NE, 0, FXK_EPI);
        i_jmp_fx(bc, tgt, FXK_PC);

        if (op0 != 14) {
            lab_def(bc, 0);
            /* ---- 没取：PC = 下一条，周期 2 ---- */
            i_mov_m16_i16(bc, RC_CPU, O_R(7), nx);
            i_add_m32_i32(bc, RC_CPU, O_CIC, 2);
            emit_post(bc);
            i_cmp_m16_i16(bc, RC_CPU, O_R(7), nx);
            i_jcc_fx(bc, CC_NE, 0, FXK_EPI);
            i_jmp_fx(bc, nx, FXK_FALL);
            *pnext = nx;
            *pstop = 0;
        } else {
            *pstop = 1;
        }
        return 1;
    }

    /* ---------- K_GEN：通用形态 ---------- */
    {
        int r0reg = opa;
        int store = (op0 == 0xD);
        int wr = 0;
        uint16_t next = (uint16_t)(lpc + ((op1 == 4 && opn >= 1 && opn <= 3) ? 2 : 1));

        if (op1 == 4 && opn >= 1 && opn <= 3) r0reg = opb;
        *pnext = next;

        /* 先算操作数：r1 → r9d，可能的地址 → r10d */
        switch (op1) {
        case 0:
            i_movzx_rm16(bc, R10_, RC_CPU, O_R(5));         /* bp */
            i_alu_ri(bc, 0, R10_, op & 0x3F);               /* + imm6 */
            i_alu_ri(bc, 4, R10_, 0xFFFFu);                 /* 16 位截断 */
            if (!store) emit_ld(bc);
            break;
        case 1:
            i_mov_ri(bc, R9_, op & 0x3F);
            break;
        case 2:                                             /* 这个形态 r1 = 0 */
            i_mov_ri(bc, R9_, 0);
            break;
        case 4:
            if (opn == 0) {
                i_movzx_rm16(bc, R9_, RC_CPU, O_R(opb));
            } else if (opn == 1) {
                i_mov_ri(bc, R9_, imm);                     /* [lpc+1] 是 ROM 常量 */
            } else if (opn == 2) {
                i_mov_ri(bc, R10_, imm);
                if (!store) emit_ld(bc);
            } else {                                        /* opn == 3 */
                i_movzx_rm16(bc, R9_, RC_CPU, O_R(opa));    /* r1 = 老 r0 */
                i_mov_ri(bc, R10_, imm);
            }
            break;
        default:
            return 0;
        }

        /* op0==0xD 且 opn==3：模型里是 [imm16] = r[opb]，周期 7，直接返回 */
        if (store && op1 == 4 && opn == 3) {
            i_movzx_rm16(bc, R8_, RC_CPU, O_R(opb));
            i_mov_m16_i16(bc, RC_CPU, O_R(7), next);        /* [imm16]=r 也是 2 字长 */
            emit_st(bc);
            i_add_m32_i32(bc, RC_CPU, O_CIC, 7);
            emit_post(bc);
            i_cmp_m16_i16(bc, RC_CPU, O_R(7), next);
            i_jcc_fx(bc, CC_NE, 0, FXK_EPI);
            i_jmp_fx(bc, next, FXK_FALL);
            return 1;
        }

        i_movzx_rm16(bc, R8_, RC_CPU, O_R(r0reg));          /* r0 */

        /* 模型里 execute() 之前 PC 已经推进到顺序下一条；写 PC 的形态
         * （opa==7）由下面的写回覆盖掉，所以这里先写不影响。 */
        i_mov_m16_i16(bc, RC_CPU, O_R(7), next);

        if (store) {                                        /* op0 == 0xD：写完就结束 */
            emit_st(bc);
            i_add_m32_i32(bc, RC_CPU, O_CIC, 5);
            emit_post(bc);
            i_cmp_m16_i16(bc, RC_CPU, O_R(7), next);
            i_jcc_fx(bc, CC_NE, 0, FXK_EPI);
            i_jmp_fx(bc, next, FXK_FALL);
            return 1;
        }

        /* op0 语义：结果算到 edx，必要时更新 SR */
        switch (op0) {
        case 0x0:                                           /* add   */
            i_mov_rr(bc, RDX_, R8_); i_alu_rr(bc, 0x01, RDX_, R9_);
            if (opa != 7) emit_nzsc(bc, R9_);
            wr = 1; break;
        case 0x1:                                           /* addc  */
            i_mov_rr(bc, RDX_, R8_); i_alu_rr(bc, 0x01, RDX_, R9_);
            emit_carry(bc);
            if (opa != 7) emit_nzsc(bc, R9_);
            wr = 1; break;
        case 0x2:                                           /* sub   */
        case 0x4:                                           /* cmp   */
            i_mov_ri(bc, R11_, 0xFFFFu); i_alu_rr(bc, 0x29, R11_, R9_);   /* ~r1 */
            i_mov_rr(bc, RDX_, R8_); i_alu_rr(bc, 0x01, RDX_, R11_);
            i_alu_ri(bc, 0, RDX_, 1);
            if (opa != 7) emit_nzsc(bc, R11_);
            wr = (op0 == 0x2); break;
        case 0x3:                                           /* subc  */
            i_mov_ri(bc, R11_, 0xFFFFu); i_alu_rr(bc, 0x29, R11_, R9_);
            i_mov_rr(bc, RDX_, R8_); i_alu_rr(bc, 0x01, RDX_, R11_);
            emit_carry(bc);
            if (opa != 7) emit_nzsc(bc, R11_);
            wr = 1; break;
        case 0x6:                                           /* neg   */
            i_mov_ri(bc, RDX_, 0); i_alu_rr(bc, 0x29, RDX_, R9_);
            if (opa != 7) emit_nz(bc);
            wr = 1; break;
        case 0x8:                                           /* xor   */
            i_mov_rr(bc, RDX_, R8_); i_alu_rr(bc, 0x31, RDX_, R9_);
            if (opa != 7) emit_nz(bc);
            wr = 1; break;
        case 0x9:                                           /* load  */
            i_mov_rr(bc, RDX_, R9_);
            if (opa != 7 && cpu->ld_sets_flags) emit_nz(bc);
            wr = 1; break;
        case 0xA:                                           /* or    */
            i_mov_rr(bc, RDX_, R8_); i_alu_rr(bc, 0x09, RDX_, R9_);
            if (opa != 7) emit_nz(bc);
            wr = 1; break;
        case 0xB:                                           /* and   */
        case 0xC:                                           /* test  */
            i_mov_rr(bc, RDX_, R8_); i_alu_rr(bc, 0x21, RDX_, R9_);
            if (opa != 7) emit_nz(bc);
            wr = (op0 == 0xB); break;
        default:
            wr = 0; break;                                  /* 其余什么都不做 */
        }

        /* 写回：opn==3 写内存，其余写 r[opa]（opa==7 就是写 PC）*/
        if (wr) {
            if (op1 == 4 && opn == 3) {
                i_mov_ri(bc, R10_, imm);
                i_mov_rr(bc, R8_, RDX_);
                emit_st(bc);
            } else {
                i_mov_m16_r16(bc, RC_CPU, O_R(opa), RDX_);
            }
        }

        i_add_m32_i32(bc, RC_CPU, O_CIC, 3);
        emit_post(bc);

        if (opa7 && !(op1 == 4 && opn == 3)) {
            i_jmp_fx(bc, 0, FXK_EPI);                       /* 指令自己写了 PC */
        } else {
            i_cmp_m16_i16(bc, RC_CPU, O_R(7), next);
            i_jcc_fx(bc, CC_NE, 0, FXK_EPI);
            i_jmp_fx(bc, next, FXK_FALL);
        }
        return 1;
    }
}

/* ==================== 块的装配 ==================== */

static void emit_stub(bctx *bc, uint8_t *body)
{
    int32_t rel;
    uint8_t *site;
    i_push(bc, RC_CPU);
    i_push(bc, RC_CTX);
    i_push(bc, RC_BUD);
    i_push(bc, RC_CNT);
    i_add_rsp_i8(bc, -40);                   /* 32 字节 shadow space + 对齐 */
    i_mov_rr64(bc, RC_CPU, RCX_);
    i_mov_rr64(bc, RC_CTX, RDX_);
    i_mov_rr(bc, RC_BUD, R8_);
    i_alu_rr(bc, 0x31, RC_CNT, RC_CNT);      /* xor r14d, r14d */
    eb(bc, 0xE9);
    site = bc->p;
    rel = (int32_t)(body - (site + 4));
    ed(bc, (uint32_t)rel);
}

static void emit_epilogue(bctx *bc)
{
    i_mov_rr(bc, RAX_, RC_CNT);              /* 返回值 = 执行条数 */
    i_add_rsp_i8(bc, 40);
    i_pop(bc, RC_CNT);
    i_pop(bc, RC_BUD);
    i_pop(bc, RC_CTX);
    i_pop(bc, RC_CPU);
    i_ret(bc);
}

static uint8_t *body_of(bctx *bc, uint16_t pc)
{
    int i;
    for (i = 0; i < bc->nbody; i++)
        if (bc->bpc[i] == pc) return bc->body[i];
    return NULL;
}

static void resolve(bctx *bc)
{
    static const uint8_t nop5[5] = { 0x0F, 0x1F, 0x44, 0x00, 0x00 };
    int k;
    for (k = 0; k < bc->nfx; k++) {
        uint8_t *site = bc->fx[k].site;
        uint8_t *dst = bc->epi;
        if (bc->fx[k].kind != FXK_EPI) {
            uint8_t *b = body_of(bc, bc->fx[k].target);
            if (bc->fx[k].kind == FXK_FALL) {
                if (b) { memcpy(site - 1, nop5, 5); continue; }
                /* 块里没有下一条 → 回出口（PC 已经算好）*/
            } else if (b) {
                dst = b;
            }
        }
        {
            int32_t rel = (int32_t)(dst - (site + 4));
            memcpy(site, &rel, 4);
        }
    }
}

static void jit_flush(struct unsp_jit *j)
{
    memset(j->entry, 0, sizeof j->entry);
    j->code = j->base;
    j->flushes++;
}

/* 调试用：NC3_JIT_DUMP=<file> 把每个块发射出来的字节写下来，
 * 每块一条记录 = u32 起始 PC + u32 长度 + 数据（最后 8 字节是入口 stub[0] 的偏移）。
 * 反汇编：objdump -D -b binary -m i386:x86-64 <file 去掉 8 字节头> */
static void jit_dump_block(uint16_t start, const uint8_t *p, size_t n)
{
    static FILE *fp = NULL;
    static int tried = 0;
    if (!tried) {
        tried = 1;
        {
            const char *v = getenv("NC3_JIT_DUMP");
            if (v && *v) fp = fopen(v, "wb");
        }
        if (fp) {
            static const char hdr[9] = "NC3JITD1";
            fwrite(hdr, 1, 8, fp);
        }
    }
    if (!fp) return;
    {
        uint32_t a = start, b = (uint32_t)n;
        fwrite(&a, 4, 1, fp);
        fwrite(&b, 4, 1, fp);
        fwrite(p, 1, n, fp);
        fflush(fp);
    }
}

static int jit_compile(struct unsp_jit *j, unsp_t *cpu, uint16_t start)
{
    bctx bc;
    uint16_t pc = start, w = 0;
    uint8_t *stub[JIT_MAX_BLOCK];
    uint8_t *blk_start;
    int i, stop = 0;

    if ((size_t)(j->lim - j->code) < JIT_BLOCK_RESERVE) {
        jit_flush(j);
        if ((size_t)(j->lim - j->code) < JIT_BLOCK_RESERVE) return 0;
    }
    if (!jit_fetch(cpu, start, &w)) return 0;      /* 非 ROM：永远不翻译 */

    memset(&bc, 0, sizeof bc);
    bc.j = j;
    blk_start = bc.p = j->code;
    bc.lim = j->code + JIT_BLOCK_RESERVE;

    for (i = 0; i < JIT_MAX_BLOCK && !stop; i++) {
        uint16_t next = 0;
        if (!jit_fetch(cpu, pc, &w)) break;
        if (bc.p + JIT_IR_MAX > bc.lim) { bc.fail = 1; break; }
        bc.body[bc.nbody] = bc.p;
        bc.bpc[bc.nbody] = pc;
        if (!emit_insn(&bc, cpu, pc, w, &next, &stop)) break;
        bc.nbody++;
        pc = next;
    }
    if (bc.fail || bc.nbody == 0) return 0;

    /* 每条指令一个入口 stub（从任意一条指令地址都能进来）*/
    if (bc.p + (size_t)(bc.nbody + 1) * 128u > bc.lim) return 0;
    for (i = 0; i < bc.nbody; i++) {
        stub[i] = bc.p;
        emit_stub(&bc, bc.body[i]);
    }
    bc.epi = bc.p;
    emit_epilogue(&bc);
    if (bc.fail) return 0;
    resolve(&bc);

    for (i = 0; i < bc.nbody; i++)
        j->entry[bc.bpc[i]] = stub[i];
    FlushInstructionCache(GetCurrentProcess(), blk_start, (SIZE_T)(bc.p - blk_start));
    jit_dump_block(start, blk_start, (size_t)(bc.p - blk_start));
    j->code = bc.p;
    j->blocks++;
    return 1;
}

/* ==================== 对外接口 ==================== */

void *unsp_jit_create(void)
{
    struct unsp_jit *j = (struct unsp_jit *)calloc(1, sizeof *j);
    if (!j) return 0;
    j->base = (uint8_t *)VirtualAlloc(0, JIT_CODE_BYTES, MEM_COMMIT | MEM_RESERVE,
                                      PAGE_EXECUTE_READWRITE);
    if (!j->base) { free(j); return 0; }
    j->lim = j->base + JIT_CODE_BYTES;
    j->code = j->base;
    j->on = 1;
    return j;
}

void unsp_jit_destroy(void *jv)
{
    struct unsp_jit *j = (struct unsp_jit *)jv;
    if (!j) return;
    if (j->base) VirtualFree(j->base, 0, MEM_RELEASE);
    free(j);
}

void unsp_jit_set_hooks(void *jv, void (*pre)(void *), void (*post)(void *), void *ctx)
{
    struct unsp_jit *j = (struct unsp_jit *)jv;
    if (!j) return;
    if (j->pre != pre || j->post != post) jit_flush(j);   /* 钩子地址是烧进代码里的 */
    j->pre = pre;
    j->post = post;
    j->ctx = ctx;
}

void unsp_jit_reset(void *jv)
{
    struct unsp_jit *j = (struct unsp_jit *)jv;
    if (j) jit_flush(j);
}

/* 跑一个块（或一条解释指令）。返回执行条数；0 = 引擎不可用。 */
static uint32_t run_one(struct unsp_jit *j, unsp_t *cpu, uint32_t budget)
{
    uint16_t pc = cpu->r[7];
    uint8_t *e = j->entry[pc];
    if (!e || e == (uint8_t *)1) {
        if (!e) {
            if (!jit_compile(j, cpu, pc)) {
                /* 这个地址翻不了（非 ROM / 指令不支持 / 缓存问题）：解释器跑一条 */
                if ((size_t)(j->lim - j->code) >= JIT_BLOCK_RESERVE)
                    j->entry[pc] = (uint8_t *)1;
            }
            e = j->entry[pc];
            if (e == (uint8_t *)1 || !e) {
                if (j->pre) j->pre(j->ctx);
                unsp_step(cpu);
                if (j->post) j->post(j->ctx);
                return 1;
            }
        }
        /* 已知翻不了：解释器一条 */
        if (j->pre) j->pre(j->ctx);
        unsp_step(cpu);
        if (j->post) j->post(j->ctx);
        return 1;
    }
    return ((jit_fn)e)(cpu, j->ctx, budget);
}

static int run_ready(struct unsp_jit *j, unsp_t *cpu, uint32_t budget)
{
    if (!j || !j->on || budget == 0) return 0;
    /* 有跟踪钩子时 JIT 必须让路（逐条 trace 的语义在解释器里）*/
    if (cpu->trace || cpu->rd_trace || cpu->wr_trace) return 0;
    return 1;
}

uint32_t unsp_jit_run(void *jv, unsp_t *cpu, uint32_t budget)
{
    struct unsp_jit *j = (struct unsp_jit *)jv;
    uint32_t done = 0;
    if (!run_ready(j, cpu, budget)) return 0;
    while (done < budget) {
        uint32_t n = run_one(j, cpu, budget - done);
        if (n == 0) { j->on = 0; break; }          /* 防御：不该发生 */
        done += n;
    }
    return done;
}

uint32_t unsp_jit_run_one(void *jv, unsp_t *cpu, uint32_t budget)
{
    struct unsp_jit *j = (struct unsp_jit *)jv;
    if (!run_ready(j, cpu, budget)) return 0;
    return run_one(j, cpu, budget);
}

void unsp_jit_stats(void *jv, uint32_t *blocks, uint32_t *bytes, uint32_t *flushes)
{
    struct unsp_jit *j = (struct unsp_jit *)jv;
    if (blocks)  *blocks  = j ? j->blocks : 0;
    if (bytes)   *bytes   = j ? (uint32_t)(j->code - j->base) : 0;
    if (flushes) *flushes = j ? j->flushes : 0;
}

#endif /* UNSP_JIT_X64 */
