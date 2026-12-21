// A terminal that followed the stream at another size shows the keeper's grid again after a repaint (grid_capture.h),
// for seeded output: the same rows and wrapped lines, cursor and pen, and the same screen after more output.
#include "grid_capture.h"
#include <assert.h>
#include <stdint.h>
#include <stdlib.h>

typedef struct { GhosttyTerminal grid; GhosttyFormatter fmt; } Screen;
static uint64_t state;
static uint8_t left[1 << 18], right[1 << 18];

static unsigned pick(unsigned n) {
    state ^= state << 13, state ^= state >> 7, state ^= state << 17;
    return (unsigned)(state >> 11) % n;
}

static Screen screen(int cols, int rows) {
    Screen s;
    GhosttyFormatterFormat vt = GHOSTTY_FORMATTER_FORMAT_VT;
    assert(!ghostty_terminal_new(NULL, &s.grid, (uint16_t)cols, (uint16_t)rows));
    assert(!ghostty_formatter_terminal_new(NULL, &s.fmt, s.grid));
    assert(!ghostty_formatter_set(s.fmt, GHOSTTY_FORMATTER_OPT_EMIT, &vt));
    return s;
}

// One write of a program: text, colours, cursor moves, erases, scrolling, regions and modes.
static int token(char *out, int cols, int rows, bool wide) {
    static const char *const fixed[] = {"\r\n", "\r\n", "\n", "\x1b[K", "\x1b[1K", "\x1b[J", "\x1b[L", "\x1b[M", "\x1b[2P", "\x1b[3X",
        "\x1b[2@", "\x1b[S", "\x1b[T", "\x1b[0m", "\x1b[1;31m", "\x1b[44m", "\x1b[7m", "\x1b(0qxq", "\x1b(B", "\x1b[r", "\x1b[?6h", "\x1b[?6l",
        "\x1b[?7l", "\x1b[?7h", "\x1b[4h", "\x1b[4l", "\x1b[?69h", "\x1b[?69l", "\x1b]8;id=a;http://a.b\x1b\\link\x1b]8;;\x1b\\",
        "\x1b]8;id=c;http://c.d\x1b\\", "\x1b]8;;\x1b\\", "e\xcc\x81", "   ", "\x1bM",
        "\x1b[?2027h", "\x1b[?2027l", "\x1b[?2026h", "\x1b[?2026l"};
    static const char *const characters[] = {"\xe7\x95\x8c", "\xf0\x9f\x91\x8d\xf0\x9f\x8f\xbd", "\xe2\x9d\xa4\xef\xb8\x8f"};
    if (wide && !pick(12)) return sprintf(out, "%s", characters[pick(3)]);
    unsigned kind = pick(10);
    if (kind < 4) {
        int n = 1 + (int)pick(kind == 0 ? (unsigned)cols * 2 : 8);
        for (int i = 0; i < n; i++) out[i] = pick(6) ? (char)('a' + pick(26)) : ' ';
        return n;
    }
    if (kind < 6) return sprintf(out, "\x1b[%u;%uH", 1 + pick((unsigned)rows), 1 + pick((unsigned)cols));
    if (kind == 6 && !pick(4)) return sprintf(out, "\x1b[%u;%ur", 1 + pick(3), 4 + pick((unsigned)rows - 3));
    if (kind == 7 && !pick(4)) return sprintf(out, "\x1b[?69h\x1b[%u;%us", 1 + pick(4), 6 + pick((unsigned)cols - 5));
    return sprintf(out, "%s", fixed[pick(sizeof(fixed) / sizeof(fixed[0]))]);
}

static void feed(Screen *a, Screen *b, int count, int cols, int rows, bool wide) {
    char text[512];
    while (count--) {
        int n = token(text, cols, rows, wide);
        ghostty_terminal_vt_write(a->grid, (uint8_t *)text, (size_t)n);
        ghostty_terminal_vt_write(b->grid, (uint8_t *)text, (size_t)n);
    }
}

static bool remnant(Screen *s, int x, int y) {
    GhosttyGridRef ref;
    GhosttyCell cell;
    GhosttyCellWide wide;
    bool text, styled;
    assert(active_cell(s->grid, x, y, &ref) && !ghostty_grid_ref_cell(&ref, &cell));
    assert(!ghostty_cell_get(cell, GHOSTTY_CELL_DATA_WIDE, &wide) && !ghostty_cell_get(cell, GHOSTTY_CELL_DATA_HAS_TEXT, &text));
    assert(!ghostty_cell_get(cell, GHOSTTY_CELL_DATA_HAS_STYLING, &styled));
    return wide == GHOSTTY_CELL_WIDE_SPACER_HEAD || (wide == GHOSTTY_CELL_WIDE_NARROW && !text && styled);
}

