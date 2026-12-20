// Platform v1 store. Eight reusable plain append files. The directory xattr
// publishes file identities, chunk age, owner and committed prefix together.
#include "history.h"
#include "io.h"
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef __APPLE__
#include <sys/acl.h>
#endif
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/xattr.h>
#include <unistd.h>

#ifdef __APPLE__
#define ATTR "org.tamok.keeper.history.v1"
#define ROOT_FLAGS (O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
#else
#define ATTR "user.org.tamok.keeper.history.v1"
#ifndef O_NOFOLLOW_ANY
#define O_NOFOLLOW_ANY O_NOFOLLOW
#endif
#define ROOT_FLAGS (O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
#endif

typedef HistoryChunk Chunk;

typedef struct {
    uint64_t directory;
    Chunk slots[HISTORY_SLOTS];
} Index;

_Static_assert(sizeof(Chunk) == 24 && sizeof(Index) == 200, "v1 history index layout");

static const char *root_path;
static int root = -1;
static dev_t root_device;
static int files[HISTORY_SLOTS];
static int opened;
static Index index_data;

static void filename(int i, char name[32]) {
    snprintf(name, 32, "tamok-history-v1-%d", i);
}

static bool private_node(const struct stat *st, mode_t mode) {
    return st->st_uid == geteuid() && (st->st_mode & (S_IFMT | 07777)) == mode;
}

// ACL entries can grant access even when the POSIX mode is 0700/0600.
static bool no_acl(int fd) {
#ifdef __APPLE__
    acl_t acl = acl_get_fd(fd);
    if (!acl) return errno == ENOENT;
    acl_free(acl);
    return false;
#else
    if (fgetxattr(fd, "system.posix_acl_access", NULL, 0) >= 0) return false;
    return errno == ENODATA || errno == ENOTSUP || errno == EOPNOTSUPP;
#endif
}

static bool fd_matches_path(int fd, const char *expected) {
    char physical[PATH_MAX];
#ifdef __APPLE__
    return fcntl(fd, F_GETPATH, physical) == 0 && strcmp(expected, physical) == 0;
#else
    char link_path[64];
    snprintf(link_path, sizeof(link_path), "/proc/self/fd/%d", fd);
    ssize_t n = readlink(link_path, physical, sizeof(physical) - 1);
    if (n <= 0 || (size_t)n >= sizeof(physical)) return false;
    physical[n] = '\0';
    return strcmp(expected, physical) == 0;
#endif
}

static bool valid_root(void) {
    struct stat st;
    struct stat named;
    int check = open(root_path, ROOT_FLAGS);
    if (check < 0) return false;
    bool found = fstat(check, &named) == 0;
    close(check);
    return found && fstat(root, &st) == 0 && private_node(&st, S_IFDIR | 0700) && no_acl(root) &&
           fd_matches_path(root, root_path) &&
           st.st_ino == index_data.directory && st.st_ino == named.st_ino && st.st_dev == named.st_dev;
}

// Startup, readback and cleanup may wait briefly. PTY output only tries once.
static bool lock_root(void) {
    for (int attempt = 0; attempt < 100; attempt++) {
        if (flock(root, LOCK_EX | LOCK_NB) == 0) return true;
        if (errno != EWOULDBLOCK && errno != EINTR) return false;
        usleep(1000);
    }
    return false;
}

static bool load_index(void) {
#ifdef __APPLE__
    ssize_t n = fgetxattr(root, ATTR, &index_data, sizeof(index_data), 0, 0);
#else
    ssize_t n = fgetxattr(root, ATTR, &index_data, sizeof(index_data));
#endif
    if (n >= 0 && n != (ssize_t)sizeof(index_data)) errno = EINVAL;
    return n == (ssize_t)sizeof(index_data);
}

static bool save_index(void) {
#ifdef __APPLE__
    return fsetxattr(root, ATTR, &index_data, sizeof(index_data), 0, XATTR_REPLACE) == 0;
#else
    return fsetxattr(root, ATTR, &index_data, sizeof(index_data), XATTR_REPLACE) == 0;
#endif
}

static bool valid_slot(int i) {
    struct stat fd, path;
    char name[32];
    filename(i, name);
    const Chunk *c = &index_data.slots[i];
    return fstat(files[i], &fd) == 0 && private_node(&fd, S_IFREG | 0600) &&
           no_acl(files[i]) && fd.st_dev == root_device && fd.st_nlink == 1 &&
           fd.st_ino == c->inode && fd.st_size <= HISTORY_CHUNK &&
           c->bytes <= fd.st_size && (c->pid || !c->bytes) && c->pid >= 0 && (c->pid != 0) == (c->sequence != 0) &&
           fstatat(root, name, &path, AT_SYMLINK_NOFOLLOW) == 0 &&
           path.st_dev == fd.st_dev && path.st_ino == fd.st_ino;
}

static bool validated_index(void) {
    if (!load_index() || !valid_root()) return false;
    for (int i = 0; i < HISTORY_SLOTS; i++)
        if (!valid_slot(i)) return false;
    return true;
}

static bool empty_root(void) {
    int copy = openat(root, ".", ROOT_FLAGS);
    if (copy < 0) return false;
    DIR *dir = fdopendir(copy);
    if (!dir) { close(copy); return false; }
    bool empty = true;
    errno = 0;
    struct dirent *e;
    while ((e = readdir(dir))) {
        if (strcmp(e->d_name, ".") && strcmp(e->d_name, "..")) { empty = false; break; }
    }
    empty = empty && errno == 0;
    closedir(dir);
    return empty;
}

