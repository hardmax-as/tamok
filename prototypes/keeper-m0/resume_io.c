// Platform implementation of the resume I/O boundary. All names are relative to
// the keeper's private cwd. The directory lock lives as long as the PTY owner.
#ifdef __linux__
#define _GNU_SOURCE
#endif
#include "io.h"
#include <errno.h>
#include <fcntl.h>
#ifdef __APPLE__
#include <libproc.h>
#include <sys/proc.h>
#else
#include <sys/random.h>
#endif
#include <limits.h>
#include <signal.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

static int lease = -1, inbox = -1;
static char token_env[sizeof("OSC7577_TOKEN=") + 32];
static char pane_env[sizeof("TAMOK_KEEPER_PANE=") + PATH_MAX];
static pid_t owner;
static uint64_t birth;
static time_t gone;
static time_t inspect_after;
static bool needs_stability_check;

struct report_clock { pid_t pid; uint64_t birth; int64_t stamp; };
static struct report_clock clocks[64];

// Only the 60-second replay window needs memory. Do not evict a recent owner for a new one.
static bool timely(pid_t pid, uint64_t generation, int64_t stamp) {
    struct report_clock *free_slot = NULL;
    for (size_t i = 0; i < 64; i++) {
        struct report_clock *clock = &clocks[i];
        if (clock->pid == pid) {
            if (clock->birth == generation && stamp < clock->stamp) return false;
            free_slot = clock;
            break;
        }
        if (!free_slot && (!clock->pid || clock->stamp < resume_now() - 60)) free_slot = clock;
    }
    if (!free_slot) return false;
    *free_slot = (struct report_clock){pid, generation, stamp};
    return true;
}

int resume_open(void) {
    struct stat st;
    if (geteuid() == 0 || getuid() != geteuid()) return 0; // Elevated shells do not advertise resume.
    if (stat(".", &st) ||
        st.st_uid != geteuid() || (st.st_mode & 0777) != 0700) return -1;
    lease = open(".", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (lease < 0 || flock(lease, LOCK_EX | LOCK_NB)) return -1;
    // Do not start a second incarnation over an unresolved record.
    if (fstatat(lease, "resume.v1", &st, AT_SYMLINK_NOFOLLOW) == 0 || errno != ENOENT) return -1;
    needs_stability_check = fstatat(lease, "resume.automatic", &st, AT_SYMLINK_NOFOLLOW) == 0;
    strcpy(pane_env, "TAMOK_KEEPER_PANE=");
    if (!getcwd(pane_env + strlen(pane_env), PATH_MAX)) return -1;
    uint8_t random[16];
#ifdef __APPLE__
    arc4random_buf(random, sizeof(random));
#else
    if (getrandom(random, sizeof(random), 0) != (ssize_t)sizeof(random)) return -1;
#endif
    strcpy(token_env, "OSC7577_TOKEN=");
    char *out = token_env + strlen(token_env);
    for (size_t i = 0; i < sizeof(random); i++) snprintf(out + 2*i, 3, "%02x", random[i]);
    struct sockaddr_un addr = {.sun_family = AF_UNIX, .sun_path = "resume.sock"};
    inbox = socket(AF_UNIX, SOCK_DGRAM, 0);
    if (inbox < 0 || fcntl(inbox, F_SETFD, FD_CLOEXEC) ||
        bind(inbox, (void *)&addr, sizeof(addr))) return -1;
    if (chmod("resume.sock", 0600)) {
        unlink("resume.sock");
        return -1;
    }
    return 0;
}

char *resume_token_env(void) { return token_env[0] ? token_env : NULL; }
char *resume_pane_env(void) { return pane_env[0] ? pane_env : NULL; }
int resume_inbox(void) { return inbox; }
int64_t resume_now(void) { return (int64_t)time(NULL); }
int resume_receive(uint8_t *body, int cap) {
    // Read one extra byte in the caller to distinguish an oversized datagram.
    return (int)recv(inbox, body, (size_t)cap, MSG_DONTWAIT);
}

struct resume_proc_info {
    uid_t uid;
    uid_t ruid;
    pid_t pgrp;
    uint64_t start_sec;
    uint64_t start_usec;
    bool zombie;
};

#ifdef __APPLE__
static bool inspect(pid_t pid, struct resume_proc_info *out) {
    struct proc_bsdinfo info;
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info)) != sizeof(info)) return false;
    out->uid = info.pbi_uid;
    out->ruid = info.pbi_ruid;
    out->pgrp = (pid_t)info.pbi_pgid;
    out->start_sec = info.pbi_start_tvsec;
    out->start_usec = info.pbi_start_tvusec;
    out->zombie = info.pbi_status == SZOMB;
    return true;
}

