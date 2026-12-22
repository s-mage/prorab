#include "vilicus_pty.h"

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <unistd.h>
#include <util.h>

static void set_cloexec(int fd) {
    int flags = fcntl(fd, F_GETFD);
    if (flags >= 0) {
        (void)fcntl(fd, F_SETFD, flags | FD_CLOEXEC);
    }
}

static void write_errno_and_exit(int err_fd, int err_code) {
    ssize_t ignored = write(err_fd, &err_code, sizeof(err_code));
    (void)ignored;
    _exit(127);
}

VilicusPtySpawnResult vilicus_pty_spawn(
    const char *executable,
    char *const argv[],
    char *const envp[],
    const char *working_directory,
    uint16_t cols,
    uint16_t rows,
    uint16_t width_px,
    uint16_t height_px
) {
    VilicusPtySpawnResult result = { .master_fd = -1, .pid = -1, .err = 0 };

    if (executable == NULL || argv == NULL || envp == NULL) {
        result.err = EINVAL;
        return result;
    }

    struct winsize ws;
    memset(&ws, 0, sizeof(ws));
    ws.ws_col = cols > 0 ? cols : 80;
    ws.ws_row = rows > 0 ? rows : 24;
    ws.ws_xpixel = width_px;
    ws.ws_ypixel = height_px;

    int master_fd = -1;
    int slave_fd = -1;
    if (openpty(&master_fd, &slave_fd, NULL, NULL, &ws) != 0) {
        result.err = errno;
        return result;
    }

    set_cloexec(master_fd);
    set_cloexec(slave_fd);

    int err_pipe[2] = { -1, -1 };
    if (pipe(err_pipe) != 0) {
        result.err = errno;
        close(master_fd);
        close(slave_fd);
        return result;
    }
    set_cloexec(err_pipe[0]);
    set_cloexec(err_pipe[1]);

    pid_t pid = fork();
    if (pid < 0) {
        result.err = errno;
        close(master_fd);
        close(slave_fd);
        close(err_pipe[0]);
        close(err_pipe[1]);
        return result;
    }

    if (pid == 0) {
        // Child process: async-signal-safe operations only.
        close(master_fd);
        close(err_pipe[0]);

        // Restore default signal dispositions and unblock signals inherited from GUI app.
        sigset_t empty_mask;
        sigemptyset(&empty_mask);
        sigprocmask(SIG_SETMASK, &empty_mask, NULL);
        signal(SIGINT, SIG_DFL);
        signal(SIGQUIT, SIG_DFL);
        signal(SIGTERM, SIG_DFL);
        signal(SIGPIPE, SIG_DFL);
        signal(SIGCHLD, SIG_DFL);
        signal(SIGHUP, SIG_DFL);
        signal(SIGTSTP, SIG_DFL);
        signal(SIGTTIN, SIG_DFL);
        signal(SIGTTOU, SIG_DFL);

        // Start a new session and process group (pgid == pid) so killpg() stops the whole tree.
        if (setsid() < 0) {
            write_errno_and_exit(err_pipe[1], errno);
        }

        // Attach slave PTY as controlling terminal so isatty(), Ctrl-C, and /dev/tty work.
        if (ioctl(slave_fd, TIOCSCTTY, 0) < 0) {
            write_errno_and_exit(err_pipe[1], errno);
        }

        if (dup2(slave_fd, STDIN_FILENO) < 0 ||
            dup2(slave_fd, STDOUT_FILENO) < 0 ||
            dup2(slave_fd, STDERR_FILENO) < 0) {
            write_errno_and_exit(err_pipe[1], errno);
        }

        if (slave_fd > STDERR_FILENO) {
            close(slave_fd);
        }

        if (working_directory != NULL && working_directory[0] != '\0') {
            if (chdir(working_directory) != 0) {
                write_errno_and_exit(err_pipe[1], errno);
            }
        }

        execve(executable, argv, envp);
        write_errno_and_exit(err_pipe[1], errno);
    }

    // Parent process.
    close(slave_fd);
    close(err_pipe[1]);

    int child_err = 0;
    ssize_t bytes_read = 0;
    do {
        bytes_read = read(err_pipe[0], &child_err, sizeof(child_err));
    } while (bytes_read < 0 && errno == EINTR);
    close(err_pipe[0]);

    if (bytes_read > 0) {
        int status = 0;
        while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
        close(master_fd);
        result.err = child_err != 0 ? child_err : EIO;
        return result;
    }

    // Switch master PTY to non-blocking so DispatchSourceRead drains cleanly without blocking.
    int flags = fcntl(master_fd, F_GETFL);
    if (flags >= 0) {
        (void)fcntl(master_fd, F_SETFL, flags | O_NONBLOCK);
    }

    result.master_fd = master_fd;
    result.pid = pid;
    result.err = 0;
    return result;
}

int vilicus_pty_resize(
    int master_fd,
    uint16_t cols,
    uint16_t rows,
    uint16_t width_px,
    uint16_t height_px
) {
    if (master_fd < 0) {
        return EBADF;
    }

    struct winsize ws;
    memset(&ws, 0, sizeof(ws));
    ws.ws_col = cols > 0 ? cols : 80;
    ws.ws_row = rows > 0 ? rows : 24;
    ws.ws_xpixel = width_px;
    ws.ws_ypixel = height_px;

    if (ioctl(master_fd, TIOCSWINSZ, &ws) != 0) {
        return errno;
    }
    return 0;
}
