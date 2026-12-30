/*
 * default memory allocator for libavutil
 * Copyright (c) 2002 Fabrice Bellard
 *
 * This file is part of FFmpeg.
 *
 * FFmpeg is free software; you can redistribute it and/or
 * modify it under the terms of the GNU Lesser General Public
 * License as published by the Free Software Foundation; either
 * version 2.1 of the License, or (at your option) any later version.
 *
 * FFmpeg is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
 * Lesser General Public License for more details.
 *
 * You should have received a copy of the GNU Lesser General Public
 * License along with FFmpeg; if not, write to the Free Software
 * Foundation, Inc., 51 Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA
 */

/**
 * @file
 * default memory allocator for libavutil
 */

#define _XOPEN_SOURCE 600

#include <limits.h>
#ifdef _WIN32
#include <malloc.h>
#endif
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

// EBOOT Studio uses the system aligned allocator.

#include "compat.h"
#include "intreadwrite.h"
#include "mem.h"

void *av_malloc(size_t size) {
    void *ptr = NULL;

    // Some code requires av malloc to have an alignment of 32 at least. See #20155
#ifdef _WIN32
    ptr = _aligned_malloc(size ? size : 1, 32);
#else
    if (posix_memalign(&ptr, 32, size) != 0) return NULL;
#endif
    if (!ptr && !size) {
        // Compensate for platforms that don't allow zero-size allocations (not sure if this is actually an issue)
        return av_malloc(1);
    }
    return ptr;
}

void av_free(void *ptr) {
#ifdef _WIN32
    _aligned_free(ptr);
#else
    free(ptr);
#endif
}

void av_freep(void *arg) {
    void *val;
    memcpy(&val, arg, sizeof(val));
    memset(arg, 0, sizeof(val));
    av_free(val);
}

void *av_mallocz(size_t size) {
    void *ptr = av_malloc(size);
    if (ptr)
        memset(ptr, 0, size);
    return ptr;
}