// What each cell shows, with `wraps` whether the next row continues this one, and at the end the state the next
// output meets. An erased cell and a space look the same. What a wide
// character leaves when it did not fit or was cut in half is blank too, and left out in both terminals.
static int format(Screen *s, Screen *other, uint8_t *out, bool wraps) {
    // An explicit reset to the default character set is formatted, so later output checks the sets instead.
    const GhosttyFormatterExtras state_extras = GHOSTTY_FORMATTER_EXTRAS_ALL &
        ~(GHOSTTY_FORMATTER_EXTRA_PALETTE | GHOSTTY_FORMATTER_EXTRA_TABSTOPS | GHOSTTY_FORMATTER_EXTRA_CHARSETS |
          GHOSTTY_FORMATTER_EXTRA_MODES);
    Repaint text = {.buf = out, .cap = sizeof(left)};
    uint16_t cols, rows;
    assert(!ghostty_terminal_get(s->grid, GHOSTTY_TERMINAL_DATA_COLS, &cols));
    assert(!ghostty_terminal_get(s->grid, GHOSTTY_TERMINAL_DATA_ROWS, &rows));
    for (int y = 0; y < rows; y++) {
        for (int x = 0; x < cols; x++) {
            GhosttyRow row;
            GhosttyCellWide wide;
            int start = text.used;
            cell_has_text(s->grid, x, y, &wide, &row);
            if (!remnant(s, x, y) && !remnant(other, x, y))
                repaint_cells(&text, s->grid, s->fmt, x, y, x + (wide == GHOSTTY_CELL_WIDE_WIDE), y, GHOSTTY_FORMATTER_EXTRAS_NONE);
            if (text.used == start || (text.used == start + 1 && out[start] == ' ')) text.used = start, repaint_put(&text, "_", 1);
            if (wide == GHOSTTY_CELL_WIDE_WIDE) x++;
        }
        repaint_put(&text, wraps && y + 1 < rows && row_continues(s->grid, y, cols) ? "+\n" : "|\n", 2);
    }
    repaint_extras(&text, s->grid, s->fmt, state_extras);
    const GhosttyMode modes[] = {GHOSTTY_MODE_INSERT, GHOSTTY_MODE_ORIGIN, GHOSTTY_MODE_WRAPAROUND,
                                 GHOSTTY_MODE_ENABLE_LEFT_AND_RIGHT_MARGIN, GHOSTTY_MODE_GRAPHEME_CLUSTER};
    for (size_t i = 0; i < sizeof(modes) / sizeof(modes[0]); i++) repaint_put(&text, grid_mode(s->grid, modes[i]) ? "h" : "l", 1);
    assert(!text.full);
    ghostty_formatter_set(s->fmt, GHOSTTY_FORMATTER_OPT_SELECTION, NULL);
    return text.used;
}

static void show(const char *name, const uint8_t *text, int n) {
    fprintf(stderr, "%s ", name);
    for (int i = 0; i < n; i++) fprintf(stderr, text[i] < 32 || text[i] > 126 ? "\\x%02x" : "%c", text[i]);
    fputc('\n', stderr);
}

static bool same(Screen *a, Screen *b, bool wraps, const char *when, unsigned seed) {
    int n = format(a, b, left, wraps), m = format(b, a, right, wraps);
    if (n == m && !memcmp(left, right, (size_t)n)) return true;
    fprintf(stderr, "repaint: seed %u differs %s\n", seed, when);
    show("  grid  ", left, n);
    show("  viewer", right, m);
    return false;
}

