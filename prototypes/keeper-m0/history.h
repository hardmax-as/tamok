#pragma once
#include <ghostty/vt.h>

enum { HISTORY_CHUNK = 32768, HISTORY_SLOTS = 8 };
typedef bool (*HistoryRow)(const uint8_t *, size_t, bool);
bool history_start(GhosttyTerminal grid, HistoryRow receive);
void history_feed(GhosttyTerminal grid, const uint8_t *bytes, size_t n);
GhosttyFormatter history_formatter(void);
GhosttyResult history_resize(GhosttyTerminal grid, int cols, int rows, void (*replace_tail)(size_t));
void history_finish(void);
