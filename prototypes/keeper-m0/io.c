#ifdef __linux__
#define _GNU_SOURCE
#endif
#include "io.h"
#include <time.h>
#include "history.h"
#include "grid_capture.h"
#include <errno.h>
#include <fcntl.h>
#include <ghostty/vt.h>
#include <limits.h>
#include <poll.h>
#include <pwd.h>
#include <signal.h>
#include <stdio.h>
#include <stddef.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>
#ifdef __linux__
#include <pty.h>
#ifndef O_NOFOLLOW_ANY
#define O_NOFOLLOW_ANY O_NOFOLLOW
#endif
#else
#include <util.h>
#endif

static bool history_alias;
enum { history_max_bytes = 64 * 1024 * 1024 };
static uint8_t *ring_memory;
static size_t ring_capacity;
static HistoryRow receive_row;
static void (*replace_history_tail)(size_t);
static int listener = -1, master = -1;
static pid_t child;
static GhosttyTerminal grid;
static GhosttyFormatter formatter;
static const char endpoint[] = "keeper.v1";
int listener_fd(void) { return listener; }
int pty_fd(void) { return master; }
void close_fd(int fd) { close(fd); }

int child_pid(void) { return child; }
static char *const *resume_args;
static char *const *managed_args;
static char home[sizeof("HOME=") - 1 + PATH_MAX] = "HOME=";
const char *resume_original_home(void) { return home + 5; }

// The host pins both file identities at review. Check again in the child and chdir
// by descriptor so renaming a worktree during launch cannot redirect the process.
static int resume_directory(const char *cwd, const char *program) {
    const char *expected = getenv("TAMOK_KEEPER_RESUME_IDENTITIES");
    if (!expected) return chdir(cwd); // Direct operator invocation.
    long long dir_dev, exe_dev;
    unsigned long long dir_ino, exe_ino;
    if (sscanf(expected, "%lld %llu %lld %llu", &dir_dev, &dir_ino, &exe_dev, &exe_ino) != 4) return -1;
    int fd = open(cwd, O_DIRECTORY | O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY);
    if (fd < 0) return -1;
    struct stat dir, exe;
    int ok = fstat(fd, &dir) == 0 && dir.st_dev == (dev_t)dir_dev && dir.st_ino == dir_ino &&
        lstat(program, &exe) == 0 && S_ISREG(exe.st_mode) && exe.st_dev == (dev_t)exe_dev && exe.st_ino == exe_ino &&
        (exe.st_mode & (S_ISUID | S_ISGID | 022)) == 0 && (exe.st_uid == geteuid() || exe.st_uid == 0) && fchdir(fd) == 0;
    close(fd);
    return ok ? 0 : -1;
}

// A host-started shell is the user's login shell (TAM-172). It gets the passwd identity, the
// per-user temporary directory, the user's own locale and ZDOTDIR, and the keeper's resume
// variables. Its login files build PATH. Nothing else from the keeper's environment passes.
static char login_user[sizeof("USER=") + 256], login_name[sizeof("LOGNAME=") + 256];
static char login_shell[sizeof("SHELL=") + PATH_MAX], login_tmp[sizeof("TMPDIR=") + PATH_MAX];
enum { login_env_cap = 48 };
static char *login_env[login_env_cap];

static bool user_setting(const char *entry) {
    return !strncmp(entry, "LANG=", 5) || !strncmp(entry, "LC_", 3) || !strncmp(entry, "ZDOTDIR=", 8) ||
           !strncmp(entry, "TAMOK_WORKTREE_PATH=", 20) || !strncmp(entry, "TAMOK_ROOT_PATH=", 16);
}

// A resumed program runs under the user's login shell too: bash or zsh from the passwd entry,
// otherwise zsh. The shell reads its login and rc files, then replaces itself with the program.
static const char *login_shell_path;

static bool copy_path(char *dst, const char *src, size_t cap) {
    size_t n = strnlen(src, cap);
    if (n >= cap) return false;
    memcpy(dst, src, n + 1);
    return true;
}

