// Counts the allocator and mapping calls of the process it is inserted into, in a shared file that
// allocator_calls.py reads. A measuring aid: no keeper build links it.
#include <fcntl.h>
#include <malloc/malloc.h>
#include <stdint.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <unistd.h>

enum { c_malloc, c_calloc, c_realloc, c_free, c_aligned, c_bytes, c_upto256, c_upto1008, c_upto32k, c_larger, c_mmap, c_munmap, c_madvise, c_count };
static uint64_t fallback[c_count];
static uint64_t *counts = fallback;

__attribute__((constructor)) static void start(void) {
    const char *path = getenv("KEEPER_COUNT_FILE");
    if (!path) return;
    int fd = open(path, O_RDWR | O_CREAT, 0600);
    if (fd < 0 || ftruncate(fd, sizeof(fallback))) return;
    void *shared = mmap(NULL, sizeof(fallback), PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    close(fd);
    if (shared != MAP_FAILED) counts = shared;
}

static void sized(size_t n) {
    counts[c_bytes] += n;
    counts[n <= 256 ? c_upto256 : n <= 1008 ? c_upto1008 : n <= 32768 ? c_upto32k : c_larger]++;
}
static void *my_malloc(size_t n) { counts[c_malloc]++; sized(n); return malloc(n); }
static void *my_calloc(size_t a, size_t b) { counts[c_calloc]++; sized(a * b); return calloc(a, b); }
static void *my_realloc(void *p, size_t n) { counts[c_realloc]++; sized(n); return realloc(p, n); }
static void my_free(void *p) { if (p) counts[c_free]++; free(p); }
static int my_memalign(void **out, size_t a, size_t n) { counts[c_aligned]++; sized(n); return posix_memalign(out, a, n); }
static void *my_aligned(size_t a, size_t n) { counts[c_aligned]++; sized(n); return aligned_alloc(a, n); }
static void *my_zone_malloc(malloc_zone_t *z, size_t n) { counts[c_malloc]++; sized(n); return malloc_zone_malloc(z, n); }
static void *my_zone_calloc(malloc_zone_t *z, size_t a, size_t b) { counts[c_calloc]++; sized(a * b); return malloc_zone_calloc(z, a, b); }
static void *my_zone_realloc(malloc_zone_t *z, void *p, size_t n) { counts[c_realloc]++; sized(n); return malloc_zone_realloc(z, p, n); }
static void my_zone_free(malloc_zone_t *z, void *p) { if (p) counts[c_free]++; malloc_zone_free(z, p); }
static void *my_zone_memalign(malloc_zone_t *z, size_t a, size_t n) { counts[c_aligned]++; sized(n); return malloc_zone_memalign(z, a, n); }
static void *my_mmap(void *a, size_t n, int p, int f, int fd, off_t o) { counts[c_mmap]++; return mmap(a, n, p, f, fd, o); }
static int my_munmap(void *a, size_t n) { counts[c_munmap]++; return munmap(a, n); }
static int my_madvise(void *a, size_t n, int advice) { counts[c_madvise]++; return madvise(a, n, advice); }

#define INTERPOSE(new, old) __attribute__((used, section("__DATA,__interpose"))) static const struct { const void *n, *o; } interpose_##old = {(const void *)new, (const void *)old}
INTERPOSE(my_malloc, malloc);
INTERPOSE(my_calloc, calloc);
INTERPOSE(my_realloc, realloc);
INTERPOSE(my_free, free);
INTERPOSE(my_memalign, posix_memalign);
INTERPOSE(my_aligned, aligned_alloc);
INTERPOSE(my_zone_malloc, malloc_zone_malloc);
INTERPOSE(my_zone_calloc, malloc_zone_calloc);
INTERPOSE(my_zone_realloc, malloc_zone_realloc);
INTERPOSE(my_zone_free, malloc_zone_free);
INTERPOSE(my_zone_memalign, malloc_zone_memalign);
INTERPOSE(my_mmap, mmap);
INTERPOSE(my_munmap, munmap);
INTERPOSE(my_madvise, madvise);
