// Gives the terminal's blank page memory back to the system (TAM-145).
#include "io.h"
#ifdef __APPLE__
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

// libghostty-vt 1.0.2 maps its grid pages with this tag, "App-Specific Tag 1" in vmmap. It zeroes
// a page it will use again and keeps it, so a session that has printed 800 rows holds 800 KiB of
// page memory of which 370 to 720 KiB is zero bytes.
enum { page_tag = VM_MEMORY_APPLICATION_SPECIFIC_1 };

// The shortest run worth a copy. On macOS 27.2 the kernel swaps a run of three pages or more for
// the copy below, and copies one or two pages byte by byte, which leaves them resident. A run that
// is still resident after its copy raises this, so a kernel that draws the line elsewhere costs a
// wasted copy per length and nothing more.
static size_t swap_pages = 3;

// Overwrites `pages` pages of zeros at `memory` with a copy of memory that was never touched, and
// returns how many of them are no longer resident. The call writes zeros over zeros into a mapping
// that stays in place, so the memory reads the same however far a failing call got.
// mmap(MAP_FIXED) gives the same pages back, and POSIX lets it leave the range unmapped when it
// fails.
static size_t give_back(uint8_t *memory, size_t pages, size_t page) {
    char resident[blank_step_pages];
    size_t size = pages * page, gone = 0;
    void *untouched = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, VM_MAKE_TAG(page_tag), 0);
    if (untouched == MAP_FAILED) return 0;
    kern_return_t result = mach_vm_copy(mach_task_self(), (mach_vm_address_t)(uintptr_t)untouched, size,
                                        (mach_vm_address_t)(uintptr_t)memory);
    munmap(untouched, size);
    if (result != KERN_SUCCESS || mincore(memory, size, resident)) return 0;
    for (size_t i = 0; i < pages; i++) gone += !(resident[i] & MINCORE_INCORE);
    if (gone == 0) swap_pages = pages + 1;
    return gone;
}

static bool blank(const uint8_t *page, size_t size) {
    uint64_t first;
    memcpy(&first, page, sizeof(first));
    return first == 0 && memcmp(page, page + sizeof(first), size - sizeof(first)) == 0;
}

// Where the visit goes on, and what it has asked the kernel so far.
static struct {
    mach_vm_address_t at;
    size_t regions, pages;
} visit;

// One step of a visit to that memory, from the start of the address space when `begin`. It
// replaces resident pages that hold only zero bytes, where enough of them lie together, with
// untouched zero memory. A zero page reads the same before and after, so no owner of such a page
// can tell, and a page that is read or written afterwards costs memory again. The caller must be
// the only thread that writes the terminal.
//
// A step asks about at most blank_step_regions regions and blank_step_pages pages, whatever the
// address space holds, so the event loop can look for input between two steps. A visit ends at
// the end of the address space or at blank_visit_regions and blank_visit_pages. Returns whether
// the visit has more to look at, and reports what the step did when `step` is not null.
bool blank_pages_step(bool begin, BlankPagesStep *step) {
    const size_t page = (size_t)getpagesize();
    BlankPagesStep did = {0};
    bool more = true, full = false;
    if (begin) memset(&visit, 0, sizeof(visit));
    while (!full && did.regions < blank_step_regions && did.pages < blank_step_pages) {
        if (visit.regions >= blank_visit_regions || visit.pages >= blank_visit_pages) {
            more = false;
            break;
        }
        // Every step asks again where the region at its address is: the map may have changed.
        mach_vm_address_t from = visit.at;
        mach_vm_size_t size;
        vm_region_submap_short_info_data_64_t info;
        mach_msg_type_number_t count = VM_REGION_SUBMAP_SHORT_INFO_COUNT_64;
        natural_t depth = 0;
        did.regions++;
        visit.regions++;
        // The short form does not walk the pages of a region, and depth 0 stays out of the shared cache.
        if (mach_vm_region_recurse(mach_task_self(), &from, &size, &depth, (vm_region_recurse_info_t)&info, &count)) {
            more = false;
            break;
        }
        if (from > visit.at) visit.at = from;
        // Private to this process. Giving back a run in the middle of a region leaves the pieces
        // around it on one memory object, which the kernel then reports as aliased: every mapping
        // of that object is in this process. It reports memory another process can see as shared.
        bool private = info.share_mode == SM_PRIVATE || info.share_mode == SM_COW || info.share_mode == SM_PRIVATE_ALIASED;
        if (info.is_submap || info.user_tag != page_tag || !private || info.external_pager ||
            info.protection != (VM_PROT_READ | VM_PROT_WRITE)) {
            visit.at = from + size;
            continue;
        }
        size_t pages = (size_t)((from + size - visit.at) / page), taken;
        bool whole = true;
        // No more than the step and the visit have left, even at the end of a region.
        size_t allowed = blank_step_pages - did.pages;
        if (allowed > blank_visit_pages - visit.pages) allowed = blank_visit_pages - visit.pages;
        if (pages > allowed) {
            // What is left of this step is too little to hold a run worth a copy. The next step
            // starts here with all of its pages.
            if (did.pages != 0 && allowed < swap_pages && blank_visit_pages - visit.pages >= swap_pages) break;
            pages = allowed;
            whole = false;
        }
        uint8_t *memory = (uint8_t *)(uintptr_t)visit.at;
        char resident[blank_step_pages];
        taken = pages;
        if (mincore(memory, pages * page, resident) == 0) {
            size_t run = 0;
            for (size_t i = 0; i <= pages; i++) {
                // A page that is not resident is left alone: reading it would make it resident.
                if (i < pages && (resident[i] & MINCORE_INCORE) && blank(memory + i * page, page)) {
                    run++;
                    continue;
                }
                if (i == pages && run && !whole) {
                    // The run may go on past what this step may ask about. The next step starts
                    // inside it, at pages this one leaves: enough that whatever follows them, the
                    // rest of the run is long enough to give back.
                    size_t rest = run < pages ? run : swap_pages - 1;
                    bool first = rest < run && run - rest >= swap_pages;
                    if (first) did.released += give_back(memory + (i - run) * page, run - rest, page) * page;
                    if (first || run < pages) {
                        taken = pages - rest;
                        full = true;
                        break;
                    }
                }
                if (run >= swap_pages) did.released += give_back(memory + (i - run) * page, run, page) * page;
                run = 0;
            }
        }
        did.pages += (unsigned)taken;
        visit.pages += taken;
        visit.at += taken * page;
    }
    if (step) *step = did;
    return more;
}
#else
bool blank_pages_step(bool begin, BlankPagesStep *step) {
    (void)begin;
    if (step) *step = (BlankPagesStep){0};
    return false;
}
#endif
