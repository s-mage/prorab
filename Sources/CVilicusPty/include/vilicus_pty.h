#ifndef VILICUS_PTY_H
#define VILICUS_PTY_H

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
} VilicusPtySpawnResult;

/// Spawns `executable` inside a fresh POSIX PTY and session/process group.
/// Implemented in C so the post-fork child performs strictly async-signal-safe
/// syscalls before execve() — Swift runtime code is not fork-safe on macOS.
VilicusPtySpawnResult vilicus_pty_spawn(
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
int vilicus_pty_resize(
    int master_fd,
    uint16_t cols,
    uint16_t rows,
    uint16_t width_px,
    uint16_t height_px
);

#ifdef __cplusplus
}
#endif

#endif /* VILICUS_PTY_H */
