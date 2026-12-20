#ifdef __linux__
#define _GNU_SOURCE
#include "io.h"
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <unistd.h>

enum { peer_is_host = 'H', peer_is_other = 'O' };

int hardened_pid(int pid) {
    (void)pid;
    return 0;
}

static int verified_linux_peer(int fd, bool allow_terminal_clients) {
    struct ucred cred;
    socklen_t length = sizeof(cred);
    if (getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &cred, &length) != 0 ||
        length != sizeof(cred) || cred.pid <= 0 || cred.uid != geteuid()) return 0;
    char proc_exe[64], target[PATH_MAX];
    snprintf(proc_exe, sizeof(proc_exe), "/proc/%d/exe", (int)cred.pid);
    ssize_t n = readlink(proc_exe, target, sizeof(target) - 1);
    if (n <= 0 || (size_t)n >= sizeof(target)) return 0;
    target[n] = '\0';
    struct stat st;
    if (lstat(target, &st) != 0 || !S_ISREG(st.st_mode) ||
        (st.st_mode & 022) != 0 || (st.st_uid != geteuid() && st.st_uid != 0)) return 0;
    const char *base = strrchr(target, '/');
    if (!base) return 0;
    if (strcmp(base + 1, "tamok-host") == 0) return 1;
    return allow_terminal_clients && strcmp(base + 1, "rosta-attach") == 0;
}

int verified_host(int fd) {
    return verified_linux_peer(fd, false);
}

int verified_terminal_peer(int fd) {
    return verified_linux_peer(fd, true);
}

int host_admission_start(int fd) {
    int ends[2];
    if (pipe(ends) != 0) return -1;
    if (fcntl(ends[0], F_SETFD, FD_CLOEXEC) || fcntl(ends[1], F_SETFD, FD_CLOEXEC) ||
        fcntl(ends[0], F_SETFL, O_NONBLOCK)) {
        close(ends[0]);
        close(ends[1]);
        return -1;
    }
    const char answer = verified_host(fd) ? peer_is_host : peer_is_other;
    (void)write(ends[1], &answer, 1);
    close(ends[1]);
    return ends[0];
}

int verify_peer(void) {
    const char answer = verified_host(3) ? peer_is_host : peer_is_other;
    return write(1, &answer, 1) == 1 ? 0 : 1;
}

int host_watch_reap(void) { return 0; }

int host_watch_start(int fd, int *child) {
    *child = 0;
    return host_admission_start(fd);
}

int host_check_answer(int answer) {
    char byte;
    const ssize_t n = read(answer, &byte, 1);
    if (n < 0 && (errno == EAGAIN || errno == EINTR)) return -2;
    if (n == 1 && byte == peer_is_host) return 1;
    if (n == 1 && byte == peer_is_other) return 0;
    return -1;
}

void host_watch_end(int answer, int child) {
    close(answer);
    (void)child;
}
#elif defined(__APPLE__)
#include "io.h"
#include <CoreFoundation/CoreFoundation.h>
#include <Security/SecCode.h>
#include <Security/SecRequirement.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <mach/message.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <spawn.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>

// Security and CoreFoundation cost a keeper about 0.5 MiB once mapped and about 2 MiB after one
// successful check (TAM-145). Nothing links them. The first check in a process loads them.
// Every framework function and data symbol this file uses is in one of these two lists.
#define CORE_FOUNDATION_SYMBOLS(X) \
    X(CFDataCreate) X(CFDictionaryCreate) X(CFDictionaryGetValue) X(CFGetTypeID) \
    X(CFNumberCreate) X(CFNumberGetTypeID) X(CFNumberGetValue) X(CFRelease) \
    X(CFStringCreateWithCString) X(kCFTypeDictionaryKeyCallBacks) X(kCFTypeDictionaryValueCallBacks)
#define SECURITY_SYMBOLS(X) \
    X(SecCodeCheckValidity) X(SecCodeCopyGuestWithAttributes) X(SecCodeCopySigningInformation) \
    X(SecRequirementCreateWithString) X(kSecCodeInfoStatus) X(kSecGuestAttributeAudit) \
    X(kSecGuestAttributePid)

// The headers give each symbol its type. dlsym gives its address.
#define DECLARE(name) static __typeof__(name) *name##_loaded;
CORE_FOUNDATION_SYMBOLS(DECLARE)
SECURITY_SYMBOLS(DECLARE)

