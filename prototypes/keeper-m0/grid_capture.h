#pragma once
#include <ghostty/vt.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>

static inline int active_grid(GhosttyTerminal grid, GhosttyFormatter fmt, uint8_t *buf, int cap, uint8_t *cols, uint8_t *rows) {
    uint16_t width, height;
    if (ghostty_terminal_get(grid, GHOSTTY_TERMINAL_DATA_COLS, &width) ||
        ghostty_terminal_get(grid, GHOSTTY_TERMINAL_DATA_ROWS, &height) ||
        !width || !height || width > 500 || height > 200) return -1;
    GhosttyPoint first = {.tag = GHOSTTY_POINT_TAG_ACTIVE};
    GhosttyPoint last = {.tag = GHOSTTY_POINT_TAG_ACTIVE,
                         .value.coordinate = {.x = width - 1, .y = height - 1}};
    GhosttySelection active = {0};
    if (ghostty_terminal_grid_ref(grid, first, &active.start) ||
        ghostty_terminal_grid_ref(grid, last, &active.end) ||
        ghostty_formatter_set(fmt, GHOSTTY_FORMATTER_OPT_SELECTION, &active)) return -1;
    size_t n;
    GhosttyResult result = ghostty_formatter_format_buf(fmt, buf, cap, &n);
    ghostty_formatter_set(fmt, GHOSTTY_FORMATTER_OPT_SELECTION, NULL);
    if (result != GHOSTTY_SUCCESS || n > (size_t)cap) return -1;
    *cols = (uint8_t)(width > 255 ? 255 : width);
    *rows = (uint8_t)(height > 255 ? 255 : height);
    return (int)n;
}

enum { REPAINT_LATER = -2 };

typedef struct { uint8_t *buf; int cap, used; bool full; } Repaint;

static void repaint_put(Repaint *out, const char *text, int n) {
    if (n < 0 || n > out->cap - out->used) { out->full = true; return; }
    memcpy(out->buf + out->used, text, (size_t)n);
    out->used += n;
}

static void repaint_csi(Repaint *out, const char *format, int a, int b) {
    char text[32];
    repaint_put(out, text, snprintf(text, sizeof(text), format, a, b));
}

static bool grid_mode(GhosttyTerminal grid, GhosttyMode mode) {
    GhosttyTerminalModeConfig config = {.mode = mode};
    return !ghostty_terminal_get(grid, GHOSTTY_TERMINAL_DATA_MODE, &config) && config.value;
}

static inline bool active_cell(GhosttyTerminal grid, int x, int y, GhosttyGridRef *ref) {
    GhosttyPoint point = {.tag = GHOSTTY_POINT_TAG_ACTIVE, .value.coordinate = {.x = (uint16_t)x, .y = (uint32_t)y}};
    return !ghostty_terminal_grid_ref(grid, point, ref);
}

// The cells from (left, first) to (right, last) as one line, with the extras after it.
static void repaint_cells(Repaint *out, GhosttyTerminal grid, GhosttyFormatter fmt, int left, int first, int right, int last,
                          GhosttyFormatterExtras extras) {
    GhosttySelection cells = {0};
    size_t n = 0;
    if (first == last && right < left) return;
    if (out->full || !active_cell(grid, left, first, &cells.start) || !active_cell(grid, right, last, &cells.end) ||
        ghostty_formatter_set(fmt, GHOSTTY_FORMATTER_OPT_EXTRAS, &extras) ||
        ghostty_formatter_set(fmt, GHOSTTY_FORMATTER_OPT_SELECTION, &cells) ||
        ghostty_formatter_format_buf(fmt, out->buf + out->used, (size_t)(out->cap - out->used), &n)) out->full = true;
    else out->used += (int)n;
}

// Only the extras. The formatter writes them after cells, so the first cell is formatted and left out.
static void repaint_extras(Repaint *out, GhosttyTerminal grid, GhosttyFormatter fmt, GhosttyFormatterExtras extras) {
    int start = out->used;
    repaint_cells(out, grid, fmt, 0, 0, 0, 0, GHOSTTY_FORMATTER_EXTRAS_NONE);
    int cell = out->used - start;
    out->used = start;
    repaint_cells(out, grid, fmt, 0, 0, 0, 0, extras);
    if (out->full) return;
    out->used -= cell;
    memmove(out->buf + start, out->buf + start + cell, (size_t)(out->used - start));
}