static void close_store(void) {
    while (opened) close(files[--opened]);
    if (root >= 0) close(root);
    root = -1;
}

// Returns with the directory lock held. Opening an existing store never
// creates missing names. All subsequent mutations target validated open fds.
static bool open_store(bool writer) {
    root_path = getenv("TAMOK_KEEPER_HISTORY_ROOT");
    if (!root_path || root_path[0] != '/') return false;
    root = open(root_path, ROOT_FLAGS);
    if (root < 0) return false;
    struct stat st;
    if (!lock_root() || fstat(root, &st)) goto fail;
    root_device = st.st_dev;
    bool fresh = !load_index();
    if (fresh) {
#ifdef __APPLE__
        if (errno != ENOATTR || !writer) goto fail;
#else
        if (errno != ENODATA || !writer) goto fail;
#endif
        index_data = (Index){.directory = st.st_ino};
    }
    if (!valid_root() || (fresh && !empty_root())) goto fail;
    for (int i = 0; i < HISTORY_SLOTS; i++) {
        char name[32];
        filename(i, name);
        int flags = writer ? O_RDWR : O_RDONLY;
        if (fresh) {
            flags |= O_CREAT | O_EXCL;
        } else if (fstatat(root, name, &st, AT_SYMLINK_NOFOLLOW) ||
                   !private_node(&st, S_IFREG | 0600) || st.st_nlink != 1 ||
                   st.st_ino != index_data.slots[i].inode) goto fail;
        files[i] = openat(root, name, flags | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0600);
        if (files[i] < 0) goto fail;
        opened++;
        if (fresh) {
            if (fstat(files[i], &st)) goto fail;
            index_data.slots[i].inode = st.st_ino;
        }
        if (!valid_slot(i)) goto fail;
    }
#ifdef __APPLE__
    if (fresh && fsetxattr(root, ATTR, &index_data, sizeof(index_data), 0, XATTR_CREATE)) goto fail;
#else
    if (fresh && fsetxattr(root, ATTR, &index_data, sizeof(index_data), XATTR_CREATE)) goto fail;
#endif
    return true;
fail:
    close_store();
    return false;
}

// File zero is always pinned. Never open a second fd for it in this process:
// Darwin releases POSIX byte-range locks on any close of that inode.
static int lease(pid_t pid, bool acquire) {
    struct flock lock = {.l_start = pid, .l_len = 1, .l_type = F_WRLCK, .l_whence = SEEK_SET};
    if (fcntl(files[0], acquire ? F_SETLK : F_GETLK, &lock)) return -1;
    return acquire || lock.l_type != F_UNLCK;
}

static bool clear_slot(int i) {
    Chunk *c = &index_data.slots[i];
    *c = (Chunk){.inode = c->inode};
    // Publish the empty prefix first. A crash between these calls leaves
    // uncommitted bytes that the next opener can safely truncate.
    return save_index() && ftruncate(files[i], 0) == 0;
}

bool history_store_open(void) {
    if (!open_store(true)) return false;
    signal(SIGXFSZ, SIG_IGN); // A file-size limit disables spill without terminating the PTY owner.
    for (int i = 0; i < HISTORY_SLOTS; i++) {
        Chunk c = index_data.slots[i];
        int live = c.pid ? lease(c.pid, false) : 0;
        if (live < 0) goto fail;
        struct stat st;
        if (fstat(files[i], &st)) goto fail;
        if (!live && (c.pid || st.st_size) && !clear_slot(i)) goto fail;
    }
    if (lease(getpid(), true) < 0) goto fail;
    flock(root, LOCK_UN);
    return true;
fail:
    close_store();
    return false;
}

// The returned index belongs to this process until history_unlock. Zig
// selects chunk order and row boundaries. C publishes descriptor mutations.
int history_try_write(const Chunk **slots) {
    if (flock(root, LOCK_EX | LOCK_NB))
        return errno == EWOULDBLOCK || errno == EINTR ? 0 : -1;
    if (!validated_index()) {
        flock(root, LOCK_UN);
        return -1;
    }
    *slots = index_data.slots;
    return 1;
}

void history_unlock(void) { flock(root, LOCK_UN); }

bool history_reserve(unsigned i, uint64_t sequence) {
    if (i >= HISTORY_SLOTS || !clear_slot(i)) return false;
    index_data.slots[i].pid = getpid();
    index_data.slots[i].sequence = sequence;
    return save_index();
}

bool history_append(unsigned i, const uint8_t *rows, size_t n) {
    if (i >= HISTORY_SLOTS) return false;
    Chunk *c = &index_data.slots[i];
    if (c->pid != getpid() || n > HISTORY_CHUNK - c->bytes ||
        pwrite(files[i], rows, n, c->bytes) != (ssize_t)n) return false;
    c->bytes += (uint32_t)n;
    return save_index();
}

void history_store_close(void) {
    if (root < 0) return;
    if (lock_root() && validated_index()) {
        for (int i = 0; i < HISTORY_SLOTS; i++) {
            if (index_data.slots[i].pid == getpid() && !clear_slot(i)) break;
        }
    }
    close_store();
}

const Chunk *history_open_reader(int pid) {
    if (pid <= 0 || !open_store(false)) return NULL;
    if (lease(pid, false) == 1) return index_data.slots;
    close_store();
    return NULL;
}

bool history_read_slot(unsigned i, uint8_t *out, size_t n) {
    return i < HISTORY_SLOTS && n == index_data.slots[i].bytes && pread(files[i], out, n, 0) == (ssize_t)n;
}

void history_close_reader(void) { close_store(); }