static void *core_foundation, *security;
static atomic_bool resolved;
static pthread_mutex_t load_lock = PTHREAD_MUTEX_INITIALIZER;
static dispatch_queue_t admission_queue;

// False unless both frameworks are loaded and every symbol resolved. Each check then refuses.
static bool load_symbols(void) {
    if (!core_foundation)
        core_foundation = dlopen("/System/Library/Frameworks/CoreFoundation.framework/Versions/A/CoreFoundation",
                                 RTLD_NOW | RTLD_LOCAL);
    if (!security)
        security = dlopen("/System/Library/Frameworks/Security.framework/Versions/A/Security", RTLD_NOW | RTLD_LOCAL);
    if (!core_foundation || !security) return false;
#define RESOLVE(library, name) \
    if (!(name##_loaded = (__typeof__(name) *)dlsym(library, #name))) return false;
#define FROM_CORE_FOUNDATION(name) RESOLVE(core_foundation, name)
#define FROM_SECURITY(name) RESOLVE(security, name)
    CORE_FOUNDATION_SYMBOLS(FROM_CORE_FOUNDATION)
    SECURITY_SYMBOLS(FROM_SECURITY)
    return true;
}

static bool load(void) {
    if (atomic_load(&resolved)) return true;
    pthread_mutex_lock(&load_lock);
    const bool ready = atomic_load(&resolved) || load_symbols();
    atomic_store(&resolved, ready);
    pthread_mutex_unlock(&load_lock);
    return ready;
}

// Kernel code-signing status bits (xnu cs_blobs.h), as SecCodeCopySigningInformation reports them.
enum {
    STATUS_VALID = 0x1,
    STATUS_GET_TASK_ALLOW = 0x4,
    STATUS_FORCED_LIBRARY_VALIDATION = 0x10,
    STATUS_RUNTIME = 0x10000,
};

// TAM-200: without the hardened runtime a same-user process can load its own code into a signed host
// (DYLD_INSERT_LIBRARIES, an unsigned library, a debugger's task port) and pass the identity check.
// The running host must have the runtime with library validation in force and be closed to debuggers.
static int hardened_code(SecCodeRef code) {
    if (!load()) return 0;
    CFDictionaryRef info;
    if (SecCodeCopySigningInformation_loaded(code, kSecCSDynamicInformation, &info) != errSecSuccess) return 0;
    uint32_t status = 0;
    CFNumberRef value = CFDictionaryGetValue_loaded(info, *kSecCodeInfoStatus_loaded);
    int found = value && CFGetTypeID_loaded(value) == CFNumberGetTypeID_loaded() &&
        CFNumberGetValue_loaded(value, kCFNumberSInt32Type, &status);
    CFRelease_loaded(info);
    uint32_t required = STATUS_VALID | STATUS_RUNTIME | STATUS_FORCED_LIBRARY_VALIDATION;
    return found && (status & required) == required && !(status & STATUS_GET_TASK_ALLOW);
}

// For the keeper's tests: the same check on a process the test started.
int hardened_pid(int pid) {
    if (!load()) return 0;
    CFNumberRef number = CFNumberCreate_loaded(NULL, kCFNumberIntType, &pid);
    if (!number) return 0;
    const void *keys[] = {*kSecGuestAttributePid_loaded};
    const void *values[] = {number};
    CFDictionaryRef attributes = CFDictionaryCreate_loaded(NULL, keys, values, 1,
        kCFTypeDictionaryKeyCallBacks_loaded, kCFTypeDictionaryValueCallBacks_loaded);
    CFRelease_loaded(number);
    if (!attributes) return 0;
    SecCodeRef code;
    OSStatus result = SecCodeCopyGuestWithAttributes_loaded(NULL, attributes, kSecCSDefaultFlags, &code);
    CFRelease_loaded(attributes);
    if (result != errSecSuccess) return 0;
    int hardened = hardened_code(code);
    CFRelease_loaded(code);
    return hardened;
}

// The kernel identifies the process that connected this socket. Never resolve a PID or path.
static bool peer_token(int fd, audit_token_t *token) {
    socklen_t length = sizeof(*token);
    return getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, token, &length) == 0 && length == sizeof(*token);
}

static int verified_token_policy(audit_token_t token, bool allow_terminal_clients) {
    if (!load()) return 0;

    CFDataRef data = CFDataCreate_loaded(NULL, (const UInt8 *)&token, sizeof(token));
    if (!data) return 0;
    const void *keys[] = {*kSecGuestAttributeAudit_loaded};
    const void *values[] = {data};
    CFDictionaryRef attributes = CFDictionaryCreate_loaded(NULL, keys, values, 1,
        kCFTypeDictionaryKeyCallBacks_loaded, kCFTypeDictionaryValueCallBacks_loaded);
    CFRelease_loaded(data);
    if (!attributes) return 0;

    SecCodeRef peer;
    OSStatus result = SecCodeCopyGuestWithAttributes_loaded(NULL, attributes, kSecCSDefaultFlags, &peer);
    CFRelease_loaded(attributes);
    if (result != errSecSuccess) return 0;

#ifdef KEEPER_FIXTURE_NC
    const char *text = "anchor apple and identifier \"com.apple.nc\"";
    const char *terminal_text = text;
#else
    // scripts/sign-host signs the installed tamok-host with the project's Apple Development identity, and
    // build-dmg --release signs the bundled one with its Developer ID Application identity (TAM-206). Both use
    // this identifier and the hardened runtime, without the entitlements that would reopen it to injected code or
    // a debugger. KeeperSigning.swift holds the same requirement; KeeperSigningTests compares the two.
    const char *text = "anchor apple generic and identifier \"com.hardmax.tamok-host\" "
        "and certificate leaf[subject.OU] = \"QS22KUQ4QT\" "
        "and ((certificate 1[field.1.2.840.113635.100.6.2.1] exists "
        "and certificate leaf[field.1.2.840.113635.100.6.1.12] exists) "
        "or (certificate 1[field.1.2.840.113635.100.6.2.6] exists "
        "and certificate leaf[field.1.2.840.113635.100.6.1.13] exists)) "
        "and !(entitlement[\"com.apple.security.get-task-allow\"] exists) "
        "and !(entitlement[\"com.apple.security.cs.allow-dyld-environment-variables\"] exists) "
        "and !(entitlement[\"com.apple.security.cs.disable-library-validation\"] exists)";
    // Local interactive terminal attach ('L' and controlling 'F') also trusts the signed Tamok Workspace app
    // and the minimal native rosta-attach CLI under the exact same team, certificate and hardened-runtime rules.
    const char *terminal_text = "anchor apple generic and (identifier \"com.hardmax.tamok-host\" "
        "or identifier \"com.hardmax.tamok.workspace\" "
        "or identifier \"com.hardmax.tamok-rosta\") "
        "and certificate leaf[subject.OU] = \"QS22KUQ4QT\" "
        "and ((certificate 1[field.1.2.840.113635.100.6.2.1] exists "
        "and certificate leaf[field.1.2.840.113635.100.6.1.12] exists) "
        "or (certificate 1[field.1.2.840.113635.100.6.2.6] exists "
        "and certificate leaf[field.1.2.840.113635.100.6.1.13] exists)) "
        "and !(entitlement[\"com.apple.security.get-task-allow\"] exists) "
        "and !(entitlement[\"com.apple.security.cs.allow-dyld-environment-variables\"] exists) "
        "and !(entitlement[\"com.apple.security.cs.disable-library-validation\"] exists)";
#endif
    const char *selected = allow_terminal_clients ? terminal_text : text;
    CFStringRef policy = CFStringCreateWithCString_loaded(NULL, selected, kCFStringEncodingUTF8);
    if (!policy) {
        CFRelease_loaded(peer);
        return 0;
    }
    SecRequirementRef requirement;
    result = SecRequirementCreateWithString_loaded(policy, kSecCSDefaultFlags, &requirement);
    CFRelease_loaded(policy);
    if (result == errSecSuccess) {
        result = SecCodeCheckValidity_loaded(peer, kSecCSNoNetworkAccess, requirement);
        CFRelease_loaded(requirement);
    }
#ifndef KEEPER_FIXTURE_NC
    // The fixture's nc is a platform binary, which System Integrity Protection already guards.
    if (result == errSecSuccess && !hardened_code(peer)) result = errSecCSReqFailed;
#endif
    CFRelease_loaded(peer);
    return result == errSecSuccess;
}

static int verified_token(audit_token_t token) {
    return verified_token_policy(token, false);
}

// What `--verify-peer` writes to descriptor 1. A program at this keeper's path that writes
// anything else did not run the check, for example an older keeper that printed its usage.
enum { peer_is_host = 'H', peer_is_other = 'O' };

// While the keeper is still single-threaded and has not mapped CoreFoundation/Security, run the
// peer signature check in a short-lived forked copy of the exact in-memory code so the long-lived
// keeper never retains ~0.6–1 MiB of Security/CoreFoundation pages (TAM-145).
static int verified_via_fork(audit_token_t token, bool allow_terminal_clients) {
    if (atomic_load(&resolved) || admission_queue != NULL ||
        dlopen("/System/Library/Frameworks/CoreFoundation.framework/Versions/A/CoreFoundation", RTLD_NOLOAD) != NULL) {
        return verified_token_policy(token, allow_terminal_clients);
    }
    int ends[2];
    if (pipe(ends) != 0) return verified_token_policy(token, allow_terminal_clients);
    (void)fcntl(ends[0], F_SETFD, FD_CLOEXEC);
    (void)fcntl(ends[1], F_SETFD, FD_CLOEXEC);
    pid_t pid = fork();
    if (pid < 0) {
        close(ends[0]);
        close(ends[1]);
        return verified_token_policy(token, allow_terminal_clients);
    }
    if (pid == 0) {
        close(ends[0]);
        const char answer = verified_token_policy(token, allow_terminal_clients) ? peer_is_host : peer_is_other;
        ssize_t unused = write(ends[1], &answer, 1);
        (void)unused;
        close(ends[1]);
        _exit(0);
    }
    close(ends[1]);
    char answer = peer_is_other;
    struct pollfd p = {.fd = ends[0], .events = POLLIN, .revents = 0};
    int ready = poll(&p, 1, 2000);
    if (ready > 0) {
        if (read(ends[0], &answer, 1) != 1) answer = peer_is_other;
    } else {
        (void)kill(pid, SIGKILL);
    }
    close(ends[0]);
    int status = 0;
    while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
    return answer == peer_is_host;
}

int verified_host(int fd) {
    audit_token_t token;
    return peer_token(fd, &token) && verified_via_fork(token, false);
}

int verified_terminal_peer(int fd) {
    audit_token_t token;
    return peer_token(fd, &token) && verified_via_fork(token, true);
}

// One serial worker checks size-control admissions in this process. The event loop alone claims
// slots. A stalled check can retain at most these six jobs, even after their viewers time out.
struct admission {
    atomic_bool busy;
    audit_token_t token;
    int report;
};
static struct admission admissions[6];

static void check_admission(void *context) {
    struct admission *job = context;
#ifdef KEEPER_FIXTURE_NC
    // In the fixture, opening the writer confirms the worker is here. Closing it releases the check.
    int gate = open("hold-admission.fifo", O_RDONLY);
    if (gate >= 0) {
        char release;
        (void)read(gate, &release, 1);
        close(gate);
    }
#endif
    const char answer = verified_token(job->token) ? peer_is_host : peer_is_other;
    // The keeper ignores SIGPIPE. A viewer that timed out already closed its own read end.
    (void)write(job->report, &answer, 1);
    close(job->report);
    atomic_store(&job->busy, false);
}

int host_admission_start(int fd) {
    if (!admission_queue) admission_queue = dispatch_queue_create("tamok.rosta.admission", DISPATCH_QUEUE_SERIAL);
    if (!admission_queue) return -1;
    for (size_t i = 0; i < sizeof(admissions) / sizeof(admissions[0]); i++) {
        struct admission *job = &admissions[i];
        if (atomic_load(&job->busy)) continue;
        int ends[2];
        if (!peer_token(fd, &job->token) || pipe(ends)) return -1;
        if (fcntl(ends[0], F_SETFD, FD_CLOEXEC) || fcntl(ends[1], F_SETFD, FD_CLOEXEC) ||
            fcntl(ends[0], F_SETFL, O_NONBLOCK)) {
            close(ends[0]);
            close(ends[1]);
            return -1;
        }
        job->report = ends[1];
        atomic_store(&job->busy, true);
        dispatch_async_f(admission_queue, job, check_admission);
        return ends[0];
    }
    return -1;
}

// The child of host_watch_start: the connection to check is descriptor 3.
int verify_peer(void) {
    const char answer = verified_host(3) ? peer_is_host : peer_is_other;
    return write(1, &answer, 1) == 1 ? 0 : 1;
}

// The same open file at descriptor 4 or above, closed on exec. The child's descriptors 0 to 3 are
// assigned below, so no end of the pipe may sit there.
static int out_of_the_way(int fd) {
    const int moved = fcntl(fd, F_DUPFD_CLOEXEC, 4);
    close(fd);
    return moved;
}

// Copies that were signalled before they had exited. The event loop removes their process
// entries without waiting (host_watch_reap). `running` copies each keep a place free here.
enum { ended_room = 16 };
static pid_t ended[ended_room];
static int running;

// Returns how many signalled copies still have a process entry.
int host_watch_reap(void) {
    int left = 0;
    for (int i = 0; i < ended_room; i++) {
        int status;
        if (ended[i] > 0 && waitpid(ended[i], &status, WNOHANG) != 0) ended[i] = 0;
        if (ended[i] > 0) left++;
    }
    return left;
}

// Whether a watch may advertise the capabilities the keeper grants only to the host. The answer
// is advice to the watcher: every grant calls verified_host in this process. A watch never does.
// A copy of this executable runs the check, writes its answer and exits, so a check that stalls
// cannot hold the keeper's event loop, and a session that is only watched never loads Security.
//
// Returns the descriptor the copy answers on, to poll for reading, and sets `child`. Returns -1
// when no copy started. The watcher is then offered a read-only session.
int host_watch_start(int fd, int *child) {
    char path[PATH_MAX];
    uint32_t size = sizeof(path);
    int ends[2];
    if (ended_room - host_watch_reap() <= running || _NSGetExecutablePath(path, &size) || pipe(ends)) return -1;
    const int answer = out_of_the_way(ends[0]), report = out_of_the_way(ends[1]);

    posix_spawn_file_actions_t actions;
    posix_spawnattr_t attributes;
    pid_t pid = -1;
    bool spawned = false;
    if (answer >= 0 && report >= 0 && fcntl(answer, F_SETFL, O_NONBLOCK) == 0 &&
        posix_spawn_file_actions_init(&actions) == 0) {
        if (posix_spawnattr_init(&attributes) == 0) {
            // The child gets this connection, the pipe and /dev/null, no other descriptor and no environment.
            char *const arguments[] = {path, "--verify-peer", NULL};
            char *const environment[] = {NULL};
            spawned = posix_spawnattr_setflags(&attributes, POSIX_SPAWN_CLOEXEC_DEFAULT) == 0 &&
                (fd == 3 ? posix_spawn_file_actions_addinherit_np(&actions, 3)
                         : posix_spawn_file_actions_adddup2(&actions, fd, 3)) == 0 &&
                posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDWR, 0) == 0 &&
                posix_spawn_file_actions_adddup2(&actions, report, 1) == 0 &&
                posix_spawn_file_actions_adddup2(&actions, 0, 2) == 0 &&
                posix_spawn(&pid, path, &actions, &attributes, arguments, environment) == 0;
            posix_spawnattr_destroy(&attributes);
        }
        posix_spawn_file_actions_destroy(&actions);
    }
    // Only the child holds the writing end, so its exit ends the pipe.
    if (report >= 0) close(report);
    if (!spawned) {
        if (answer >= 0) close(answer);
        return -1;
    }
    running++;
    *child = pid;
    return answer;
}

// The copy's answer once its descriptor is readable: 1 for the host, 0 for another peer, -1 when
// it ended without a valid answer, -2 when there is none yet.
int host_check_answer(int answer) {
    char byte;
    const ssize_t n = read(answer, &byte, 1);
    if (n < 0 && (errno == EAGAIN || errno == EINTR)) return -2;
    if (n == 1 && byte == peer_is_host) return 1;
    if (n == 1 && byte == peer_is_other) return 0;
    return -1;
}

// Ends the copy, whether it has answered, stalled or stopped, without waiting for it. A copy that
// has not exited when it is signalled is removed by host_watch_reap.
void host_watch_end(int answer, int child) {
    close(answer);
    running--;
    kill(child, SIGKILL);
    int status;
    if (waitpid(child, &status, WNOHANG) != 0) return;
    for (int i = 0; i < ended_room; i++) {
        if (ended[i] == 0) {
            ended[i] = child;
            return;
        }
    }
}
#endif
