// Minimal native terminal relay for `rosta attach` (macOS and Linux).
// Keeps the attached client process under ~0.3 MiB physical footprint with zero idle wakeups.
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

static int signal_write_fd = -1;

static void handle_signal(int sig) {
    int saved = errno;
    uint8_t byte = (sig == SIGWINCH) ? 'W' : 'Q';
    if (signal_write_fd >= 0) {
        ssize_t unused = write(signal_write_fd, &byte, 1);
        (void)unused;
    }
    errno = saved;
}

static int64_t now_ms(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 0;
    return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static bool write_all(int fd, const uint8_t *buf, size_t len) {
    size_t offset = 0;
    int64_t deadline = now_ms() + 2000;
    while (offset < len) {
        if (now_ms() >= deadline) return false;
        ssize_t n = write(fd, buf + offset, len - offset);
        if (n > 0) {
            offset += (size_t)n;
        } else if (n < 0 && errno == EAGAIN) {
            struct pollfd p = {.fd = fd, .events = POLLOUT, .revents = 0};
            (void)poll(&p, 1, 50);
        } else if (n < 0 && errno == EINTR) {
            continue;
        } else {
            return false;
        }
    }
    return true;
}

static bool read_exact(int fd, uint8_t *buf, size_t len, int timeout_ms) {
    size_t offset = 0;
    int64_t deadline = now_ms() + timeout_ms;
    while (offset < len) {
        int64_t rem = deadline - now_ms();
        if (rem <= 0) return false;
        struct pollfd p = {.fd = fd, .events = POLLIN, .revents = 0};
        int ready = poll(&p, 1, (int)(rem > 100 ? 100 : rem));
        if (ready < 0 && errno == EINTR) continue;
        if (ready < 0) return false;
        if (ready == 0) continue;
        ssize_t n = read(fd, buf + offset, len - offset);
        if (n > 0) {
            offset += (size_t)n;
        } else if (n < 0 && (errno == EAGAIN || errno == EINTR)) {
            continue;
        } else {
            return false;
        }
    }
    return true;
}

static int open_tty(void) {
    struct stat in_st, out_st, reopened;
    if (!isatty(STDIN_FILENO) || !isatty(STDOUT_FILENO)) return -1;
    if (fstat(STDIN_FILENO, &in_st) != 0 || fstat(STDOUT_FILENO, &out_st) != 0) return -1;
    if (in_st.st_rdev != out_st.st_rdev) return -1;
    const char *path = ttyname(STDIN_FILENO);
    if (!path) return -1;
    int fd = open(path, O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW);
    if (fd < 0) return -1;
    if (fstat(fd, &reopened) != 0 || reopened.st_rdev != in_st.st_rdev) {
        close(fd);
        return -1;
    }
    pid_t fg = tcgetpgrp(fd);
    if (fg >= 0 && fg != getpgrp()) {
        close(fd);
        return -1;
    }
    return fd;
}

static bool read_dimensions(int tty, uint16_t *cols, uint16_t *rows) {
    struct winsize ws;
    if (ioctl(tty, TIOCGWINSZ, &ws) != 0 || ws.ws_col == 0 || ws.ws_row == 0) return false;
    *cols = ws.ws_col > 500 ? 500 : ws.ws_col;
    *rows = ws.ws_row > 200 ? 200 : ws.ws_row;
    return true;
}

static bool write_resize_frame(int sock, uint16_t cols, uint16_t rows) {
    if (cols > 160 || rows > 64) {
        uint8_t frame[8] = {
            1, 'Q', 0, 0,
            (uint8_t)(cols >> 8), (uint8_t)(cols & 0xFF),
            (uint8_t)(rows >> 8), (uint8_t)(rows & 0xFF),
        };
        return write_all(sock, frame, sizeof(frame));
    }
    uint8_t frame[4] = {1, 'R', (uint8_t)cols, (uint8_t)rows};
    return write_all(sock, frame, sizeof(frame));
}

typedef struct {
    const char *socket_path;
    bool has_identity;
    uint64_t dev;
    uint64_t ino;
} SocketIdentity;

static bool socket_is_current(const SocketIdentity *id) {
    if (!id->socket_path || !id->has_identity) return true;
    struct stat st;
    if (lstat(id->socket_path, &st) != 0) return false;
    return S_ISSOCK(st.st_mode) && st.st_uid == geteuid() &&
        (uint64_t)st.st_dev == id->dev && (uint64_t)st.st_ino == id->ino;
}

static int connect_socket(const char *path, SocketIdentity *id, uint16_t cols, uint16_t rows) {
    struct stat st;
    if (lstat(path, &st) != 0 || !S_ISSOCK(st.st_mode) || st.st_uid != geteuid()) return -1;
    id->socket_path = path;
    id->has_identity = true;
    id->dev = (uint64_t)st.st_dev;
    id->ino = (uint64_t)st.st_ino;

    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    size_t plen = strlen(path);
    if (plen == 0 || plen >= sizeof(addr.sun_path)) return -1;
    addr.sun_family = AF_UNIX;
#ifdef __APPLE__
    addr.sun_len = (uint8_t)sizeof(addr);
#endif
    memcpy(addr.sun_path, path, plen + 1);

    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    (void)fcntl(fd, F_SETFD, FD_CLOEXEC);
    if (connect(fd, (const struct sockaddr *)&addr, sizeof(addr)) != 0) {
        close(fd);
        return -1;
    }
    if (fcntl(fd, F_SETFL, O_NONBLOCK) != 0) {
        close(fd);
        return -1;
    }
    bool sent = false;
    if (cols > 160 || rows > 64) {
        uint8_t claim[8] = {
            1, 'N', 0, 0,
            (uint8_t)(cols >> 8), (uint8_t)(cols & 0xFF),
            (uint8_t)(rows >> 8), (uint8_t)(rows & 0xFF),
        };
        sent = write_all(fd, claim, sizeof(claim));
    } else {
        uint8_t claim[4] = {1, 'L', (uint8_t)cols, (uint8_t)rows};
        sent = write_all(fd, claim, sizeof(claim));
    }
    uint8_t receipt[4] = {0, 0, 0, 0};
    if (!sent || !read_exact(fd, receipt, sizeof(receipt), 2000)) {
        close(fd);
        return -1;
    }
    if (receipt[0] != 1 || receipt[1] != 'G' || receipt[2] != 0 || receipt[3] != 0) {
        if (receipt[0] == 1 && receipt[1] == 'B') {
            fprintf(stderr, "rosta-attach: another viewer owns keyboard or size control.\n");
        } else {
            fprintf(stderr, "rosta-attach: attach refused.\n");
        }
        close(fd);
        return -1;
    }
    return fd;
}

static bool install_signals(int pipe_fds[2]) {
    if (pipe(pipe_fds) != 0) return false;
    for (int i = 0; i < 2; i++) {
        (void)fcntl(pipe_fds[i], F_SETFD, FD_CLOEXEC);
        (void)fcntl(pipe_fds[i], F_SETFL, O_NONBLOCK);
    }
    signal_write_fd = pipe_fds[1];
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = handle_signal;
    sigemptyset(&sa.sa_mask);
    const int sigs[] = {
        SIGWINCH, SIGHUP, SIGINT, SIGQUIT, SIGTERM, SIGTSTP, SIGPIPE, SIGTTIN, SIGTTOU, SIGUSR1, SIGUSR2
    };
    for (size_t i = 0; i < sizeof(sigs) / sizeof(sigs[0]); i++) {
        (void)sigaction(sigs[i], &sa, NULL);
    }
    // Unblock any signals inherited as blocked across execv() from Swift / libdispatch.
    sigset_t empty;
    sigemptyset(&empty);
    (void)sigprocmask(SIG_SETMASK, &empty, NULL);
    return true;
}

static int run_relay(int sock, int tty, uint16_t initial_cols, uint16_t initial_rows, const SocketIdentity *id) {
    int sig_pipe[2] = {-1, -1};
    if (!install_signals(sig_pipe)) return 1;

    struct termios saved, raw;
    if (tcgetattr(tty, &saved) != 0) {
        close(sig_pipe[0]);
        close(sig_pipe[1]);
        return 1;
    }
    raw = saved;
    cfmakeraw(&raw);
    if (tcflush(tty, TCIFLUSH) != 0 || tcsetattr(tty, TCSANOW, &raw) != 0) {
        close(sig_pipe[0]);
        close(sig_pipe[1]);
        return 1;
    }

    int exit_code = 0;
    const uint8_t enter_alt[] = "\x1b[?1049h\x1b[H";
    if (!write_all(tty, enter_alt, sizeof(enter_alt) - 1)) {
        exit_code = 1;
        goto cleanup;
    }

    uint16_t cur_cols = 0, cur_rows = 0;
    if (read_dimensions(tty, &cur_cols, &cur_rows) && (cur_cols != initial_cols || cur_rows != initial_rows)) {
        if (!socket_is_current(id)) {
            fprintf(stderr, "rosta-attach: Session changed during attach.\n");
            exit_code = 1;
            goto cleanup;
        }
        if (!write_resize_frame(sock, cur_cols, cur_rows)) {
            exit_code = 1;
            goto cleanup;
        }
    }

    struct pollfd fds[3] = {
        {.fd = sig_pipe[0], .events = POLLIN, .revents = 0},
        {.fd = sock, .events = POLLIN, .revents = 0},
        {.fd = tty, .events = POLLIN, .revents = 0},
    };
    uint8_t out_buf[8192];
    uint8_t in_buf[1024];
    uint8_t frames[4096];

    while (true) {
        fds[0].revents = fds[1].revents = fds[2].revents = 0;
        int ready = poll(fds, 3, -1);
        if (ready < 0) {
            if (errno == EINTR) continue;
            exit_code = 1;
            break;
        }
        if (fds[0].revents != 0) {
            uint8_t sig_bytes[32];
            ssize_t n = read(sig_pipe[0], sig_bytes, sizeof(sig_bytes));
            bool quit = false, winch = false;
            for (ssize_t i = 0; i < n; i++) {
                if (sig_bytes[i] == 'W') winch = true;
                else quit = true;
            }
            if (quit) break;
            if (winch && read_dimensions(tty, &cur_cols, &cur_rows)) {
                if (!socket_is_current(id)) {
                    fprintf(stderr, "rosta-attach: Session changed during attach.\n");
                    exit_code = 1;
                    break;
                }
                if (!write_resize_frame(sock, cur_cols, cur_rows)) {
                    exit_code = 1;
                    break;
                }
            }
        }
        if (fds[1].revents != 0) {
            ssize_t n = read(sock, out_buf, sizeof(out_buf));
            if (n > 0) {
                if (!write_all(tty, out_buf, (size_t)n)) {
                    exit_code = 1;
                    break;
                }
            } else if (n == 0) {
                break;
            } else if (errno != EAGAIN && errno != EINTR) {
                exit_code = 1;
                break;
            }
        }
        if (fds[2].revents != 0) {
            ssize_t n = read(tty, in_buf, sizeof(in_buf));
            if (n > 0) {
                size_t send_count = 0;
                bool detach = false;
                for (ssize_t i = 0; i < n; i++) {
                    if (in_buf[i] == 0x1D) {
                        detach = true;
                        break;
                    }
                    frames[send_count * 4 + 0] = 1;
                    frames[send_count * 4 + 1] = 'I';
                    frames[send_count * 4 + 2] = in_buf[i];
                    frames[send_count * 4 + 3] = 0;
                    send_count++;
                }
                if (send_count > 0) {
                    if (!socket_is_current(id)) {
                        fprintf(stderr, "rosta-attach: Session changed during attach.\n");
                        exit_code = 1;
                        break;
                    }
                    if (!write_all(sock, frames, send_count * 4)) {
                        exit_code = 1;
                        break;
                    }
                }
                if (detach) break;
            } else if (n == 0) {
                break;
            } else if (errno != EAGAIN && errno != EINTR) {
                exit_code = 1;
                break;
            }
        }
    }

cleanup: {
    const uint8_t reset[] = "\x1b[?1000l\x1b[?1002l\x1b[?1003l\x1b[?1006l\x1b[?2004l\x1b[?25h\x1b[0m\x1b[?1049l";
    (void)write_all(tty, reset, sizeof(reset) - 1);
    (void)tcflush(tty, TCIFLUSH);
    while (tcsetattr(tty, TCSANOW, &saved) < 0 && errno == EINTR) {}
    close(sig_pipe[0]);
    close(sig_pipe[1]);
    return exit_code;
}
}

static bool parse_u64(const char *text, uint64_t *out) {
    if (!text || !*text) return false;
    char *end = NULL;
    errno = 0;
    unsigned long long value = strtoull(text, &end, 10);
    if (errno != 0 || !end || *end != '\0') return false;
    *out = (uint64_t)value;
    return true;
}

int main(int argc, char **argv) {
    int sock = -1;
    const char *connect_path = NULL;
    SocketIdentity id = {NULL, false, 0, 0};
    uint16_t initial_cols = 0, initial_rows = 0;
    bool has_dev = false, has_ino = false;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--fd") == 0 && i + 1 < argc) {
            uint64_t v = 0;
            if (!parse_u64(argv[++i], &v) || v < 3 || v > 1024) return 2;
            sock = (int)v;
        } else if (strcmp(argv[i], "--connect") == 0 && i + 1 < argc) {
            connect_path = argv[++i];
        } else if (strcmp(argv[i], "--socket") == 0 && i + 1 < argc) {
            id.socket_path = argv[++i];
        } else if (strcmp(argv[i], "--dev") == 0 && i + 1 < argc) {
            if (!parse_u64(argv[++i], &id.dev)) return 2;
            has_dev = true;
        } else if (strcmp(argv[i], "--ino") == 0 && i + 1 < argc) {
            if (!parse_u64(argv[++i], &id.ino)) return 2;
            has_ino = true;
        } else if (strcmp(argv[i], "--cols") == 0 && i + 1 < argc) {
            uint64_t v = 0;
            if (!parse_u64(argv[++i], &v) || v == 0 || v > 500) return 2;
            initial_cols = (uint16_t)v;
        } else if (strcmp(argv[i], "--rows") == 0 && i + 1 < argc) {
            uint64_t v = 0;
            if (!parse_u64(argv[++i], &v) || v == 0 || v > 200) return 2;
            initial_rows = (uint16_t)v;
        } else {
            fprintf(stderr, "usage: rosta-attach --connect <socket> | --fd <N> [--socket <path> --dev <D> --ino <I> --cols <C> --rows <R>]\n");
            return 2;
        }
    }
    if ((sock < 0 && !connect_path) || (sock >= 0 && connect_path)) return 2;
    id.has_identity = has_dev && has_ino && id.socket_path != NULL;

    int tty = open_tty();
    if (tty < 0) {
        fprintf(stderr, "rosta-attach: attach needs a foreground terminal on stdin and stdout.\n");
        if (sock >= 0) close(sock);
        return 1;
    }

    if (connect_path) {
        if (!read_dimensions(tty, &initial_cols, &initial_rows)) {
            close(tty);
            return 1;
        }
        sock = connect_socket(connect_path, &id, initial_cols, initial_rows);
        if (sock < 0) {
            close(tty);
            return 1;
        }
    } else {
        struct stat st;
        if (fstat(sock, &st) != 0 || !S_ISSOCK(st.st_mode) || fcntl(sock, F_SETFL, O_NONBLOCK) != 0) {
            close(sock);
            close(tty);
            return 1;
        }
        if (initial_cols == 0 || initial_rows == 0) {
            if (!read_dimensions(tty, &initial_cols, &initial_rows)) {
                close(sock);
                close(tty);
                return 1;
            }
        }
    }

    int code = run_relay(sock, tty, initial_cols, initial_rows, &id);
    close(sock);
    close(tty);
    return code;
}