static bool read_exe_and_cwd(pid_t pid, char *exe, char *cwd_buf, size_t cwd_cap, bool need_cwd) {
    char image[PROC_PIDPATHINFO_MAXSIZE];
    if (proc_pidpath(pid, image, sizeof(image)) <= 0 || !realpath(image, exe)) return false;
    if (!need_cwd) return true;
    struct proc_vnodepathinfo paths;
    if (proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &paths, sizeof(paths)) != sizeof(paths)) return false;
    size_t len = strnlen(paths.pvi_cdir.vip_path, cwd_cap);
    if (len >= cwd_cap) return false;
    memcpy(cwd_buf, paths.pvi_cdir.vip_path, len + 1);
    return true;
}
#else
static uint64_t linux_boot_seconds(void) {
    FILE *f = fopen("/proc/stat", "r");
    if (!f) return 0;
    char line[256];
    uint64_t btime = 0;
    while (fgets(line, sizeof(line), f)) {
        if (sscanf(line, "btime %llu", (unsigned long long *)&btime) == 1) break;
    }
    fclose(f);
    return btime;
}

bool resume_parse_linux_stat(const char *buf, char *state_out, long *pgrp_out,
                             unsigned long long *start_ticks_out) {
    const char *rparen = strrchr(buf, ')');
    if (!rparen || rparen[1] != ' ') return false;
    char state = '\0';
    long ppid = 0, pgrp = 0;
    unsigned long long start_ticks = 0;
    int matched = sscanf(rparen + 2,
                         "%c %ld %ld %*d %*d %*d %*u %*u %*u %*u %*u %*u %*u %*d %*d %*d %*d %*d %*d %llu",
                         &state, &ppid, &pgrp, &start_ticks);
    if (matched != 4) return false;
    *state_out = state;
    *pgrp_out = pgrp;
    *start_ticks_out = start_ticks;
    return true;
}

static bool inspect(pid_t pid, struct resume_proc_info *out) {
    char path[64], buf[4096];
    snprintf(path, sizeof(path), "/proc/%d/stat", pid);
    FILE *f = fopen(path, "r");
    if (!f) return false;
    size_t n = fread(buf, 1, sizeof(buf) - 1, f);
    fclose(f);
    buf[n] = '\0';
    char state = '\0';
    long pgrp = 0;
    unsigned long long start_ticks = 0;
    if (!resume_parse_linux_stat(buf, &state, &pgrp, &start_ticks)) return false;
    snprintf(path, sizeof(path), "/proc/%d/status", pid);
    f = fopen(path, "r");
    if (!f) return false;
    unsigned int ruid = 0, euid = 0;
    bool got_uid = false;
    while (fgets(buf, sizeof(buf), f)) {
        if (sscanf(buf, "Uid:\t%u\t%u", &ruid, &euid) == 2) { got_uid = true; break; }
    }
    fclose(f);
    if (!got_uid) return false;
    long ticks = sysconf(_SC_CLK_TCK);
    uint64_t btime = linux_boot_seconds();
    if (ticks <= 0 || btime == 0) return false;
    out->uid = (uid_t)euid;
    out->ruid = (uid_t)ruid;
    out->pgrp = (pid_t)pgrp;
    out->start_sec = btime + start_ticks / (uint64_t)ticks;
    out->start_usec = ((start_ticks % (uint64_t)ticks) * 1000000ULL) / (uint64_t)ticks;
    out->zombie = state == 'Z';
    return true;
}

static bool read_exe_and_cwd(pid_t pid, char *exe, char *cwd_buf, size_t cwd_cap, bool need_cwd) {
    char link_path[64], target[PATH_MAX];
    snprintf(link_path, sizeof(link_path), "/proc/%d/exe", pid);
    ssize_t n = readlink(link_path, target, sizeof(target) - 1);
    if (n <= 0 || (size_t)n >= sizeof(target)) return false;
    target[n] = '\0';
    if (!realpath(target, exe)) return false;
    if (!need_cwd) return true;
    snprintf(link_path, sizeof(link_path), "/proc/%d/cwd", pid);
    n = readlink(link_path, cwd_buf, cwd_cap - 1);
    if (n <= 0 || (size_t)n >= cwd_cap) return false;
    cwd_buf[n] = '\0';
    return true;
}
#endif

