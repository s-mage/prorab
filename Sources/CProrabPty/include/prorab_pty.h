#ifndef PRORAB_PTY_H
#define PRORAB_PTY_H

#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Result of spawning a child process attached to a new POSIX pseudo-terminal.
/// POSIX references: man 3 openpty, man 2 fork, man 2 setsid, man 4 tty, man 2 execve.
typedef struct {
    /// Master PTY file descriptor (non-blocking, FD_CLOEXEC), or -1 on error.
    int master_fd;
    /// Child process ID (also its process group ID via setsid()), or -1 on error.
    pid_t pid;
    /// 0 on success, otherwise POSIX errno describing the failure.
    int err;
} ProrabPtySpawnResult;

/// Spawns `executable` inside a fresh POSIX PTY and session/process group.
/// Implemented in C so the post-fork child performs strictly async-signal-safe
/// syscalls before execve() — Swift runtime code is not fork-safe on macOS.
ProrabPtySpawnResult prorab_pty_spawn(
    const char *executable,
    char *const argv[],
    char *const envp[],
    const char *working_directory,
    uint16_t cols,
    uint16_t rows,
    uint16_t width_px,
    uint16_t height_px
);

/// Updates the PTY window size (TIOCSWINSZ), which sends SIGWINCH to the child group.
int prorab_pty_resize(
    int master_fd,
    uint16_t cols,
    uint16_t rows,
    uint16_t width_px,
    uint16_t height_px
);

/// Inspects the process group and descendant tree rooted at `root_pid` via macOS libproc
/// and writes unique sorted TCP listening ports into `out_ports` (up to `max_ports`).
/// Returns the number of ports written.
size_t prorab_pty_listening_ports(
    pid_t root_pid,
    uint16_t *out_ports,
    size_t max_ports
);

#ifdef __cplusplus
}
#endif

#endif /* PRORAB_PTY_H */
