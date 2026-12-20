// Socket plumbing for the garbage-stream tests: a private stream pair whose sending end never
// blocks, so one thread can feed the keeper's reader and drain it in turn.
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdint.h>
#include <sys/socket.h>
#include <unistd.h>

int stream_pair(int pair[2]) {
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, pair)) return -1;
    int flags = fcntl(pair[1], F_GETFL);
    if (flags < 0 || fcntl(pair[1], F_SETFL, flags | O_NONBLOCK)) {
        close(pair[0]);
        close(pair[1]);
        return -1;
    }
    return 0;
}

// What the keeper's poll loop would see: input waiting, or the peer gone.
int stream_readable(int fd) {
    struct pollfd p = {.fd = fd, .events = POLLIN};
    return poll(&p, 1, 0) == 1 && (p.revents & (POLLIN | POLLHUP)) != 0;
}

// Bytes the socket accepted now; 0 when its buffer is full, -1 on error.
long stream_send(int fd, const uint8_t *bytes, long count) {
    long n = write(fd, bytes, (size_t)count);
    if (n >= 0) return n;
    return errno == EAGAIN ? 0 : -1;
}

void stream_hangup(int fd) { shutdown(fd, SHUT_WR); }

void stream_close(int fd) { close(fd); }
