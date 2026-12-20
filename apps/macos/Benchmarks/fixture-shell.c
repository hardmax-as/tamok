// Fixture shell for the terminal benchmark. A zsh started with the harness's ZDOTDIR execs this
// program in every terminal tab of the app under test. It never reads files named by its input.
//
// Files in $TB_RUN/shells (one set per process):
//   <pid>.json   registration: pid, tty, start time (CLOCK_UPTIME_RAW nanoseconds)
//   <pid>.ctl    FIFO the harness writes commands to (one per line, see `command`)
//   <pid>.probe  arrival time of the first 'p' key (written once)
//   <pid>.keys   key log written on `dump`: byte, read time, echo-written time
//   <pid>.flood  lines written and elapsed time of the last flood or burst
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

#define MAX_KEYS 200000
#define WITNESS_ROW 3
#define WITNESS_COL 5
#define WITNESS_ROWS 3
#define WITNESS_WIDTH 24

static char dir[900];
static int pid;
static struct termios saved;
static uint64_t key_read[MAX_KEYS], key_written[MAX_KEYS];
static unsigned char key_byte[MAX_KEYS];
static int key_count;
static int idle_r = 128, idle_g = 128, idle_b = 128;
static int flood_rate;
static uint64_t flood_start, flood_next, flood_lines;
static uint32_t seed = 2463534242u;

static uint64_t now_ns(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }

static void put(const char *bytes, size_t length) {
  while (length > 0) {
    ssize_t written = write(STDOUT_FILENO, bytes, length);
    if (written < 0) {
      if (errno == EINTR) continue;
      _exit(1);
    }
    bytes += written;
    length -= (size_t)written;
  }
}

static void path_for(char *out, size_t size, const char *suffix) {
  snprintf(out, size, "%s/%d.%s", dir, pid, suffix);
}

static void write_file(const char *suffix, const char *text) {
  char path[1024], temporary[1024];
  path_for(path, sizeof path, suffix);
  snprintf(temporary, sizeof temporary, "%s.tmp", path);
  FILE *file = fopen(temporary, "w");
  if (!file) return;
  fputs(text, file);
  fclose(file);
  rename(temporary, path);
}

/// Paints the witness block in one color with full-block glyphs, then parks the cursor below it.
static void paint(int r, int g, int b) {
  char buffer[2048];
  size_t used = 0;
  for (int row = 0; row < WITNESS_ROWS; row++) {
    used += (size_t)snprintf(buffer + used, sizeof buffer - used, "\033[%d;%dH\033[38;2;%d;%d;%dm",
                             WITNESS_ROW + row, WITNESS_COL, r, g, b);
    for (int column = 0; column < WITNESS_WIDTH; column++) {
      memcpy(buffer + used, "\xE2\x96\x88", 3);  // U+2588 FULL BLOCK
      used += 3;
    }
  }
  used += (size_t)snprintf(buffer + used, sizeof buffer - used, "\033[0m\033[%d;1H",
                           WITNESS_ROW + WITNESS_ROWS + 1);
  put(buffer, used);
}

static void redraw(void) {
  char banner[128];
  int length = snprintf(banner, sizeof banner, "\033[0m\033[2J\033[Hbenchmark fixture %d", pid);
  put(banner, (size_t)length);
  paint(idle_r, idle_g, idle_b);
}

static uint32_t next_random(void) {
  seed ^= seed << 13;
  seed ^= seed >> 17;
  seed ^= seed << 5;
  return seed;
}

/// One output line of about 100 printable characters with an occasional color change.
static void emit_line(void) {
  static const char words[] = "abcdefghijklmnopqrstuvwxyz0123456789 ._-/=:";
  char line[256];
  int used = snprintf(line, sizeof line, "%08llu ", (unsigned long long)flood_lines);
  if (next_random() % 8 == 0) used += snprintf(line + used, sizeof line - (size_t)used, "\033[3%um", next_random() % 7 + 1);
  for (int i = 0; i < 92; i++) line[used++] = words[next_random() % (sizeof words - 1)];
  used += snprintf(line + used, sizeof line - (size_t)used, "\033[0m\r\n");
  put(line, (size_t)used);
  flood_lines++;
}

static void finish_flood(void) {
  char text[256];
  snprintf(text, sizeof text, "{\"lines\":%llu,\"elapsed_ns\":%llu,\"rate\":%d}\n", (unsigned long long)flood_lines,
           (unsigned long long)(now_ns() - flood_start), flood_rate);
  write_file("flood", text);
  flood_rate = 0;
  redraw();
}

static void burst(long bytes) {
  flood_lines = 0;
  flood_start = now_ns();
  long target = bytes;
  while (target > 0) {
    emit_line();
    target -= 110;
  }
  flood_rate = -1;
  finish_flood();
  // The end marker: the harness times the dump until this color reaches the screen.
  paint(230, 20, 230);
}

static void dump_keys(void) {
  char path[1024], temporary[1024];
  path_for(path, sizeof path, "keys");
  snprintf(temporary, sizeof temporary, "%s.tmp", path);
  FILE *file = fopen(temporary, "w");
  if (!file) return;
  for (int i = 0; i < key_count; i++) {
    fprintf(file, "%u,%llu,%llu\n", key_byte[i], (unsigned long long)key_read[i], (unsigned long long)key_written[i]);
  }
  fclose(file);
  rename(temporary, path);
}

