// The terminal must read the same whether or not its blank pages are given back. One run feeds a
// seeded stream of rows, styles, screen switches, scroll regions and resizes, and prints a hash of
// the terminal's full VT dump after each batch. build.sh compares a run that keeps every page with
// a run that gives the blank ones back after each batch. A third run, `bounds`, has no terminal: it
// checks that a visit takes bounded steps through a fragmented and sparse address space.
#include "io.h"
#include <assert.h>
#include <ghostty/vt.h>
#include <libproc.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <unistd.h>

// The most resident blank page memory a visit may leave behind: runs of one or two pages.
enum { LEFT_LIMIT = 320 * 1024 };

static unsigned seed;
static unsigned next(void) {
    seed = seed * 1103515245 + 12345;
    return seed >> 16;
}

static long long footprint(void) {
    struct rusage_info_v2 usage;
    assert(!proc_pid_rusage(getpid(), RUSAGE_INFO_V2, (rusage_info_t *)&usage));
    return (long long)usage.ri_phys_footprint;
}

// One step, as the keeper takes it between two looks for input. It stays within its limits.
static bool step(bool begin, BlankPagesStep *sum) {
    BlankPagesStep did;
    bool more = blank_pages_step(begin, &did);
    assert(did.regions <= blank_step_regions && did.pages <= blank_step_pages);
    sum->released += did.released;
    sum->regions += did.regions;
    sum->pages += did.pages;
    return more;
}

// The resident bytes of the terminal's page memory that hold only zeros, whatever the kernel says
// about how the regions are shared.
static size_t blank_resident(void) {
    const size_t page = (size_t)getpagesize();
    size_t bytes = 0;
    for (mach_vm_address_t at = 0;;) {
        mach_vm_size_t size;
        vm_region_submap_short_info_data_64_t info;
        mach_msg_type_number_t count = VM_REGION_SUBMAP_SHORT_INFO_COUNT_64;
        natural_t depth = 0;
        if (mach_vm_region_recurse(mach_task_self(), &at, &size, &depth, (vm_region_recurse_info_t)&info, &count)) break;
        if (!info.is_submap && info.user_tag == VM_MEMORY_APPLICATION_SPECIFIC_1 && info.protection == (VM_PROT_READ | VM_PROT_WRITE)) {
            for (mach_vm_size_t done = 0; done < size; done += page) {
                const uint8_t *memory = (const uint8_t *)(uintptr_t)(at + done);
                char resident;
                if (mincore(memory, page, &resident) || !(resident & MINCORE_INCORE)) continue;
                size_t i = 0;
                while (i < page && memory[i] == 0) i++;
                bytes += i == page ? page : 0;
            }
        }
        at += size;
    }
    return bytes;
}

// A whole visit. Returns the bytes that left the footprint.
static size_t visit(void) {
    BlankPagesStep sum = {0};
    for (bool begin = true; step(begin, &sum); begin = false) {}
    assert(sum.regions <= blank_visit_regions && sum.pages <= blank_visit_pages);
    return sum.released;
}

// More regions, and then more reserved memory, than one visit asks about. Every step and each
// visit as a whole must stay within their limits, so a key never waits for more than one step.
static int bounds(void) {
    const size_t page = (size_t)getpagesize();
    const int tag = VM_MAKE_TAG(VM_MEMORY_APPLICATION_SPECIFIC_1);
    // Fragmented: 1,500 regions of four zeroed pages, each kept apart from the next by a page
    // that cannot be written. A visit asks about them until its pages or its regions run out, and
    // gives back the blank pages it reached. The next visit passes the pieces that are gone at the
    // cost of a region each, and reaches further.
    enum { pieces = 1500, piece = 5 };
    uint8_t *area = mmap(NULL, pieces * piece * page, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, tag, 0);
    assert(area != MAP_FAILED);
    for (size_t i = 0; i < pieces; i++) {
        memset(area + i * piece * page, 0, 4 * page);
        assert(!mprotect(area + (i * piece + 4) * page, page, PROT_NONE));
    }
    for (int round = 0; round < 2; round++) {
        BlankPagesStep sum = {0};
        size_t steps = 1;
        for (bool begin = true; step(begin, &sum); begin = false) steps++;
        assert(sum.regions == blank_visit_regions || sum.pages == blank_visit_pages);
        assert(sum.regions <= blank_visit_regions && sum.pages <= blank_visit_pages && steps <= sum.regions + 1);
        assert(sum.released >= 64 * page);
    }
    assert(!munmap(area, pieces * piece * page));
    // Sparse: 64 MiB that was never touched. A visit asks about its pages a step's worth at a
    // time and stops at its own limit, far from the end.
    const size_t reserved = 64 << 20;
    uint8_t *sparse = mmap(NULL, reserved, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, tag, 0);
    assert(sparse != MAP_FAILED);
    sparse[0] = 1;
    BlankPagesStep sum = {0};
    size_t steps = 1;
    for (bool begin = true; step(begin, &sum); begin = false) steps++;
    assert(sum.pages == blank_visit_pages && sum.released == 0 && steps >= blank_visit_pages / blank_step_pages);
    return 0;
}

