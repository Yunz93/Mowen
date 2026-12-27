// SPDX-License-Identifier: MPL-2.0
#ifdef __APPLE__
#include <util.h>
#include <unistd.h>
#include <signal.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <fcntl.h>
#include <errno.h>

// Keep the post-fork path in C. No Swift/ObjC runtime calls before exec.
static inline int mw_shell(const char *directory, int *master, unsigned short cols, unsigned short rows) {
    struct winsize size = {rows, cols, 0, 0};
    int pid = forkpty(master, NULL, NULL, &size);
    if (pid == 0) {
        if (chdir(directory) != 0) _exit(126);
        signal(SIGPIPE, SIG_DFL);
        signal(SIGINT, SIG_DFL);
        char *args[] = {"/usr/bin/env", "-u", "PWD", "TERM=xterm-256color",
                        "LANG=en_US.UTF-8", "/bin/zsh", "-il", NULL};
        execv(args[0], args);
        _exit(127);
    }
    if (pid > 0) fcntl(*master, F_SETFD, FD_CLOEXEC);
    return pid;
}

static inline void mw_resize(int master, unsigned short cols, unsigned short rows) {
    struct winsize size = {rows, cols, 0, 0};
    ioctl(master, TIOCSWINSZ, &size);
}
#endif