static bool prepare_login(const char *program, bool set_home) {
    struct passwd *user = getpwuid(getuid());
    char tmp[PATH_MAX];
#ifdef _CS_DARWIN_USER_TEMP_DIR
    size_t tmp_size = confstr(_CS_DARWIN_USER_TEMP_DIR, tmp, sizeof(tmp));
    bool has_tmp = tmp_size > 0 && tmp_size <= sizeof(tmp);
#else
    const char *env_tmp = getenv("TMPDIR");
    bool has_tmp = copy_path(tmp, (env_tmp && env_tmp[0] == '/') ? env_tmp : "/tmp", sizeof(tmp));
#endif
    if (!user || user->pw_dir[0] != '/' || !has_tmp ||
        (set_home && !copy_path(home + 5, user->pw_dir, PATH_MAX)) ||
        snprintf(login_user, sizeof(login_user), "USER=%s", user->pw_name) >= (int)sizeof(login_user) ||
        snprintf(login_name, sizeof(login_name), "LOGNAME=%s", user->pw_name) >= (int)sizeof(login_name) ||
        snprintf(login_shell, sizeof(login_shell), "SHELL=%s", program) >= (int)sizeof(login_shell) ||
        snprintf(login_tmp, sizeof(login_tmp), "TMPDIR=%s", tmp) >= (int)sizeof(login_tmp)) return false;
    login_shell_path = program;
    return true;
}

static const char *passwd_shell(void) {
    struct passwd *user = getpwuid(getuid());
    return user && !strcmp(user->pw_shell, "/bin/bash") ? "/bin/bash" : "/bin/zsh";
}

static const char *login_argv0(const char *shell_path) {
    return strcmp(shell_path, "/bin/zsh") == 0 ? "-zsh" : "-bash";
}

// $1 is the program path, $2 onward its original argv. exec -a keeps the recorded argv[0].
static const char resume_command[] = "p=$1; shift; exec -a \"$1\" \"$p\" \"${@:2}\"";
// $1 is the executable path, $2 onward its arguments. The login shell initializes PATH then replaces itself.
static const char managed_command[] = "exec \"$@\"";

// Called in the child after fork, once the keeper's resume variables exist.
static void fill_login_env(char *initial_home) {
    extern char **environ;
    char *fixed[] = {home, login_user, login_name, login_shell, login_tmp, "TERM=xterm-256color",
                     resume_token_env(), resume_pane_env(), initial_home};
    int n = 0;
    for (size_t i = 0; i < sizeof(fixed) / sizeof(fixed[0]); i++)
        if (fixed[i]) login_env[n++] = fixed[i];
    for (char **entry = environ; *entry && n < login_env_cap - 1; entry++)
        if (user_setting(*entry)) login_env[n++] = *entry;
    login_env[n] = NULL;
}

