/* See LICENSE for license details. */
#pragma once
#include <stddef.h>
#include <stdint.h>
enum { GPU_COPY_MIN = 12, GPU_SCRATCH = 0x40000, GPU_SCRATCH_PITCH = 1920 * 4, GPU_SCRATCH_ROWS = 1088, GPU_SCRATCH_BYTES = GPU_SCRATCH_PITCH * GPU_SCRATCH_ROWS };
void *gpu_open(const char *dev, size_t bytes);
void gpu_close(void);
int gpu_failed(void);
void *gpu_shared(size_t *size, int *share);
uint64_t gpu_arena(const void *p);
uint64_t gpu_screen(int buffer);
uint64_t gpu_scratch(void);
void gpu_flush(void);
void gpu_sync(void);
uint32_t gpu_mark(void);
void gpu_wait(uint32_t mark);
int gpu_done(uint32_t mark);
void gpu_fill(uint64_t va, int pitch, int rows, int x, int y, int w, int h, uint32_t v);
void gpu_copy(uint64_t s, int sp, int sx, int sy, uint64_t d, int dp, int dx, int dy, int w, int h);
