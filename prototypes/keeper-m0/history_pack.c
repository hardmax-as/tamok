// Packs idle blocks of the history ring with LZFSE from libcompression (TAM-145).
#include "io.h"
#include <sys/mman.h>
#include <unistd.h>

// The whole pages inside a range. A page that the range covers in part stays in use.
static void advise(uint8_t *memory, size_t n, int advice) {
    static uintptr_t page;
    if (!page) page = (uintptr_t)getpagesize();
    uintptr_t start = ((uintptr_t)memory + page - 1) & ~(page - 1);
    uintptr_t end = ((uintptr_t)memory + n) & ~(page - 1);
    if (end > start) madvise((void *)start, end - start, advice);
}

#ifdef __APPLE__
#include <compression.h>
#include <dlfcn.h>

// The library asks for 684,288 bytes to encode and 47,376 to decode on macOS 27.2.
enum { codec_room = 1 << 20 };
static uint8_t *codec_scratch;
static __typeof__(compression_encode_buffer) *encode;
static __typeof__(compression_decode_buffer) *decode;

// Loads the library and reserves address space for two blocks of the ring's own work and the
// codec's scratch. A page of that costs memory only between its first write and the next
// history_release. The keeper calls this when its first block is ready: linked, the library added
// about 10 KiB to the footprint of a fresh keeper.
uint8_t *history_pack_reserve(size_t block) {
    void *library = dlopen("/usr/lib/libcompression.dylib", RTLD_NOW | RTLD_LOCAL);
    if (!library) return NULL;
    __typeof__(compression_encode_scratch_buffer_size) *encode_room = dlsym(library, "compression_encode_scratch_buffer_size");
    __typeof__(compression_decode_scratch_buffer_size) *decode_room = dlsym(library, "compression_decode_scratch_buffer_size");
    encode = dlsym(library, "compression_encode_buffer");
    decode = dlsym(library, "compression_decode_buffer");
    // With scratch memory from the caller the library allocates nothing.
    if (!encode || !decode || !encode_room || !decode_room ||
        encode_room(COMPRESSION_LZFSE) > codec_room || decode_room(COMPRESSION_LZFSE) > codec_room) return NULL;
    uint8_t *memory = mmap(NULL, 2 * block + codec_room, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (memory == MAP_FAILED) return NULL;
    codec_scratch = memory + 2 * block;
    return memory;
}

// Gives the pages back: they leave the physical footprint and their contents are lost. The
// mapping stays. history_reuse must precede the next write, or the footprint stays too low
// (docs/versions/2026-12-06-keeper-history-compression.md).
void history_release(uint8_t *memory, size_t n) { advise(memory, n, MADV_FREE_REUSABLE); }
void history_reuse(uint8_t *memory, size_t n) { advise(memory, n, MADV_FREE_REUSE); }

// Returns zero when the packed block does not fit `room`. The block then stays plain.
size_t history_pack(uint8_t *out, size_t room, const uint8_t *plain, size_t n) {
    history_reuse(codec_scratch, codec_room);
    size_t size = encode(out, room, plain, n, codec_scratch, COMPRESSION_LZFSE);
    history_release(codec_scratch, codec_room);
    return size;
}

bool history_unpack(uint8_t *plain, size_t n, const uint8_t *packed, size_t size) {
    history_reuse(codec_scratch, codec_room);
    size_t written = decode(plain, n, packed, size, codec_scratch, COMPRESSION_LZFSE);
    history_release(codec_scratch, codec_room);
    return written == n;
}
#else
uint8_t *history_pack_reserve(size_t block) {
    (void)block;
    return NULL;
}

void history_release(uint8_t *memory, size_t n) { advise(memory, n, MADV_DONTNEED); }

void history_reuse(uint8_t *memory, size_t n) {
    (void)memory;
    (void)n;
}

size_t history_pack(uint8_t *out, size_t room, const uint8_t *plain, size_t n) {
    (void)out;
    (void)room;
    (void)plain;
    (void)n;
    return 0;
}

bool history_unpack(uint8_t *plain, size_t n, const uint8_t *packed, size_t size) {
    (void)plain;
    (void)n;
    (void)packed;
    (void)size;
    return false;
}
#endif