static int start(bool shell, const char *program, const char *cwd) {
    int exec_status[2] = {-1, -1};
    bool login = shell && cwd && !resume_args;
    char initial_home[sizeof("TAMOK_KEEPER_INITIAL_HOME=") + PATH_MAX];
    if (resume_args) {
        const char *recorded = getenv("TAMOK_KEEPER_RESUME_HOME");
        if (recorded ? !copy_path(home + 5, recorded, PATH_MAX) : !getcwd(home + 5, PATH_MAX)) return -1;
        if (!prepare_login(passwd_shell(), false)) return -1;
    } else if (login) {
        if (!prepare_login(program, true)) return -1;
    } else if (shell && !getcwd(home + sizeof("HOME=") - 1, PATH_MAX)) {
        // A disposable shell gets its own absolute HOME even after it changes directory.
        return -1;
    }
    snprintf(initial_home, sizeof(initial_home), "TAMOK_KEEPER_INITIAL_HOME=%s", home + 5);
    struct stat st;
    if (stat(".", &st) || st.st_uid != getuid() || (st.st_mode & 0777) != 0700) return -1;
    umask(077);
    struct sockaddr_un addr = {.sun_family = AF_UNIX, .sun_path = "keeper.v1"};
    listener = socket(AF_UNIX, SOCK_STREAM, 0);
    if (listener < 0) return -1;
    if (bind(listener, (void *)&addr, sizeof(addr))) {
        close(listener);
        return -1; // The existing path belongs to someone else.
    }
    if (chmod(endpoint, 0600) || listen(listener, 4)) goto failed;
    if (ghostty_terminal_new(NULL, &grid, 120, 40) ||
        ghostty_formatter_terminal_new(NULL, &formatter, grid)) goto failed;
    size_t history_bytes = 65536, history_lines = 128;
    if (ghostty_terminal_set(grid, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &history_bytes) ||
        ghostty_terminal_set(grid, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES, &history_lines)) goto failed;
    GhosttyFormatterFormat vt = GHOSTTY_FORMATTER_FORMAT_VT;
    if (ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_EMIT, &vt)) goto failed;
    GhosttyFormatterExtras extras = GHOSTTY_FORMATTER_EXTRA_CURSOR | GHOSTTY_FORMATTER_EXTRA_MODES;
    if (ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_EXTRAS, &extras)) goto failed;
    if (receive_row) {
        if (!history_start(grid, receive_row) || link(endpoint, "history.v1")) goto failed;
        history_alias = true;
    }
    struct winsize size = {.ws_row = 40, .ws_col = 120};
    if (cwd && (pipe(exec_status) || fcntl(exec_status[1], F_SETFD, FD_CLOEXEC) < 0)) goto failed;
    child = forkpty(&master, NULL, NULL, &size);
    if (child == 0) {
        close(listener);
        if (shell) {
            char *const argv[] = {"bash", "--noprofile", "--norc", "--noediting", "-i", NULL};
            char *const env[] = {home, "PATH=/bin:/usr/bin", "TERM=xterm-256color", "LC_ALL=C",
                                 "HISTFILE=/dev/null", "PS1=rosta$ ", "BASH_SILENCE_DEPRECATION_WARNING=1", resume_token_env(),
                                 resume_pane_env(), initial_home, NULL};
            if (cwd) {
                close(exec_status[0]);
                if (resume_args) {
                    if (resume_directory(cwd, program) == 0) {
                        // The keeper accepts at most 64 resume arguments (keeper.zig).
                        char *wrapped[72] = {(char *)login_argv0(login_shell_path), "-i", "-c",
                                             (char *)resume_command, (char *)login_argv0(login_shell_path),
                                             (char *)program};
                        int n = 6;
                        for (int i = 0; resume_args[i] && n < 71; i++) wrapped[n++] = resume_args[i];
                        wrapped[n] = NULL;
                        fill_login_env(initial_home);
                        execve(login_shell_path, wrapped, login_env);
                    }
                } else if (managed_args) {
                    if (chdir(cwd) == 0) {
                        // The keeper accepts at most 64 command arguments (keeper.zig).
                        char *wrapped[72] = {(char *)login_argv0(login_shell_path), "-i", "-c",
                                             (char *)managed_command, (char *)login_argv0(login_shell_path)};
                        int n = 5;
                        for (int i = 0; managed_args[i] && n < 71; i++) wrapped[n++] = managed_args[i];
                        wrapped[n] = NULL;
                        fill_login_env(initial_home);
                        execve(login_shell_path, wrapped, login_env);
                    }
                } else if (chdir(cwd) == 0) {
                    // A leading hyphen in argv[0] makes bash and zsh read their login files.
                    char *const login_argv[] = {(char *)login_argv0(program), NULL};
                    fill_login_env(initial_home);
                    execve(program, login_argv, login_env);
                }
                (void)write(exec_status[1], "F", 1);
            } else {
                execve("/bin/bash", argv, env);
            }
            _exit(127);
        }
        char *const argv[] = {"bash", "--noprofile", "--norc", FIXTURE, NULL};
        char *const env[] = {"PATH=/bin:/usr/bin", "TERM=xterm-256color", "LC_ALL=C", NULL};
        execve("/bin/bash", argv, env);
        _exit(127);
    }
    if (child < 0 || fcntl(master, F_SETFD, FD_CLOEXEC) < 0) goto failed;
    signal(SIGPIPE, SIG_IGN);
    if (cwd) {
        // EOF on the close-on-exec writer means the kernel accepted the shell executable.
        close(exec_status[1]);
        exec_status[1] = -1;
        char byte;
        ssize_t n;
        do { n = read(exec_status[0], &byte, 1); } while (n < 0 && errno == EINTR);
        if (n != 0) {
            if (resume_args && n == 1 && byte == 'F') (void)write(STDOUT_FILENO, "F", 1);
            goto failed;
        }
        close(exec_status[0]);
        (void)write(STDOUT_FILENO, "\1", 1);
        close(STDOUT_FILENO);
    }
    return 0;