static inline bool cell_has_text(GhosttyTerminal grid, int x, int y, GhosttyCellWide *wide, GhosttyRow *row) {
    GhosttyGridRef ref;
    GhosttyCell cell;
    bool text = false;
    *wide = GHOSTTY_CELL_WIDE_NARROW;
    if (x < 0 || !active_cell(grid, x, y, &ref) || ghostty_grid_ref_cell(&ref, &cell) || ghostty_grid_ref_row(&ref, row) ||
        ghostty_cell_get(cell, GHOSTTY_CELL_DATA_HAS_TEXT, &text) ||
        ghostty_cell_get(cell, GHOSTTY_CELL_DATA_WIDE, wide)) return false;
    return text || *wide == GHOSTTY_CELL_WIDE_SPACER_TAIL;
}

// Whether printing row y makes the terminal continue on the next row by itself: the row is full and the next one
// starts with text. The formatter steps over a cell without text, and a step does not wrap. A spacer head ends a row
// whose next character was too wide for it, and can outlive that character.
static bool row_continues(GhosttyTerminal grid, int y, int cols) {
    GhosttyRow row, next;
    GhosttyCellWide wide, following;
    bool wrap = false, full = cell_has_text(grid, cols - 1, y, &wide, &row);
    if (ghostty_row_get(row, GHOSTTY_ROW_DATA_WRAP, &wrap) || !wrap || !cell_has_text(grid, 0, y + 1, &following, &next)) return false;
    if (wide != GHOSTTY_CELL_WIDE_SPACER_HEAD) return full;
    return following == GHOSTTY_CELL_WIDE_WIDE && cell_has_text(grid, cols - 2, y, &wide, &row);
}

// The last column to format of a row. The formatter would follow a spacer head to the character on the next row.
static int row_right(GhosttyTerminal grid, int y, int cols) {
    GhosttyRow row;
    GhosttyCellWide wide;
    cell_has_text(grid, cols - 1, y, &wide, &row);
    return cols - 1 - (wide == GHOSTTY_CELL_WIDE_SPACER_HEAD);
}

// Whether the cell holds a character of several code points, and whether it takes two columns.
static bool cell_cluster(GhosttyTerminal grid, int x, int y, bool *two) {
    GhosttyGridRef ref;
    GhosttyCell cell;
    GhosttyCellContentTag tag;
    GhosttyCellWide wide;
    if (!active_cell(grid, x, y, &ref) || ghostty_grid_ref_cell(&ref, &cell) ||
        ghostty_cell_get(cell, GHOSTTY_CELL_DATA_CONTENT_TAG, &tag) || tag != GHOSTTY_CELL_CONTENT_CODEPOINT_GRAPHEME ||
        ghostty_cell_get(cell, GHOSTTY_CELL_DATA_WIDE, &wide)) return false;
    *two = wide == GHOSTTY_CELL_WIDE_WIDE;
    return true;
}

