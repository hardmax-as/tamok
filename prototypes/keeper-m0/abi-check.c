// Two deterministic checks against the same ABI and send path as both keepers.
#include "io.h"
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <ghostty/vt.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

int main(void) {
    GhosttyTerminal term;
    assert(!ghostty_terminal_new(NULL, &term, 120, 40));
    const uint8_t first[] = "\033]2;owned-title\a", next[] = "\033]2;replacement\a";
    ghostty_terminal_vt_write(term, first, sizeof(first) - 1);
    GhosttyString borrowed;
    assert(!ghostty_terminal_get(term, GHOSTTY_TERMINAL_DATA_TITLE, &borrowed));
    uint8_t copy[64];
    assert(borrowed.len == strlen("owned-title") && borrowed.len < sizeof(copy));
    size_t length = borrowed.len;
    memcpy(copy, borrowed.ptr, length);
    ghostty_terminal_vt_write(term, next, sizeof(next) - 1);
    ghostty_terminal_free(term);
    assert(!memcmp(copy, "owned-title", length));

    int pair[2], budget = 16384;
    assert(!socketpair(AF_UNIX, SOCK_STREAM, 0, pair));
    assert(!setsockopt(pair[0], SOL_SOCKET, SO_SNDBUF, &budget, sizeof(budget)));
    assert(!fcntl(pair[0], F_SETFL, O_NONBLOCK));
    const uint8_t byte = 68;
    size_t accepted = 0;
    while (send_bytes(pair[0], &byte, 1)) assert(++accepted < 262144);
    assert(accepted > 0 && (errno == EAGAIN || errno == EWOULDBLOCK));
    close(pair[0]);
    uint8_t buf[4096];
    size_t drained = 0;
    ssize_t n;
    while ((n = read(pair[1], buf, sizeof(buf))) > 0) drained += n;
    close(pair[1]);
    assert(n == 0 && drained == accepted);
    printf("copied title survives mutation and free; %zu one-byte writes, next rejected\n", accepted);
    return 0;
}
