// Deliver a four-byte request in one to four writes on a private stream.
#include "../io.h"
#include <fcntl.h>
#include <sys/socket.h>
#include <unistd.h>

bool fixture_read_header(const uint8_t wire[4], unsigned split_mask, uint8_t result[4]) {
    int pair[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, pair)) return false;
    bool ok = false;
    if (fcntl(pair[0], F_SETFL, O_NONBLOCK)) goto done;
    int used = 0;
    for (int end = 1; end <= 4; end++) {
        if (end < 4 && !(split_mask & (1u << (end - 1)))) continue;
        const int count = end - used;
        if (write(pair[1], wire + used, count) != count) goto done;
        while (used < end) {
            const int next = read_frame(pair[0], result, used);
            if (next <= used || next > end) goto done;
            used = next;
        }
    }
    ok = used == 4;
done:
    close(pair[0]);
    close(pair[1]);
    return ok;
}

// A viewer may detach halfway through a valid snapshot request.
bool fixture_disconnect(void) {
    const uint8_t prefix[] = {1, 'S'};
    uint8_t frame[4] = {0, 0, 0xaa, 0xbb};
    int pair[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, pair)) return false;
    bool sent = write(pair[1], prefix, sizeof(prefix)) == sizeof(prefix);
    close(pair[1]);
    bool ok = sent && read_frame(pair[0], frame, 0) == 2 &&
              read_frame(pair[0], frame, 2) == -1 &&
              frame[0] == 1 && frame[1] == 'S' && frame[2] == 0xaa && frame[3] == 0xbb;
    close(pair[0]);
    return ok;
}