// Two states no program leaves on purpose, which a terminal cannot be brought to by drawing: a pending wrap behind an
// erased cell or away from the edge, and a skin tone with an accent of its own, which joins the emoji to its left.
static bool unusual(Screen *s, int cols, int rows) {
    uint16_t x, y;
    bool pending;
    GhosttyRow row;
    GhosttyCellWide wide;
    assert(!ghostty_terminal_get(s->grid, GHOSTTY_TERMINAL_DATA_CURSOR_X, &x));
    assert(!ghostty_terminal_get(s->grid, GHOSTTY_TERMINAL_DATA_CURSOR_Y, &y));
    assert(!ghostty_terminal_get(s->grid, GHOSTTY_TERMINAL_DATA_CURSOR_PENDING_WRAP, &pending));
    for (int i = 0; i < cols * rows; i++) {
        GhosttyGridRef ref;
        GhosttyCell cell;
        uint32_t first;
        bool two;
        if (cell_cluster(s->grid, i % cols, i / cols, &two) && active_cell(s->grid, i % cols, i / cols, &ref) &&
            !ghostty_grid_ref_cell(&ref, &cell) && !ghostty_cell_get(cell, GHOSTTY_CELL_DATA_CODEPOINT, &first) &&
            first >= 0x1f3fb && first <= 0x1f3ff) return true;
    }
    return pending && (!cell_has_text(s->grid, x, y, &wide, &row) ||
                       (x + 1 < cols && !grid_mode(s->grid, GHOSTTY_MODE_ENABLE_LEFT_AND_RIGHT_MARGIN)));
}

static size_t history(Screen *s) {
    size_t rows;
    assert(!ghostty_terminal_get(s->grid, GHOSTTY_TERMINAL_DATA_SCROLLBACK_ROWS, &rows));
    return rows;
}

int main(int argc, char **argv) {
    unsigned seeds = argc > 1 ? (unsigned)atoi(argv[1]) : 1000, failed = 0;
    static uint8_t bytes[1 << 16];
    for (unsigned seed = 1; seed <= seeds && failed < 5; seed++) {
        state = seed * 0x9e3779b97f4a7c15ull;
        int cols = 10 + (int)pick(12), rows = 6 + (int)pick(6);
        Screen grid = screen(cols, rows), viewer = screen(cols, rows);
        if (pick(2)) {
            ghostty_terminal_vt_write(grid.grid, (const uint8_t *)"\x1b[?1049h", 8);
            ghostty_terminal_vt_write(viewer.grid, (const uint8_t *)"\x1b[?1049h", 8);
        }
        feed(&grid, &viewer, 20 + (int)pick(20), cols, rows, true);
        // The viewer's terminal is narrower and shorter for a while.
        assert(!ghostty_terminal_resize(viewer.grid, (uint16_t)(cols - 2), (uint16_t)(rows - 1), 8, 16));
        feed(&grid, &viewer, 10, cols, rows, true);
        assert(!ghostty_terminal_resize(viewer.grid, (uint16_t)cols, (uint16_t)rows, 8, 16));
        // Text the terminal protects from erasing must go too.
        static const char guarded[] = "\x1b" "7\x1bVleft\x1bW\x1b" "8";
        if (pick(2)) ghostty_terminal_vt_write(viewer.grid, (const uint8_t *)guarded, sizeof(guarded) - 1);
        bool compare = !unusual(&grid, cols, rows);
        // A character just printed, which the program may repeat after the repaint.
        bool repeats = pick(2), wraps = pick(4);
        if (repeats) ghostty_terminal_vt_write(grid.grid, (const uint8_t *)"k", 1);
        if (repeats) ghostty_terminal_vt_write(viewer.grid, (const uint8_t *)"k", 1);
        int n = repaint_grid(grid.grid, grid.fmt, bytes, sizeof(bytes), wraps);
        assert(n > 0);
        size_t before = history(&viewer);
        ghostty_terminal_vt_write(viewer.grid, bytes, (size_t)n);
        bool ok = !compare || same(&grid, &viewer, wraps, "after the repaint", seed);
        if (ok && history(&viewer) != before) ok = false, fprintf(stderr, "repaint: seed %u scrolled the viewer\n", seed);
        if (ok && compare) {
            if (repeats && !grid_mode(grid.grid, GHOSTTY_MODE_ENABLE_LEFT_AND_RIGHT_MARGIN)) {
                ghostty_terminal_vt_write(grid.grid, (const uint8_t *)"\x1b[3b", 4);
                ghostty_terminal_vt_write(viewer.grid, (const uint8_t *)"\x1b[3b", 4);
            }
            feed(&grid, &viewer, 15, cols, rows, true);
            ok = same(&grid, &viewer, false, "after more output", seed);
        }
        if (!ok) show("  repaint", bytes, n), failed++;
        ghostty_formatter_free(grid.fmt), ghostty_formatter_free(viewer.fmt);
        ghostty_terminal_free(grid.grid), ghostty_terminal_free(viewer.grid);
    }
    return failed != 0;
}