// One line of the terminal, which can span rows. A character of several code points can take another width in the
// viewer than in the grid, so the cell after it gets a position of its own.
static void repaint_line(Repaint *out, GhosttyTerminal grid, GhosttyFormatter fmt, int first, int last, int right, int cols) {
    int x0 = 0, y0 = first;
    for (int y = first; y <= last; y++) {
        GhosttyGridRef ref;
        GhosttyRow row;
        bool clusters = false;
        if (!active_cell(grid, 0, y, &ref) || ghostty_grid_ref_row(&ref, &row) ||
            ghostty_row_get(row, GHOSTTY_ROW_DATA_GRAPHEME, &clusters) || !clusters) continue;
        for (int x = 0; x < cols; x++) {
            bool two;
            if (!cell_cluster(grid, x, y, &two)) continue;
            if (two) {
                // Drawn as one character only in the mode that joins them.
                if (y0 != y || x0 != x) {
                    // At the start of a row the terminal wraps to it, so the line stays one line.
                    if (x == 0) repaint_cells(out, grid, fmt, x0, y0, row_right(grid, y - 1, cols), y - 1, GHOSTTY_FORMATTER_EXTRAS_NONE);
                    else {
                        repaint_cells(out, grid, fmt, x0, y0, x - 1, y, GHOSTTY_FORMATTER_EXTRAS_NONE);
                        repaint_csi(out, "\x1b[%d;%dH", y + 1, x + 1);
                    }
                }
                repaint_put(out, "\x1b[?2027h", 8);
                repaint_cells(out, grid, fmt, x, y, x + 1, y, GHOSTTY_FORMATTER_EXTRAS_NONE);
                repaint_put(out, "\x1b[?2027l", 8);
            } else repaint_cells(out, grid, fmt, x0, y0, x, y, GHOSTTY_FORMATTER_EXTRAS_NONE);
            x0 = x + 1 + two, y0 = y;
            bool wraps = x0 >= cols;
            if (wraps) x0 = 0, y0 = y + 1;
            if (y0 > last || (y0 == last && x0 > right)) return;
            if (!wraps) repaint_csi(out, "\x1b[%d;%dH", y0 + 1, x0 + 1);
        }
    }
    repaint_cells(out, grid, fmt, x0, y0, right, last, GHOSTTY_FORMATTER_EXTRAS_NONE);
}

