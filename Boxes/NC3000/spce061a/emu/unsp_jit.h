/* unsp_jit.h - u'nSP (SPCE061A) 的 x86-64 dynarec（基本块翻译器）。
 *
 * 只有 x86-64 主机才有发射器；32 位（WinXP 版）与其它体系结构上这些函数一律
 * 是空实现（unsp_jit_run() 返回 0），调用方看到 0 就走解释器，行为完全不变。
 *
 * 用法（宿主每片调用一次）：
 *     j = unsp_jit_create();
 *     unsp_jit_set_hooks(j, pre, post, ctx);   // pre/post = 解释器循环里的那两个钩子
 *     n = unsp_jit_run(j, cpu, budget);        // 执行 n 条（可能小于 budget）
 *     ... 剩下的 budget-n 条自己用解释器跑 ...
 *
 * 契约：JIT 与解释器**逐字节等价** —— 每条指令前后调用同样的宿主钩子、
 * 周期计数一致、PC/栈/中断记账一致。细节见 unsp_jit.c 顶部的注释。
 */
#ifndef UNSP_JIT_H
#define UNSP_JIT_H

#include <stdint.h>
#include "unsp.h"

/* 建/毁一个引擎（内部有 8 MB 可执行代码缓存 + 64K 入口表）*/
void *unsp_jit_create(void);
void  unsp_jit_destroy(void *j);

/* 每指令钩子：pre 在指令之前（宿主 IO 轮询），post 在指令之后
 * （外设时钟 / 音频节拍 / 指令计数）。都可以是 NULL。ctx 原样传给钩子。 */
void  unsp_jit_set_hooks(void *j, void (*pre)(void *ctx), void (*post)(void *ctx), void *ctx);

/* 丢掉所有已翻译的块（换固件 / 换 ROM / 改 ld_sets_flags 之后必须调用）*/
void  unsp_jit_reset(void *j);

/* 从 cpu->r[7] 开始执行，最多 budget 条指令，返回真正执行的条数。
 * 返回 0 = 这个引擎不可用（32 位主机 / 已停用），调用方整片走解释器。 */
uint32_t unsp_jit_run(void *j, unsp_t *cpu, uint32_t budget);

/* 只跑“一个块”（或一条解释指令），返回执行条数。
 * 差分验证用：跑一个块 → 把状态倒回去用解释器跑同样的条数 → 逐字节比对。 */
uint32_t unsp_jit_run_one(void *j, unsp_t *cpu, uint32_t budget);

/* 诊断：已翻译的块数 / 代码缓存用量（字节）/ 缓存满清空的次数 */
void unsp_jit_stats(void *j, uint32_t *blocks, uint32_t *bytes, uint32_t *flushes);

#endif /* UNSP_JIT_H */
