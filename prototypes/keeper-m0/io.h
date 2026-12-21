#pragma once
#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>
typedef struct {
    uint64_t inode;
    uint64_t sequence;
    uint32_t bytes;
    int32_t pid;
} HistoryChunk;

int history_pid(void);
ptrdiff_t write_history_stdout(const uint8_t *text, size_t count);
bool history_store_open(void);
void history_store_close(void);
int history_try_write(const HistoryChunk **slots);
void history_unlock(void);
bool history_reserve(unsigned slot, uint64_t sequence);
bool history_append(unsigned slot, const uint8_t *bytes, size_t count);
const HistoryChunk *history_open_reader(int pid);
bool history_read_slot(unsigned slot, uint8_t *out, size_t count);
void history_close_reader(void);
uint8_t *reserve_history(size_t *capacity, bool (*receive)(const uint8_t *, size_t, bool), void (*replace_tail)(size_t));
uint8_t *history_pack_reserve(size_t block);
size_t history_pack(uint8_t *out, size_t room, const uint8_t *plain, size_t n);
bool history_unpack(uint8_t *plain, size_t n, const uint8_t *packed, size_t size);
void history_release(uint8_t *memory, size_t n);
void history_reuse(uint8_t *memory, size_t n);
// The most one step of a visit to the terminal's page memory asks the kernel about, and the most
// a whole visit does (blank_pages.c).
enum { blank_step_regions = 8, blank_step_pages = 16, blank_visit_regions = 1024, blank_visit_pages = 1024 };
// What one step did: the bytes that left the footprint, and the regions and pages it asked about.
typedef struct {
    size_t released;
    unsigned regions, pages;
} BlankPagesStep;
bool blank_pages_step(bool begin, BlankPagesStep *step);
bool stream_history_row(bool (*write_chunk)(void *, const uint8_t *, size_t), void *context);
int capture_history_screen(uint8_t *buf, int cap, uint8_t *columns);
// The fixture path comes from the build, the private cwd from the harness.
int start_fixture(void);
int start_shell(void);
int start_managed(const char *shell, const char *cwd);
int start_managed_command(const char *shell, const char *cwd, char *const argv[]);
void remove_managed_directory(void);
int accept_viewer(void);
int verified_host(int fd);
int verified_terminal_peer(int fd);
// Read one admission result on the returned descriptor, or refuse on failure.
int host_admission_start(int fd);
// Advice for a watch's capability line, from a child that checks the peer (peer.c).
int host_watch_start(int fd, int *child);
int host_check_answer(int answer);
void host_watch_end(int answer, int child);
int host_watch_reap(void);
int verify_peer(void);
int next_ready(const int *fds, int count);
int listener_fd(void);
int pty_fd(void);
int read_output(uint8_t *buf, int cap);
int send_bytes(int fd, const uint8_t *buf, int size);
// Nonblocking byte count, zero for retry on writability, or -1 on failure.
int write_viewer(int fd, const uint8_t *buf, int size);
// Complete formatted length, or -1 when the bounded buffer cannot hold it.
int capture_snapshot(uint8_t *bytes, int cap);
int send_snapshot(int fd);
int capture_active_grid(uint8_t *buf, int cap, uint8_t *cols, uint8_t *rows);
// The cleared and redrawn grid for a viewer that is already streaming. -2: try after more output. -1: does not fit.
// `wraps` when the viewer is known to be as wide as the grid.
int capture_repaint(uint8_t *buf, int cap, bool wraps);
unsigned grid_size(void); // columns << 16 | rows
int send_preview(int fd, const uint8_t *buf, int len, int room);
int read_frame(int fd, uint8_t *frame, int used);
int resize_grid(int cols, int rows);
int resize_grid_ext(int cols, int rows);
int send_key(uint8_t key);
void close_fd(int fd);
int finish_session(void);
int64_t monotonic_ms(void);
// The index of a ready descriptor, -2 after the timeout, -3 when a signal ended the wait, -1 on failure.
int poll_ready(const int *fds, int count, unsigned write_mask, int timeout_ms);
int nonblocking_master(void);
int write_pty(const uint8_t *bytes, int len);
int submit_text(uint8_t *bytes, int len);
void inject_display(const uint8_t *bytes, int len);

int resume_open(void);
char *resume_token_env(void);
char *resume_pane_env(void);
const char *resume_original_home(void);
int resume_inbox(void);
int64_t resume_now(void);
int resume_receive(uint8_t *body, int cap);
void resume_record(int master, int child, int pid, int64_t timestamp, const uint8_t *data, int size);
int resume_timeout(int delay);
void resume_close(int normal_exit);
int child_pid(void);
int start_resume(const char *cwd, const char *executable, char *const argv[]);

int read_payload(int fd, uint8_t *bytes, int cap);