static void feed(GhosttyTerminal terminal, int rows, bool plain) {
    static int number;
    char row[700];
    for (int i = 0; i < rows; i++) {
        int n = snprintf(row, sizeof(row), "row %d \x1b[%u;3%um", number++, next() % 2, next() % 8);
        int width = (int)(next() % (plain ? 60 : 260));
        for (int k = 0; k < width; k++) row[n++] = "abcdefghijklmnopqrstuvwxyz    .,/-_\xc3\xa6"[next() % 37];
        n += snprintf(row + n, sizeof(row) - (size_t)n, "\x1b[0m\r\n");
        unsigned action = plain ? 99 : next() % 300;
        if (action == 0) n += snprintf(row + n, sizeof(row) - (size_t)n, "\x1b[?1049h\x1b[2Jfull screen\x1b[5;5Hprogram");
        if (action == 1) n += snprintf(row + n, sizeof(row) - (size_t)n, "\x1b[?1049l");
        if (action == 2) n += snprintf(row + n, sizeof(row) - (size_t)n, "\x1b[2J\x1b[H");
        if (action == 3) n += snprintf(row + n, sizeof(row) - (size_t)n, "\x1b[10;20r\x1b[15;1H");
        if (action == 4) n += snprintf(row + n, sizeof(row) - (size_t)n, "\x1b[r");
        if (action == 5) n += snprintf(row + n, sizeof(row) - (size_t)n, "\x1b[3J");
        ghostty_terminal_vt_write(terminal, (const uint8_t *)row, (size_t)n);
        if (action == 6) assert(!ghostty_terminal_resize(terminal, (uint16_t)(40 + next() % 120), (uint16_t)(10 + next() % 54), 8, 16));
    }
}

static uint64_t dump(GhosttyFormatter formatter, uint8_t *buffer, size_t room) {
    size_t n = 0;
    assert(!ghostty_formatter_format_buf(formatter, buffer, room, &n));
    uint64_t hash = 1469598103934665603ull;
    for (size_t i = 0; i < n; i++) hash = (hash ^ buffer[i]) * 1099511628211ull;
    return hash ^ n;
}

int main(int argc, char **argv) {
    assert(argc == 3);
    if (!strcmp(argv[1], "bounds")) return bounds();
    bool release = !strcmp(argv[1], "release");
    seed = (unsigned)atoi(argv[2]);
    // The keeper's limits (io.c).
    size_t bytes = 65536, lines = 128, room = 8 << 20;
    uint8_t *buffer = mmap(NULL, room, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    GhosttyTerminal terminal;
    GhosttyFormatter formatter;
    GhosttyFormatterFormat vt = GHOSTTY_FORMATTER_FORMAT_VT;
    GhosttyFormatterExtras extras = GHOSTTY_FORMATTER_EXTRA_CURSOR | GHOSTTY_FORMATTER_EXTRA_MODES;
    assert(buffer != MAP_FAILED && !ghostty_terminal_new(NULL, &terminal, 120, 40) &&
           !ghostty_formatter_terminal_new(NULL, &formatter, terminal) &&
           !ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &bytes) &&
           !ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES, &lines) &&
           !ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_EMIT, &vt) &&
           !ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_EXTRAS, &extras));
    uint64_t all = 0;
    size_t given_back = 0;
    for (int batch = 0; batch < 60; batch++) {
        feed(terminal, 1 + (int)(next() % 150), false);
        uint64_t before = dump(formatter, buffer, room);
        all = all * 31 + before;
        if (!release) continue;
        given_back += visit();
        // Nothing was read or written in between, so nothing is left to give back.
        assert(visit() == 0);
        assert(dump(formatter, buffer, room) == before);
    }
    // Back on the primary screen with no scroll region, rows scroll through the pages again.
    static const uint8_t primary[] = "\x1b[?1049l\x1b[r";
    ghostty_terminal_vt_write(terminal, primary, sizeof(primary) - 1);
    feed(terminal, 1000, true);
    if (release) {
        // The footprint falls by what was given back, to the byte.
        long long held = footprint();
        size_t last = visit();
        assert(given_back >= 512 * 1024 && held - footprint() == (long long)last);
    }
    all = all * 31 + dump(formatter, buffer, room);
    // Rows scroll through every page many times, with a visit every 97 rows. A visit cuts runs out
    // of the middle of regions, and the pieces around them must still be visited later: what a
    // visit leaves behind is runs too short to give back.
    size_t left = 0;
    for (int turn = 0; turn < 60; turn++) {
        feed(terminal, 97, true);
        if (!release) continue;
        (void)visit();
        size_t now = blank_resident();
        if (now > left) left = now;
    }
    if (getenv("BLANK_PAGES_REPORT")) fprintf(stderr, "most blank resident memory after a visit: %zuK\n", left / 1024);
    assert(left <= LEFT_LIMIT);
    all = all * 31 + dump(formatter, buffer, room);
    feed(terminal, 200, false);
    all = all * 31 + dump(formatter, buffer, room);
    printf("%016llx\n", (unsigned long long)all);
    return 0;
}
