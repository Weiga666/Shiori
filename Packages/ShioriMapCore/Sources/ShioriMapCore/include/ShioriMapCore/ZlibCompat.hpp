#pragma once
#if __has_include(<zlib.h>)
#include <zlib.h>
#else
#include <cstddef>
#include <cstdint>

// Standard C ABI declarations for zlib (e.g. MinGW-w64 zlib1.dll when <zlib.h> is not separately installed)
using Bytef = unsigned char;
using uInt = unsigned int;
using uLong = unsigned long;
using uLongf = unsigned long;
using voidpf = void*;

struct internal_state;

typedef voidpf (*alloc_func)(voidpf opaque, uInt items, uInt size);
typedef void (*free_func)(voidpf opaque, voidpf address);

struct z_stream_s {
    const Bytef* next_in;
    uInt avail_in;
    uLong total_in;

    Bytef* next_out;
    uInt avail_out;
    uLong total_out;

    const char* msg;
    struct internal_state* state;

    alloc_func zalloc;
    free_func zfree;
    voidpf opaque;

    int data_type;
    uLong adler;
    uLong reserved;
};
using z_stream = z_stream_s;
using z_streamp = z_stream*;

#ifndef Z_NO_FLUSH
#define Z_NO_FLUSH 0
#endif
#ifndef Z_FINISH
#define Z_FINISH 4
#endif
#ifndef Z_OK
#define Z_OK 0
#endif
#ifndef Z_STREAM_END
#define Z_STREAM_END 1
#endif
#ifndef Z_DEFLATED
#define Z_DEFLATED 8
#endif
#ifndef Z_DEFAULT_COMPRESSION
#define Z_DEFAULT_COMPRESSION (-1)
#endif
#ifndef Z_DEFAULT_STRATEGY
#define Z_DEFAULT_STRATEGY 0
#endif
#ifndef MAX_WBITS
#define MAX_WBITS 15
#endif

extern "C" {
const char* zlibVersion(void);
int uncompress(Bytef* dest, uLongf* destLen, const Bytef* source, uLong sourceLen);
int inflateInit2_(z_streamp strm, int windowBits, const char* version, int stream_size);
int inflate(z_streamp strm, int flush);
int inflateEnd(z_streamp strm);
int deflateInit2_(z_streamp strm, int level, int method, int windowBits, int memLevel, int strategy,
                  const char* version, int stream_size);
int deflate(z_streamp strm, int flush);
int deflateEnd(z_streamp strm);
}

inline int inflateInit2(z_streamp strm, int windowBits) {
    return inflateInit2_(strm, windowBits, zlibVersion(), static_cast<int>(sizeof(z_stream)));
}

inline int deflateInit2(z_streamp strm, int level, int method, int windowBits, int memLevel, int strategy) {
    return deflateInit2_(strm, level, method, windowBits, memLevel, strategy, zlibVersion(),
                         static_cast<int>(sizeof(z_stream)));
}
#endif