// The active cells again for a terminal that already followed the stream: it has the modes, but its cells can be
// anything. Turns off what would misplace or restyle the cells, clears, draws them, and puts back what the program
// writes its next text with. ED 0 from home leaves images and scrollback alone, which ED 2 does not everywhere.
// Every line starts at its own position, so nothing scrolls into the terminal's history. With `wraps`, when the terminal
// is as wide as the grid, a line that wrapped is drawn in one piece, so the terminal still knows it is one line.
// Mode 2027, which decides the width of joined characters, is saved and restored: a terminal can start with it on.
// The repaint is one synchronized update (mode 2026), so a terminal that reads it in pieces shows no half-drawn screen.
// Inside the program's own update it is part of that one, which only the program may end.
// Character protection (DECSCA) is not drawn. Inside an escape sequence or a character the bytes would break it in two, so the caller tries again later.
static inline int repaint_grid(GhosttyTerminal grid, GhosttyFormatter fmt, uint8_t *buf, int cap, bool wraps) {
    static const char clear[] = "\x1b[?6l\x1b[?69l\x1b[4l\x1b[?7h\x1b[?2027s\x1b[?2027l\x1b[r\x1b(B\x0f"
        "\x1b]8;;\x1b\\\x1b[1\"q\x1b[0\"q\x1b[0m\x1b[H\x1b[J";
    const GhosttyFormatterExtras pen = GHOSTTY_FORMATTER_EXTRA_STYLE | GHOSTTY_FORMATTER_EXTRA_HYPERLINK |
        GHOSTTY_FORMATTER_EXTRA_CHARSETS | GHOSTTY_FORMATTER_EXTRA_PROTECTION;
    Repaint out = {.buf = buf, .cap = cap};
    uint16_t cols, rows, x, y;
    bool ground, pending, unwrap = true;
    GhosttyFormatterExtras attach;
    GhosttyRow row;
    GhosttyCellWide wide;
    if (ghostty_terminal_get(grid, GHOSTTY_TERMINAL_DATA_VT_GROUND, &ground)) return -1;
    if (!ground) return REPAINT_LATER;
    if (ghostty_terminal_get(grid, GHOSTTY_TERMINAL_DATA_COLS, &cols) ||
        ghostty_terminal_get(grid, GHOSTTY_TERMINAL_DATA_ROWS, &rows) ||
        ghostty_terminal_get(grid, GHOSTTY_TERMINAL_DATA_CURSOR_X, &x) ||
        ghostty_terminal_get(grid, GHOSTTY_TERMINAL_DATA_CURSOR_Y, &y) ||
        ghostty_terminal_get(grid, GHOSTTY_TERMINAL_DATA_CURSOR_PENDING_WRAP, &pending) ||
        ghostty_formatter_get(fmt, GHOSTTY_FORMATTER_OPT_EXTRAS, &attach) ||
        ghostty_formatter_set(fmt, GHOSTTY_FORMATTER_OPT_UNWRAP, &unwrap)) return -1;
    bool update = !grid_mode(grid, GHOSTTY_MODE_SYNCHRONIZED_OUTPUT);
    if (update) repaint_put(&out, "\x1b[?2026h", 8);
    repaint_put(&out, clear, sizeof(clear) - 1);
    for (int first = 0, last; first < rows && !out.full; first = last + 1) {
        for (last = first; wraps && last + 1 < rows && row_continues(grid, last, cols); last++) {}
        int before = out.used;
        repaint_csi(&out, "\x1b[%d;%dH", first + 1, 1);
        int start = out.used;
        repaint_line(&out, grid, fmt, first, last, row_right(grid, last, cols), cols);
        if (out.used == start) out.used = before; // A blank line is already clear.
    }
    if (grid_mode(grid, GHOSTTY_MODE_ENABLE_LEFT_AND_RIGHT_MARGIN)) repaint_put(&out, "\x1b[?69h\x1b[s", 9);
    int region = out.used, top = 1, left = 1;
    repaint_extras(&out, grid, fmt, GHOSTTY_FORMATTER_EXTRA_SCROLLING_REGION);
    if (grid_mode(grid, GHOSTTY_MODE_ORIGIN)) {
        // Origin mode counts the cursor from the region's corner, which only the sequences above tell.
        for (int i = region; i < out.used; i++) {
            char text[24] = {0}, end;
            int a, b;
            memcpy(text, buf + i, (size_t)(out.used - i < 23 ? out.used - i : 23));
            if (sscanf(text, "\x1b[%d;%d%c", &a, &b, &end) != 3) continue;
            if (end == 'r') top = a;
            if (end == 's') left = a;
        }
        repaint_put(&out, "\x1b[?6h", 5);
    }
    // The last character printed is drawn last: behind a full row the next one then wraps, and REP repeats it.
    int at = pending ? x : x - 1;
    bool last = cell_has_text(grid, at, y, &wide, &row) &&
        (pending || (wide != GHOSTTY_CELL_WIDE_WIDE && !grid_mode(grid, GHOSTTY_MODE_ENABLE_LEFT_AND_RIGHT_MARGIN)));
    int start = last ? at - (wide == GHOSTTY_CELL_WIDE_SPACER_TAIL) : x;
    repaint_csi(&out, "\x1b[%d;%dH", y + 2 - top, start + 2 - left);
    if (last) {
        bool two = false, joined = cell_cluster(grid, start, y, &two) && two;
        if (joined) repaint_put(&out, "\x1b[?2027h", 8);
        repaint_cells(&out, grid, fmt, start, y, at, y, GHOSTTY_FORMATTER_EXTRAS_NONE);
    }
    repaint_extras(&out, grid, fmt, pen);
    repaint_put(&out, "\x1b[?2027r", 8);
    if (grid_mode(grid, GHOSTTY_MODE_INSERT)) repaint_put(&out, "\x1b[4h", 4);
    if (!grid_mode(grid, GHOSTTY_MODE_WRAPAROUND)) repaint_put(&out, "\x1b[?7l", 5);
    if (update) repaint_put(&out, "\x1b[?2026l", 8);
    ghostty_formatter_set(fmt, GHOSTTY_FORMATTER_OPT_SELECTION, NULL);
    ghostty_formatter_set(fmt, GHOSTTY_FORMATTER_OPT_UNWRAP, NULL);
    ghostty_formatter_set(fmt, GHOSTTY_FORMATTER_OPT_EXTRAS, &attach);
    return out.full ? -1 : out.used;
}

static inline unsigned grid_dimensions(GhosttyTerminal grid) {
    uint16_t cols = 0, rows = 0;
    ghostty_terminal_get(grid, GHOSTTY_TERMINAL_DATA_COLS, &cols);
    ghostty_terminal_get(grid, GHOSTTY_TERMINAL_DATA_ROWS, &rows);
    return (unsigned)cols << 16 | rows;
}
