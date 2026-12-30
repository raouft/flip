// Runs the worker as a child process and reports how it ended.
#import "flip.h"
#import <crt_externs.h>
#import <mach-o/dyld.h>
#import <spawn.h>
#import <sys/event.h>
#import <sys/wait.h>

extern CGError CGSSetSymbolicHotKeyEnabled(uint32_t, bool);
enum { HangLimitMs = 5000 };

uint64_t fl_now_ms(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / NSEC_PER_MSEC; }
void fl_sleep_ms(uint64_t ms) { usleep((useconds_t)(ms * 1000)); }
void fl_restore(uint32_t id) { CGSSetSymbolicHotKeyEnabled(id, true); }

// Shortcuts and focusing need Accessibility; pictures and titles need Screen Recording. Asks for
// both once and waits for the first, so the worker never starts only to fail. A process keeps the
// first answer it gets about Accessibility, so waiting means starting this program over.
void fl_wait_for_permission(void) {
    bool asked = getenv("FLIP_ASKED") != NULL;
    if (!asked && !CGPreflightScreenCaptureAccess()) CGRequestScreenCaptureAccess();
    if (AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{ (__bridge id)kAXTrustedCheckOptionPrompt: @(!asked) })) {
        unsetenv("FLIP_ASKED");
        return;
    }
    setenv("FLIP_ASKED", "1", 1);
    sleep(1);
    char path[PATH_MAX];
    uint32_t size = sizeof path;
    _NSGetExecutablePath(path, &size);
    execv(path, *_NSGetArgv());
}

// 0: asked to stop. 1: the worker crashed, exited, or stopped responding and was killed.
uint32_t fl_run_worker(void) {
    static int kq = -1;
    if (kq < 0) {
        kq = kqueue();
        fcntl(kq, F_SETFD, FD_CLOEXEC);
        int stops[] = { SIGTERM, SIGINT, SIGHUP };
        for (int i = 0; i < 3; i++) {
            struct kevent k;
            signal(stops[i], SIG_IGN);
            EV_SET(&k, stops[i], EVFILT_SIGNAL, EV_ADD, 0, 0, NULL);
            kevent(kq, &k, 1, NULL, 0, NULL);
        }
    }
    int beat[2];
    if (pipe(beat)) return 1;
    fcntl(beat[0], F_SETFD, FD_CLOEXEC);
    fcntl(beat[0], F_SETFL, O_NONBLOCK);
    fcntl(beat[1], F_SETFL, O_NONBLOCK);
    char fd[16];
    snprintf(fd, sizeof fd, "%d", beat[1]);
    setenv("FLIP_HEARTBEAT_FD", fd, 1);

    char path[PATH_MAX];
    uint32_t size = sizeof path;
    _NSGetExecutablePath(path, &size);
    int argc = *_NSGetArgc();
    char **argv = calloc((size_t)argc + 1, sizeof *argv);
    memcpy(argv, *_NSGetArgv(), (size_t)argc * sizeof *argv);
    argv[1] = "worker";
    posix_spawnattr_t attr;
    sigset_t defaults;
    posix_spawnattr_init(&attr);
    sigemptyset(&defaults);
    sigaddset(&defaults, SIGTERM); sigaddset(&defaults, SIGINT); sigaddset(&defaults, SIGHUP);
    posix_spawnattr_setsigdefault(&attr, &defaults);
    posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETSIGDEF);
    pid_t pid;
    int err = posix_spawn(&pid, path, NULL, &attr, argv, *_NSGetEnviron());
    posix_spawnattr_destroy(&attr);
    free(argv);
    close(beat[1]);
    if (err) { close(beat[0]); return 1; }

    struct kevent add[2];
    EV_SET(&add[0], pid, EVFILT_PROC, EV_ADD | EV_ONESHOT, NOTE_EXIT, 0, NULL);
    EV_SET(&add[1], beat[0], EVFILT_READ, EV_ADD, 0, 0, NULL);
    // If the worker is already gone, waitpid below notices.
    for (int i = 0; i < 2; i++) kevent(kq, &add[i], 1, NULL, 0, NULL);
    uint64_t last = fl_now_ms();
    bool stop = false;
    while (waitpid(pid, NULL, WNOHANG) == 0) {
        struct kevent k;
        struct timespec wait = { 1, 0 };
        int n = kevent(kq, NULL, 0, &k, 1, &wait);
        if (n > 0 && k.filter == EVFILT_SIGNAL) { stop = true; kill(pid, SIGKILL); }
        else if (n > 0 && k.filter == EVFILT_READ) {
            char buf[64];
            while (read(beat[0], buf, sizeof buf) > 0) {}
            if (k.flags & EV_EOF) { struct kevent del; EV_SET(&del, beat[0], EVFILT_READ, EV_DELETE, 0, 0, NULL); kevent(kq, &del, 1, NULL, 0, NULL); }
            last = fl_now_ms();
        }
        if (!stop && fl_now_ms() - last > HangLimitMs) {
            fprintf(stderr, "flip: worker stopped responding\n");
            kill(pid, SIGKILL);
            last = fl_now_ms();
        }
    }
    close(beat[0]);
    return stop ? 0 : 1;
}