failed:
    if (exec_status[0] >= 0) close(exec_status[0]);
    if (exec_status[1] >= 0) close(exec_status[1]);
    finish_session();
    return -1;
}

int start_fixture(void) { return start(false, NULL, NULL); }
int start_shell(void) { return start(true, NULL, NULL); }

int start_managed(const char *shell, const char *cwd) {
    if ((strcmp(shell, "/bin/bash") && strcmp(shell, "/bin/zsh")) || cwd[0] != '/' ||
        strnlen(cwd, PATH_MAX) == PATH_MAX) return -1;
    // launchd may terminate the host process group when it restarts the job.
    if (getpgrp() != getpid() && setsid() < 0) return -1;
    return start(true, shell, cwd);
}

int start_managed_command(const char *shell, const char *cwd, char *const argv[]) {
    if ((strcmp(shell, "/bin/bash") && strcmp(shell, "/bin/zsh")) || cwd[0] != '/' ||
        strnlen(cwd, PATH_MAX) == PATH_MAX || !argv || !argv[0] || argv[0][0] != '/') return -1;
    // launchd may terminate the host process group when it restarts the job.
    if (getpgrp() != getpid() && setsid() < 0) return -1;
    managed_args = argv;
    return start(true, shell, cwd);
}

int start_resume(const char *cwd, const char *executable, char *const argv[]) {
    if (*executable != '/' || *cwd != '/' || (getpgrp() != getpid() && setsid() < 0)) return -1;
    resume_args = argv;
    return start(true, executable, cwd);
}

// Only the host- or workspace-allocated launch form owns its session directory. Remove it only while empty.
static bool is_allocated_directory_name(const char *name) {
    if (strncmp(name, "s-", 2) == 0 && strlen(name + 2) == 24 &&
        strspn(name + 2, "0123456789abcdef") == 24) return true;
    if (strncmp(name, "r-", 2) == 0 && strlen(name + 2) == 10 &&
        strspn(name + 2, "0123456789abcdef") == 10) return true;
    return false;
}

void remove_managed_directory(void) {
    char path[PATH_MAX];
    if (!getcwd(path, sizeof(path))) return;
    const char *name = strrchr(path, '/');
    struct stat here, named;
    if (!name || !is_allocated_directory_name(++name)) return;
    if (stat(".", &here) == 0 && lstat(path, &named) == 0 && here.st_dev == named.st_dev &&
        here.st_ino == named.st_ino) rmdir(path);
}

// Keep the ring in the PTY owner's address space. Reserve once; pages become
// resident as output arrives. The session socket alias advertises H support
// to new hosts without changing the status handshake used by older hosts.
int history_pid(void) { return getpid(); }
ptrdiff_t write_history_stdout(const uint8_t *text, size_t count) { return write(1, text, count); }

