#include "prorab_pty.h"

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/proc_info.h>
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

ProrabPtySpawnResult prorab_pty_spawn(
    const char *executable,
    char *const argv[],
    char *const envp[],
    const char *working_directory,
    uint16_t cols,
    uint16_t rows,
    uint16_t width_px,
    uint16_t height_px
) {
    ProrabPtySpawnResult result = { .master_fd = -1, .pid = -1, .err = 0 };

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

int prorab_pty_resize(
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

static void add_unique_pid(pid_t *pids, size_t *count, size_t cap, pid_t pid) {
    if (pid <= 0 || *count >= cap) {
        return;
    }
    for (size_t i = 0; i < *count; i++) {
        if (pids[i] == pid) {
            return;
        }
    }
    pids[(*count)++] = pid;
}

static void add_unique_port(uint16_t *ports, size_t *count, size_t cap, uint16_t port) {
    if (port == 0 || *count >= cap) {
        return;
    }
    for (size_t i = 0; i < *count; i++) {
        if (ports[i] == port) {
            return;
        }
    }
    ports[(*count)++] = port;
}

static void collect_ports_for_pid(pid_t pid, uint16_t *ports, size_t *port_count, size_t max_ports) {
    if (*port_count >= max_ports) {
        return;
    }

    int needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, NULL, 0);
    if (needed <= 0) {
        return;
    }

    // Add slight headroom in case descriptors are opened between sizing and query.
    int buf_size = needed + (int)(16 * sizeof(struct proc_fdinfo));
    struct proc_fdinfo *fds = (struct proc_fdinfo *)malloc((size_t)buf_size);
    if (fds == NULL) {
        return;
    }

    int bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, fds, buf_size);
    if (bytes > 0) {
        int fd_count = bytes / (int)sizeof(struct proc_fdinfo);
        for (int i = 0; i < fd_count && *port_count < max_ports; i++) {
            if (fds[i].proc_fdtype != PROX_FDTYPE_SOCKET) {
                continue;
            }
            struct socket_fdinfo si;
            memset(&si, 0, sizeof(si));
            int sbytes = proc_pidfdinfo(
                pid,
                fds[i].proc_fd,
                PROC_PIDFDSOCKETINFO,
                &si,
                (int)sizeof(si)
            );
            if (sbytes != (int)sizeof(si)) {
                continue;
            }
            int family = si.psi.soi_family;
            if (family != AF_INET && family != AF_INET6) {
                continue;
            }
            if (si.psi.soi_kind != SOCKINFO_TCP) {
                continue;
            }
            if (si.psi.soi_proto.pri_tcp.tcpsi_state != TSI_S_LISTEN) {
                continue;
            }
            uint16_t port = ntohs((uint16_t)si.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport);
            add_unique_port(ports, port_count, max_ports, port);
        }
    }

    free(fds);
}

size_t prorab_pty_listening_ports(
    pid_t root_pid,
    uint16_t *out_ports,
    size_t max_ports
) {
    if (root_pid <= 0 || out_ports == NULL || max_ports == 0) {
        return 0;
    }

    enum { MAX_TREE_PIDS = 256 };
    pid_t pids[MAX_TREE_PIDS];
    size_t pid_count = 0;

    add_unique_pid(pids, &pid_count, MAX_TREE_PIDS, root_pid);

    // 1. Collect all members of the process group (pgid == root_pid via setsid()).
    // Note: proc_listpgrppids / proc_listchildpids return a PID count (not byte count),
    // while proc_listpids returns bytes. Using proc_listpgrppids/proc_listchildpids directly
    // as counts (clamped to MAX_TREE_PIDS) handles forked children cleanly (e.g. yarn/npm/mise).
    pid_t scratch[MAX_TREE_PIDS];
    int pgrp_count = proc_listpgrppids(root_pid, scratch, (int)sizeof(scratch));
    if (pgrp_count > 0) {
        size_t n = (size_t)pgrp_count < MAX_TREE_PIDS ? (size_t)pgrp_count : MAX_TREE_PIDS;
        for (size_t i = 0; i < n; i++) {
            add_unique_pid(pids, &pid_count, MAX_TREE_PIDS, scratch[i]);
        }
    }

    // 2. BFS over child PIDs in case a child called setsid() or spawned workers in another pgrp.
    for (size_t idx = 0; idx < pid_count && pid_count < MAX_TREE_PIDS; idx++) {
        int child_count = proc_listchildpids(pids[idx], scratch, (int)sizeof(scratch));
        if (child_count > 0) {
            size_t n = (size_t)child_count < MAX_TREE_PIDS ? (size_t)child_count : MAX_TREE_PIDS;
            for (size_t i = 0; i < n; i++) {
                add_unique_pid(pids, &pid_count, MAX_TREE_PIDS, scratch[i]);
            }
        }
    }

    size_t port_count = 0;
    for (size_t i = 0; i < pid_count && port_count < max_ports; i++) {
        collect_ports_for_pid(pids[i], out_ports, &port_count, max_ports);
    }

    // Sort ports ascending (insertion sort; port_count is tiny).
    for (size_t i = 1; i < port_count; i++) {
        uint16_t key = out_ports[i];
        size_t j = i;
        while (j > 0 && out_ports[j - 1] > key) {
            out_ports[j] = out_ports[j - 1];
            j--;
        }
        out_ports[j] = key;
    }

    return port_count;
}
