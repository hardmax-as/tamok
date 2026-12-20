#include "history.h"
#include "io.h"

static GhosttyFormatter plain;
static GhosttyTrackedGridRef top;
static bool enabled;
static HistoryRow accept_row;
static size_t primary_rows;
static void (*pending_reflow)(size_t);

bool history_start(GhosttyTerminal grid, HistoryRow receive) {
    accept_row = receive;
    GhosttyPoint first = {.tag = GHOSTTY_POINT_TAG_ACTIVE};
    enabled = ghostty_formatter_terminal_new(NULL, &plain, grid) == GHOSTTY_SUCCESS &&
              ghostty_terminal_grid_ref_track(grid, first, &top) == GHOSTTY_SUCCESS;
    return enabled;
}

static bool capture_row(GhosttyTerminal grid, uint16_t width, uint32_t y, bool reflow) {
    GhosttyPoint p = {.tag = GHOSTTY_POINT_TAG_HISTORY, .value.coordinate = {.y = y}};
    GhosttySelection row = {0};
    if (ghostty_terminal_grid_ref(grid, p, &row.start)) return false;
    p.value.coordinate.x = width - 1;
    if (ghostty_terminal_grid_ref(grid, p, &row.end) ||
        ghostty_formatter_set(plain, GHOSTTY_FORMATTER_OPT_SELECTION, &row)) return false;
    uint8_t bytes[HISTORY_CHUNK];
    size_t n;
    GhosttyResult result = ghostty_formatter_format_buf(plain, bytes, sizeof(bytes) - 1, &n);
    if (result == GHOSTTY_OUT_OF_SPACE) {
        // Leave the selection pinned for a second pass directly into the ring.
        bool accepted = accept_row(NULL, n, reflow);
        return ghostty_formatter_set(plain, GHOSTTY_FORMATTER_OPT_SELECTION, NULL) == GHOSTTY_SUCCESS && accepted;
    }
    if (ghostty_formatter_set(plain, GHOSTTY_FORMATTER_OPT_SELECTION, NULL)) return false;
    // A single unrepresentable row must never turn off retention for future output.
    static const uint8_t omitted[] = "[row exceeds history limits]\n";
    if (result != GHOSTTY_SUCCESS || n >= sizeof(bytes))
        return accept_row(omitted, sizeof(omitted) - 1, reflow);
    // Ghostty supplies UTF-8. Reject a whole row containing an embedded C0,
    // DEL or UTF-8-encoded C1, preserving cluster and record boundaries.
    for (size_t i = 0; i < n; i++)
        if (bytes[i] < 32 || bytes[i] == 127 ||
            (bytes[i] == 0xc2 && i + 1 < n && (bytes[i + 1] & 0xe0) == 0x80))
            return accept_row(omitted, sizeof(omitted) - 1, reflow);
    bytes[n] = '\n';
    return accept_row(bytes, n + 1, reflow);
}

// The inactive primary grid can also reflow while a full-screen program is
// visible. Reconcile its native suffix as soon as the primary grid returns.
static void replace_native_rows(GhosttyTerminal grid, size_t previous, void (*replace_tail)(size_t)) {
    uint16_t width;
    size_t retained;
    if (ghostty_terminal_get(grid, GHOSTTY_TERMINAL_DATA_COLS, &width) ||
        ghostty_terminal_get(grid, GHOSTTY_TERMINAL_DATA_SCROLLBACK_ROWS, &retained)) return;
    replace_tail(previous);
    for (size_t y = 0; y < retained; y++)
        if (!capture_row(grid, width, (uint32_t)y, true)) break;
    primary_rows = retained;
}

