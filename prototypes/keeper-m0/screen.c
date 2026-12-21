// Headless reference viewer. Its formatter returns plain text from the active grid.
#include <ghostty/vt.h>
#ifdef __APPLE__
#include <libproc.h>
#include <sys/resource.h>
#else
#include <stdio.h>
#include <unistd.h>
#endif
#include <stdint.h>
#include <stdlib.h>
#include <sys/stat.h>

struct screen { GhosttyTerminal vt; GhosttyFormatter fmt; };

struct screen *screen_new(unsigned cols, unsigned rows) {
    struct screen *s = calloc(1, sizeof(*s));
    if (!s || ghostty_terminal_new(NULL, &s->vt, cols, rows) ||
        ghostty_formatter_terminal_new(NULL, &s->fmt, s->vt)) abort();
    return s;
}

void screen_write(struct screen *s, const uint8_t *data, size_t n) {
    ghostty_terminal_vt_write(s->vt, data, n);
}

void screen_resize(struct screen *s, unsigned cols, unsigned rows) {
    if (ghostty_terminal_resize(s->vt, cols, rows, 8, 16)) abort();
}

int screen_text(struct screen *s, uint8_t *buf, size_t cap) {
    size_t len;
    if (ghostty_formatter_format_buf(s->fmt, buf, cap, &len)) return -1;
    return (int)len;
}

int screen_cursor(struct screen *s) {
    uint16_t x, y;
    if (ghostty_terminal_get(s->vt, GHOSTTY_TERMINAL_DATA_CURSOR_X, &x) ||
        ghostty_terminal_get(s->vt, GHOSTTY_TERMINAL_DATA_CURSOR_Y, &y)) return -1;
    return (int)y << 16 | x;
}

void screen_free(struct screen *s) {
    ghostty_formatter_free(s->fmt);
    ghostty_terminal_free(s->vt);
    free(s);
}

uint64_t footprint(int pid) {
#ifdef __APPLE__
    struct rusage_info_v2 usage;
    if (proc_pid_rusage(pid, RUSAGE_INFO_V2, (rusage_info_t *)&usage)) return 0;
    return usage.ri_phys_footprint;
#else
    char path[64];
    snprintf(path, sizeof(path), "/proc/%d/statm", pid);
    FILE *f = fopen(path, "r");
    if (!f) return 0;
    unsigned long size = 0, resident = 0;
    int matched = fscanf(f, "%lu %lu", &size, &resident);
    fclose(f);
    if (matched != 2) return 0;
    return (uint64_t)resident * (uint64_t)getpagesize();
#endif
}


// Fixture identity check against the shell's kernel cwd, without sending it a command.
int cwd_matches(int pid, const char *path) {
    struct stat expected;
    if (stat(path, &expected)) return 0;
#ifdef __APPLE__
    struct proc_vnodepathinfo info;
    if (proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, sizeof(info)) != sizeof(info))
        return 0;
    const struct vinfo_stat *cwd = &info.pvi_cdir.vip_vi.vi_stat;
    return cwd->vst_dev == (uint32_t)expected.st_dev && cwd->vst_ino == expected.st_ino;
#else
    char cwd_path[64];
    struct stat actual;
    snprintf(cwd_path, sizeof(cwd_path), "/proc/%d/cwd", pid);
    if (stat(cwd_path, &actual)) return 0;
    return actual.st_dev == expected.st_dev && actual.st_ino == expected.st_ino;
#endif
}
