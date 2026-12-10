/* The C library's system calls, which nothing in this firmware uses: there are no files and no
 * processes. They fail quietly instead of the toolchain's warning stubs. */

#include <errno.h>
#include <sys/stat.h>

#undef errno
extern int errno;

int _close(int fd) { (void)fd; errno = EBADF; return -1; }
int _fstat(int fd, struct stat *st) { (void)fd; st->st_mode = S_IFCHR; return 0; }
int _getpid(void) { return 1; }
int _isatty(int fd) { (void)fd; return 1; }
int _kill(int pid, int sig) { (void)pid; (void)sig; errno = EINVAL; return -1; }
int _lseek(int fd, int offset, int whence) { (void)fd; (void)offset; (void)whence; return 0; }
int _read(int fd, char *buf, int n) { (void)fd; (void)buf; (void)n; return 0; }
int _write(int fd, const char *buf, int n) { (void)fd; (void)buf; return n; }
/* No heap: nothing in this firmware allocates. */
void *_sbrk(int increment) { (void)increment; errno = ENOMEM; return (void *)-1; }
void _exit(int status) { (void)status; for (;;) { } }