static void command(char *line) {
  int r, g, b, rate;
  long bytes;
  if (sscanf(line, "paint %d %d %d", &r, &g, &b) == 3) {
    idle_r = r, idle_g = g, idle_b = b;
    paint(r, g, b);
  } else if (sscanf(line, "flood %d", &rate) == 1 && rate > 0) {
    flood_rate = rate;
    flood_lines = 0;
    flood_start = flood_next = now_ns();
  } else if (strncmp(line, "stop", 4) == 0) {
    if (flood_rate > 0) finish_flood();
  } else if (sscanf(line, "burst %ld", &bytes) == 1 && bytes > 0) {
    burst(bytes);
  } else if (strncmp(line, "dump", 4) == 0) {
    dump_keys();
  } else if (strncmp(line, "clear", 5) == 0) {
    key_count = 0;
  } else if (strncmp(line, "redraw", 6) == 0) {
    redraw();
  } else if (strncmp(line, "exit", 4) == 0) {
    tcsetattr(STDIN_FILENO, TCSANOW, &saved);
    exit(0);
  }
}

static void key(unsigned char byte, uint64_t read_at) {
  if (byte == 'a') {
    paint(230, 20, 20);
  } else if (byte == 'b') {
    paint(20, 210, 20);
  } else if (byte == 'p') {
    char path[1024];
    path_for(path, sizeof path, "probe");
    int fd = open(path, O_WRONLY | O_CREAT | O_EXCL, 0600);
    if (fd >= 0) {
      char text[64];
      int length = snprintf(text, sizeof text, "%llu\n", (unsigned long long)read_at);
      write(fd, text, (size_t)length);
      close(fd);
    }
    put("p", 1);
  } else if (byte == 3 || byte == 4) {
    return;
  } else {
    put((const char *)&byte, 1);
  }
  if (key_count < MAX_KEYS) {
    key_byte[key_count] = byte;
    key_read[key_count] = read_at;
    key_written[key_count] = now_ns();
    key_count++;
  }
}

int main(void) {
  const char *run = getenv("TB_RUN");
  if (!run || strlen(run) > 800) return 2;
  pid = getpid();
  seed ^= (uint32_t)pid;
  snprintf(dir, sizeof dir, "%s/shells", run);
  mkdir(dir, 0700);
  signal(SIGPIPE, SIG_IGN);

  char fifo[1024];
  path_for(fifo, sizeof fifo, "ctl");
  unlink(fifo);
  if (mkfifo(fifo, 0600) != 0) return 3;
  int control = open(fifo, O_RDWR | O_NONBLOCK);
  if (control < 0) return 3;

  if (tcgetattr(STDIN_FILENO, &saved) == 0) {
    struct termios raw = saved;
    cfmakeraw(&raw);
    tcsetattr(STDIN_FILENO, TCSANOW, &raw);
  }
  redraw();

  char registration[1200];
  const char *tty = ttyname(STDIN_FILENO);
  snprintf(registration, sizeof registration, "{\"pid\":%d,\"tty\":\"%s\",\"started_ns\":%llu}\n", pid,
           tty ? tty : "", (unsigned long long)now_ns());
  write_file("json", registration);

  char pending[4096];
  size_t pending_used = 0;
  for (;;) {
    int timeout = -1;
    if (flood_rate > 0) {
      uint64_t now = now_ns();
      // Round up so a wait shorter than a millisecond sleeps instead of spinning.
      timeout = flood_next > now ? (int)((flood_next - now + 999999) / 1000000) : 0;
    }
    struct pollfd fds[2] = {{STDIN_FILENO, POLLIN, 0}, {control, POLLIN, 0}};
    int ready = poll(fds, 2, timeout);
    uint64_t read_at = now_ns();
    if (ready < 0 && errno != EINTR) return 4;
    if (ready > 0 && (fds[0].revents & POLLIN)) {
      unsigned char input[256];
      ssize_t count = read(STDIN_FILENO, input, sizeof input);
      if (count <= 0) return 0;
      for (ssize_t i = 0; i < count; i++) key(input[i], read_at);
    } else if (ready > 0 && (fds[0].revents & (POLLHUP | POLLERR))) {
      return 0;
    }
    if (ready > 0 && (fds[1].revents & POLLIN)) {
      ssize_t count = read(control, pending + pending_used, sizeof pending - pending_used - 1);
      if (count > 0) {
        pending_used += (size_t)count;
        pending[pending_used] = 0;
        char *start = pending, *newline;
        while ((newline = strchr(start, '\n'))) {
          *newline = 0;
          command(start);
          start = newline + 1;
        }
        pending_used = strlen(start);
        memmove(pending, start, pending_used);
      }
    }
    if (flood_rate > 0) {
      uint64_t now = now_ns(), period = 1000000000ull / (uint64_t)flood_rate;
      // Keep the average rate. After a stall, write at most one second of catch-up lines.
      if (now > flood_next + 1000000000ull) flood_next = now - 1000000000ull;
      while (flood_next <= now && flood_rate > 0) {
        emit_line();
        flood_next += period;
      }
    }
  }
}