uint8_t *reserve_history(size_t *capacity, HistoryRow receive, void (*replace_tail)(size_t)) {
    receive_row = receive;
    replace_history_tail = replace_tail;
    const char *value = getenv("TAMOK_KEEPER_HISTORY_BYTES");
    *capacity = history_max_bytes;
    if (value) {
        if (!*value || strspn(value, "0123456789") != strlen(value)) return NULL;
        unsigned long n = strtoul(value, NULL, 10);
        if (n < HISTORY_CHUNK || n > history_max_bytes) return NULL;
        *capacity = n;
    }
    void *memory = mmap(NULL, *capacity, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (memory == MAP_FAILED) return NULL;
    ring_capacity = *capacity;
    return ring_memory = memory;
}


int accept_viewer(void) {
    int fd = accept(listener, NULL, NULL);
    int budget = 16384;
    if (fd < 0) return -1;
#ifdef __linux__
    struct ucred cred;
    socklen_t cred_len = sizeof(cred);
    bool same_user = getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &cred, &cred_len) == 0 &&
        cred_len == sizeof(cred) && cred.pid > 0 && cred.uid == getuid();
#else
    uid_t uid;
    gid_t gid;
    bool same_user = getpeereid(fd, &uid, &gid) == 0 && uid == getuid();
#endif
    if (setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &budget, sizeof(budget)) ||
        !same_user || fcntl(fd, F_SETFL, O_NONBLOCK)) { close(fd); return -1; }
    return fd;
}

// Each fd waits for one direction. Rotate the first slot examined so a
// continuously readable PTY cannot starve a writable viewer (or vice versa).
static int poll_from(const int *fds, int count, unsigned write_mask, int timeout_ms, unsigned *first) {
    struct pollfd p[10];
    if (count < 1 || count > (int)(sizeof(p) / sizeof(p[0]))) return -1;
    for (int i = 0; i < count; i++)
        p[i] = (struct pollfd){fds[i], (write_mask & (1u << i)) ? POLLOUT : POLLIN, 0};
    int n = poll(p, count, timeout_ms);
    if (n == 0) return -2;
    // A signal ended the wait: neither a timeout nor an event.
    if (n < 0 && errno == EINTR) return -3;
    if (n > 0) for (int offset = 0; offset < count; offset++) {
        unsigned i = (*first + offset) % (unsigned)count;
        if (p[i].revents) {
            *first = i + 1;
            return (int)i;
        }
    }
    return -1;
}

int64_t monotonic_ms(void) {
    struct timespec now;
    if (clock_gettime(CLOCK_MONOTONIC, &now) != 0) return -1;
    return (int64_t)now.tv_sec * 1000 + now.tv_nsec / 1000000;
}

int poll_ready(const int *fds, int count, unsigned write_mask, int timeout_ms) {
    static unsigned first;
    return poll_from(fds, count, write_mask, timeout_ms, &first);
}

int next_ready(const int *fds, int count) {
    unsigned first = 0; // Preserve the Swift reference keeper's fixed order.
    int i;
    do { i = poll_from(fds, count, 0, -1, &first); } while (i == -2 || i == -3);
    return i;
}

int nonblocking_master(void) {
    int flags = fcntl(master, F_GETFL);
    return flags >= 0 && fcntl(master, F_SETFL, flags | O_NONBLOCK) == 0;
}

int write_pty(const uint8_t *bytes, int len) {
    ssize_t n;
    do { n = write(master, bytes, len); } while (n < 0 && errno == EINTR);
    if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) return 0;
    return (int)n;
}

// One nonblocking write for the paste and its Return. A short PTY write is never replayed.
int submit_text(uint8_t *bytes, int len) {
    GhosttyTerminalModeConfig paste = {.mode = GHOSTTY_MODE_BRACKETED_PASTE};
    if (len <= 0 || len > 1023 || ghostty_terminal_get(grid, GHOSTTY_TERMINAL_DATA_MODE, &paste)) return 0;
    uint8_t encoded[1023 + 12 + 1]; // two six-byte bracketed-paste markers and Return
    size_t size;
    if (ghostty_paste_encode((char *)bytes, len, paste.value, encoded, sizeof(encoded) - 1, &size)) return 0;
    encoded[size++] = '\r';
    int n = write_pty(encoded, (int)size);
    return n == (int)size ? 1 : n <= 0 ? 0 : -1;
}

int read_output(uint8_t *buf, int cap) {
    int n;
    do { n = (int)read(master, buf, cap); } while (n < 0 && errno == EINTR);
    if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) return -2;
    if (n > 0) history_feed(grid, buf, n);
    return n;
}

