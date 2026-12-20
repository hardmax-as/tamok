#pragma once
#include <ghostty/vt.h>

static int active_grid(GhosttyTerminal grid, GhosttyFormatter fmt, uint8_t *buf, int cap, uint8_t *cols, uint8_t *rows) {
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
