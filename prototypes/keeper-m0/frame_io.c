#include "io.h"
#include <unistd.h>

int read_frame(int fd, uint8_t *frame, int used) {
    int n = (int)read(fd, frame + used, 4 - used);
    return n > 0 ? used + n : -1;
}

int read_payload(int fd, uint8_t *bytes, int cap) {
    return (int)read(fd, bytes, cap);
}