void history_feed(GhosttyTerminal grid, const uint8_t *bytes, size_t n) {
    while (enabled && n) {
        GhosttyTerminalScreen screen;
        GhosttyPoint first = {.tag = GHOSTTY_POINT_TAG_ACTIVE};
        uint16_t width;
        bool ground;
        if (ghostty_terminal_get(grid, GHOSTTY_TERMINAL_DATA_COLS, &width) ||
            ghostty_terminal_get(grid, GHOSTTY_TERMINAL_DATA_VT_GROUND, &ground) ||
            ghostty_terminal_get(grid, GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, &screen) ||
            (screen == GHOSTTY_TERMINAL_SCREEN_PRIMARY && ghostty_tracked_grid_ref_set(top, grid, first))) {
            enabled = false;
            break;
        }
        // A ground-state printable run this short can wrap at most once.
        // Step all other bytes individually, including screen switches and RIS.
        size_t step = 0;
        while (ground && step < n && step < width && bytes[step] >= 32 && bytes[step] <= 126) step++;
        if (!step) step = 1;
        ghostty_terminal_vt_write(grid, bytes, step);
        bytes += step;
        n -= step;
        if (screen != GHOSTTY_TERMINAL_SCREEN_PRIMARY) {
            if (pending_reflow && !ghostty_terminal_get(grid, GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, &screen) &&
                screen == GHOSTTY_TERMINAL_SCREEN_PRIMARY) {
                replace_native_rows(grid, primary_rows, pending_reflow);
                pending_reflow = NULL;
            }
            continue;
        }
        GhosttyPointCoordinate now;
        if (ghostty_tracked_grid_ref_point(top, GHOSTTY_POINT_TAG_SCREEN, &now) != GHOSTTY_SUCCESS) continue;
        size_t rows;
        if (ghostty_terminal_get(grid, GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, &screen) ||
            ghostty_terminal_get(grid, GHOSTTY_TERMINAL_DATA_SCROLLBACK_ROWS, &rows)) {
            enabled = false;
            break;
        }
        if (screen != GHOSTTY_TERMINAL_SCREEN_PRIMARY) continue;
        primary_rows = rows;
        if (now.y >= rows) continue;
        // One terminal action can move at most the active grid into history.
        if (rows - now.y > 64) {
            enabled = false;
            break;
        }
        for (size_t y = now.y; enabled && y < rows; y++)
            enabled = capture_row(grid, width, (uint32_t)y, false);
    }
    if (n) ghostty_terminal_vt_write(grid, bytes, n);
}

// The renderer reflows its own bounded recent history on resize. Replace
// just that suffix of the byte ring; older archived rows keep their text.
// Give the reflow enough rows for every old cell to wrap to a line before
// restoring the live limits, otherwise pruning during reflow loses rows.
GhosttyResult history_resize(GhosttyTerminal grid, int cols, int rows, void (*replace_tail)(size_t)) {
    GhosttyTerminalScreen screen;
    uint16_t old_width, old_height;
    size_t old_rows, byte_cap, line_cap;
    GhosttyTerminalMemoryUsage memory = {.size = sizeof(memory)};
    if (!enabled || !replace_tail ||
        ghostty_terminal_get(grid, GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, &screen) ||
        ghostty_terminal_get(grid, GHOSTTY_TERMINAL_DATA_ROWS, &old_height) ||
        ghostty_terminal_get(grid, GHOSTTY_TERMINAL_DATA_COLS, &old_width) ||
        (old_width == cols && old_height == rows))
        return ghostty_terminal_resize(grid, cols, rows, 8, 16);

    if (screen != GHOSTTY_TERMINAL_SCREEN_PRIMARY) {
        GhosttyResult result = ghostty_terminal_resize(grid, cols, rows, 8, 16);
        if (result == GHOSTTY_SUCCESS) pending_reflow = replace_tail;
        return result;
    }
    if (ghostty_terminal_get(grid, GHOSTTY_TERMINAL_DATA_MEMORY_USAGE, &memory) ||
        ghostty_terminal_get(grid, GHOSTTY_TERMINAL_DATA_SCROLLBACK_ROWS, &old_rows) ||
        ghostty_terminal_get(grid, GHOSTTY_TERMINAL_DATA_SCROLLBACK_MAX_BYTES, &byte_cap) ||
        ghostty_terminal_get(grid, GHOSTTY_TERMINAL_DATA_SCROLLBACK_MAX_LINES, &line_cap))
        return GHOSTTY_INVALID_VALUE;
    // Allow a partial line at each edge of a wrapped run. Only existing
    // cells can reflow; restore both caps before another PTY read.
    size_t expansion = 1 + ((size_t)old_width + cols - 1) / cols;
    size_t reflow_rows = (old_rows + old_height) * expansion;
    size_t reflow_bytes = (byte_cap + memory.primary_virtual_bytes) * expansion;
    if (ghostty_terminal_set(grid, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES, &reflow_rows)) return GHOSTTY_INVALID_VALUE;
    if (ghostty_terminal_set(grid, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &reflow_bytes)) {
        ghostty_terminal_set(grid, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES, &line_cap);
        return GHOSTTY_INVALID_VALUE;
    }
    GhosttyResult result = ghostty_terminal_resize(grid, cols, rows, 8, 16);
    if (result == GHOSTTY_SUCCESS) replace_native_rows(grid, old_rows, replace_tail);
    ghostty_terminal_set(grid, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &byte_cap);
    ghostty_terminal_set(grid, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES, &line_cap);
    return result;
}

bool stream_history_row(bool (*write_chunk)(void *, const uint8_t *, size_t), void *context) {
    GhosttyWriter writer = {.write = write_chunk, .userdata = context};
    return ghostty_formatter_format(plain, writer) == GHOSTTY_SUCCESS;
}

GhosttyFormatter history_formatter(void) { return plain; }

void history_finish(void) {
    if (top) ghostty_tracked_grid_ref_free(top);
    if (plain) ghostty_formatter_free(plain);
}