static uint64_t started(const struct resume_proc_info *info) {
    return info->start_sec * 1000000 + info->start_usec;
}

void resume_record(int master, pid_t child, pid_t pid, int64_t timestamp, const uint8_t *data, int size) {
    struct resume_proc_info info;
    if (lease < 0 || !inspect(pid, &info) || info.uid != geteuid() || info.ruid != getuid() ||
        getsid(pid) != child || tcgetpgrp(master) != info.pgrp) return;
    if (!timely(pid, started(&info), timestamp)) return;
    // Once a verified replacement is rejected, the previous command is no longer valid.
    if (size == 0) {
        if (owner == pid) { unlink("resume.v1"); owner = 0; }
        return;
    }
    char cwd[PATH_MAX], exe[PATH_MAX], detected_cwd[PATH_MAX];
    const char *requested = (const char *)data;
    const char *name = requested + strlen(requested) + 1;
    bool need_cwd = !*requested;
    if (!read_exe_and_cwd(pid, exe, detected_cwd, sizeof(detected_cwd), need_cwd)) goto rejected;
    if (need_cwd) requested = detected_cwd;
    char absolute[PATH_MAX];
    struct stat folder, binary, endpoint;
    bool matches = name[0] == '/' ? realpath(name, absolute) && !strcmp(absolute, exe)
                                  : !strcmp(name, strrchr(exe, '/') + 1);
    if (!matches || !realpath(requested, cwd) || stat(cwd, &folder) || !S_ISDIR(folder.st_mode) ||
        stat(exe, &binary) || !S_ISREG(binary.st_mode) ||
        lstat("keeper.v1", &endpoint) || !S_ISSOCK(endpoint.st_mode)) {
        goto rejected;
    }
    char meta[256];
    int n = snprintf(meta, sizeof(meta), "1 %u %d %llu %lld %llu %llu %llu %llu %llu %llu", geteuid(), pid,
                     (unsigned long long)started(&info), (long long)timestamp,
                     (unsigned long long)folder.st_dev, (unsigned long long)folder.st_ino,
                     (unsigned long long)binary.st_dev, (unsigned long long)binary.st_ino,
                     (unsigned long long)endpoint.st_dev, (unsigned long long)endpoint.st_ino);
    const char *fields[] = {meta, exe, cwd, resume_original_home()};
    char tmp[] = ".resume.XXXXXX";
    int fd = mkstemp(tmp);
    if (fd < 0) goto rejected;
    bool ok = n > 0 && (size_t)n < sizeof(meta);
    for (size_t i = 0; ok && i < sizeof(fields)/sizeof(fields[0]); i++) {
        size_t len = strlen(fields[i]) + 1;
        ok = write(fd, fields[i], len) == (ssize_t)len;
    }
    size_t args = size - (size_t)(name - (const char *)data);
    ok = ok && write(fd, name, args) == (ssize_t)args && fsync(fd) == 0;
    close(fd);
    if (ok && rename(tmp, "resume.v1") == 0) {
        owner = pid;
        birth = started(&info);
        gone = 0;
        (void)fsync(lease);
    } else {
        // A failed replacement must never resurrect an older command.
        unlink("resume.v1");
        unlink(tmp);
    }
    return;
rejected:
    if (owner == pid) { unlink("resume.v1"); owner = 0; }
}

int resume_timeout(int delay) {
    if (!owner) return delay;
    const time_t now = time(NULL);
    const int timeout = delay < 0 || delay > 1000 ? 1000 : delay;
    if (now < inspect_after) return timeout;
    inspect_after = now + 1;
    struct resume_proc_info info;
    if (inspect(owner, &info) && started(&info) == birth && !info.zombie) {
        gone = 0;
        // Re-arm an automatically restored pane only after its new owner has
        // reported independently and lived for a full minute.
        if (needs_stability_check && now >= (time_t)info.start_sec + 60) {
            int fd = open("resume.stable", O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0600);
            if (fd >= 0) { close(fd); needs_stability_check = false; }
        }
    }
    else if (!gone) gone = time(NULL);
    else if (time(NULL) - gone > 2) { unlink("resume.v1"); owner = 0; }
    return timeout;
}

void resume_close(int normal_exit) {
    if (inbox >= 0) { close(inbox); unlink("resume.sock"); }
    if (lease >= 0) {
        if (normal_exit) unlink("resume.v1");
        close(lease);
    }
}