void inject_display(const uint8_t *bytes, int len) {
    if (len > 0) history_feed(grid, bytes, (size_t)len);
}

int write_viewer(int fd, const uint8_t *buf, int size) {
    ssize_t n = write(fd, buf, size);
    if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR)) return 0;
    return (int)n;
}

int send_bytes(int fd, const uint8_t *buf, int size) {
    return write_viewer(fd, buf, size) == size;
}

int capture_snapshot(uint8_t *bytes, int cap) {
    size_t n;
    if (ghostty_formatter_format_buf(formatter, bytes, cap, &n) != GHOSTTY_SUCCESS) return -1;
    return (int)n;
}

int send_snapshot(int fd) {
    uint8_t bytes[65536];
    int n = capture_snapshot(bytes, sizeof(bytes));
    return n >= 0 && send_bytes(fd, bytes, n);
}

// The keeper loop owns grid and formatter. Scope the formatter's selection to
// active cells, then release its borrowed grid references before the next PTY read.
int capture_active_grid(uint8_t *buf, int cap, uint8_t *cols, uint8_t *rows) {
    return active_grid(grid, formatter, buf, cap, cols, rows);
}

int capture_repaint(uint8_t *buf, int cap, bool wraps) { return repaint_grid(grid, formatter, buf, cap, wraps); }

unsigned grid_size(void) { return grid_dimensions(grid); }

int capture_history_screen(uint8_t *buf, int cap, uint8_t *columns) {
    GhosttyTerminalScreen screen;
    if (ghostty_terminal_get(grid, GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, &screen)) return -1;
    if (screen != GHOSTTY_TERMINAL_SCREEN_PRIMARY) return -2;
    uint8_t rows;
    return active_grid(grid, history_formatter(), buf, cap, columns, &rows);
}

int send_preview(int fd, const uint8_t *buf, int len, int room) {
    // Make room for the packet before the nonblocking send. A notifying viewer
    // also gets room for the notices that may follow it unread. A short write
    // closes with an incomplete frame.
    int budget = len + room;
    return !setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &budget, sizeof(budget)) && send_bytes(fd, buf, len);
}

static int resize_grid_bounded(int cols, int rows, int max_cols, int max_rows) {
    if (cols < 1 || rows < 1 || cols > max_cols || rows > max_rows) return 0;
    struct winsize old, size = {.ws_row = (unsigned short)rows, .ws_col = (unsigned short)cols};
    if (ioctl(master, TIOCGWINSZ, &old) || ioctl(master, TIOCSWINSZ, &size)) return 0;
    if (history_resize(grid, cols, rows, replace_history_tail)) {
        ioctl(master, TIOCSWINSZ, &old);
        return 0;
    }
    return 1;
}

int resize_grid(int cols, int rows) {
    return resize_grid_bounded(cols, rows, 160, 64);
}

int resize_grid_ext(int cols, int rows) {
    return resize_grid_bounded(cols, rows, 500, 200);
}

int send_key(uint8_t key) {
    return strchr("FDabQTS", key) && key && write(master, &key, 1) == 1;
}

int finish_session(void) {
    int exit_status = 1;
    if (master >= 0) close(master);
    if (child > 0) {
        int status;
        pid_t reaped;
        do { reaped = waitpid(child, &status, 0); } while (reaped < 0 && errno == EINTR);
        if (reaped == child) {
            if (WIFEXITED(status)) exit_status = WEXITSTATUS(status);
            else if (WIFSIGNALED(status)) exit_status = 128 + WTERMSIG(status);
        }
    }
    close(listener);
    struct stat socket_node, alias;
    if (history_alias && lstat(endpoint, &socket_node) == 0 && lstat("history.v1", &alias) == 0 &&
        socket_node.st_dev == alias.st_dev && socket_node.st_ino == alias.st_ino) unlink("history.v1");
    if (ring_memory) munmap(ring_memory, ring_capacity);
    unlink(endpoint);
    history_finish();
    if (formatter) ghostty_formatter_free(formatter);
    if (grid) ghostty_terminal_free(grid);
    return exit_status;
}
