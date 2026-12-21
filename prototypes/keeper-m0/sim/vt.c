// Two independent terminals. Only the keeper's terminal follows the production history path.
#include "../io.h"
#include "../history.h"
#include "../grid_capture.h"
#include <assert.h>
#include <stdint.h>

struct terminal { GhosttyTerminal grid; GhosttyFormatter fmt; };
static struct terminal live, reference;
static uint8_t archive[65536];
static HistoryRow receive;
static void (*replace)(size_t);

uint8_t *reserve_history(size_t *capacity, HistoryRow row, void (*tail)(size_t)) {
    *capacity = sizeof(archive);
    receive = row;
    replace = tail;
    return archive;
}

static void init(struct terminal *t) {
    assert(!ghostty_terminal_new(NULL, &t->grid, 24, 8));
    assert(!ghostty_formatter_terminal_new(NULL, &t->fmt, t->grid));
    size_t bytes = 65536, lines = 128;
    assert(!ghostty_terminal_set(t->grid, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &bytes));
    assert(!ghostty_terminal_set(t->grid, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES, &lines));
    GhosttyFormatterFormat vt = GHOSTTY_FORMATTER_FORMAT_VT;
    GhosttyFormatterExtras extras = GHOSTTY_FORMATTER_EXTRA_CURSOR | GHOSTTY_FORMATTER_EXTRA_MODES;
    assert(!ghostty_formatter_set(t->fmt, GHOSTTY_FORMATTER_OPT_EMIT, &vt));
    assert(!ghostty_formatter_set(t->fmt, GHOSTTY_FORMATTER_OPT_EXTRAS, &extras));
}

// The keeper's history tracks the first active row (history.c), and with a tracked row libghostty can give a
// resize a different grid (docs/versions/2026-12-06-libghostty-tracked-row-resize.md). The reference tracks the
// same row so that a resize gives both terminals the same screen.
static GhosttyTrackedGridRef reference_top;

void sim_grid_init(void) {
    init(&live);
    init(&reference);
    GhosttyPoint first = {.tag = GHOSTTY_POINT_TAG_ACTIVE};
    assert(!ghostty_terminal_grid_ref_track(reference.grid, first, &reference_top));
    assert(history_start(live.grid, receive));
}

void sim_grid_free(void) {
    history_finish();
    ghostty_tracked_grid_ref_free(reference_top);
    ghostty_formatter_free(live.fmt);
    ghostty_terminal_free(live.grid);
    ghostty_formatter_free(reference.fmt);
    ghostty_terminal_free(reference.grid);
}

void sim_feed(const uint8_t *bytes, int len) {
    history_feed(live.grid, bytes, len);
}

// Moves the tracked row before each step as history.c `history_feed` does: a short printable run in the ground
// state, otherwise one byte.
void sim_reference_feed(const uint8_t *bytes, int len) {
    size_t n = (size_t)len;
    while (n) {
        GhosttyTerminalScreen screen;
        GhosttyPoint first = {.tag = GHOSTTY_POINT_TAG_ACTIVE};
        uint16_t width;
        bool ground;
        assert(!ghostty_terminal_get(reference.grid, GHOSTTY_TERMINAL_DATA_COLS, &width));
        assert(!ghostty_terminal_get(reference.grid, GHOSTTY_TERMINAL_DATA_VT_GROUND, &ground));
        assert(!ghostty_terminal_get(reference.grid, GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, &screen));
        if (screen == GHOSTTY_TERMINAL_SCREEN_PRIMARY)
            assert(!ghostty_tracked_grid_ref_set(reference_top, reference.grid, first));
        size_t step = 0;
        while (ground && step < n && step < width && bytes[step] >= 32 && bytes[step] <= 126) step++;
        if (!step) step = 1;
        ghostty_terminal_vt_write(reference.grid, bytes, step);
        bytes += step;
        n -= step;
    }
}

// On the primary screen the keeper reflows with its scrollback limits lifted, so the reflow itself prunes
// nothing, and restores them before the next PTY read (history.c `history_resize`).
void sim_reference_resize(int cols, int rows) {
    GhosttyTerminalScreen screen;
    assert(!ghostty_terminal_get(reference.grid, GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, &screen));
    size_t unlimited = SIZE_MAX / 4, bytes = 65536, lines = 128;
    bool primary = screen == GHOSTTY_TERMINAL_SCREEN_PRIMARY;
    if (primary) {
        assert(!ghostty_terminal_set(reference.grid, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES, &unlimited));
        assert(!ghostty_terminal_set(reference.grid, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &unlimited));
    }
    assert(!ghostty_terminal_resize(reference.grid, cols, rows, 8, 16));
    if (primary) {
        assert(!ghostty_terminal_set(reference.grid, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &bytes));
        assert(!ghostty_terminal_set(reference.grid, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES, &lines));
    }
}

// The bounds are io.c's: it rejects them before touching the grid.
int resize_grid(int cols, int rows) {
    if (cols < 1 || rows < 1 || cols > 160 || rows > 64) return 0;
    return !history_resize(live.grid, cols, rows, replace);
}

int resize_grid_ext(int cols, int rows) {
    if (cols < 1 || rows < 1 || cols > 500 || rows > 200) return 0;
    return !history_resize(live.grid, cols, rows, replace);
}

static int snapshot(struct terminal *t, uint8_t *buf, int cap) {
    size_t len;
    return ghostty_formatter_format_buf(t->fmt, buf, cap, &len) ? -1 : (int)len;
}
int capture_snapshot(uint8_t *buf, int cap) { return snapshot(&live, buf, cap); }
int sim_reference_snapshot(uint8_t *buf, int cap) { return snapshot(&reference, buf, cap); }

int capture_active_grid(uint8_t *buf, int cap, uint8_t *cols, uint8_t *rows) {
    return active_grid(live.grid, live.fmt, buf, cap, cols, rows);
}

int capture_repaint(uint8_t *buf, int cap, bool wraps) { return repaint_grid(live.grid, live.fmt, buf, cap, wraps); }
int sim_reference_repaint(uint8_t *buf, int cap, bool wraps) { return repaint_grid(reference.grid, reference.fmt, buf, cap, wraps); }
unsigned grid_size(void) { return grid_dimensions(live.grid); }
unsigned sim_reference_size(void) { return grid_dimensions(reference.grid); }

int capture_history_screen(uint8_t *buf, int cap, uint8_t *columns) {
    uint8_t rows;
    return active_grid(live.grid, history_formatter(), buf, cap, columns, &rows);
}

int sim_reference_grid(uint8_t *buf, int cap, uint8_t *cols, uint8_t *rows) {
    return active_grid(reference.grid, reference.fmt, buf, cap, cols, rows);
}
