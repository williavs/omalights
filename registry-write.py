#!/usr/bin/env python3
# Write devices.json: private, atomic, and anchored to ONE directory descriptor.
#
# A shell cannot hold a directory open, so a shell-based writer checks a path and then uses
# the path again: two operations, and the directory can be swapped for a symlink between
# them. Here the directory is opened once with O_NOFOLLOW (a symlink where the directory
# should be is refused), verified through that descriptor, and the temp file and the final
# rename both happen relative to it. Nothing after the open touches the path again.
#
#   registry-write.py <path> <max-bytes>      document on stdin
#
# Exit: 2 usage, 3 refused (directory not ours, or a symlink at directory/file),
#       4 document over max-bytes, 5 OS error (message on stderr).
import errno
import os
import secrets
import stat
import sys


def main():
    if len(sys.argv) != 3:
        return 2
    path, limit = sys.argv[1], int(sys.argv[2])
    data = sys.stdin.buffer.read(limit + 1)
    if len(data) > limit:
        return 4
    d, name = os.path.split(path)

    os.umask(0o077)
    os.makedirs(d, 0o700, exist_ok=True)
    try:
        fd = os.open(d, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC)
    except OSError as e:
        # A symlink where the directory should be surfaces as ELOOP or ENOTDIR here.
        if e.errno in (errno.ELOOP, errno.ENOTDIR):
            return 3
        raise
    try:
        if os.fstat(fd).st_uid != os.geteuid():
            return 3
        os.fchmod(fd, 0o700)
        # A symlink at the destination is refused rather than replaced: rename() would never
        # write through it, but silently turning a dotfile-manager link into a file is worse.
        try:
            if stat.S_ISLNK(os.lstat(name, dir_fd=fd).st_mode):
                return 3
        except FileNotFoundError:
            pass

        tmp = ".devices." + secrets.token_hex(6)
        tfd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC,
                      0o600, dir_fd=fd)
        try:
            with os.fdopen(tfd, "wb") as f:
                f.write(data)
                f.flush()
                os.fsync(f.fileno())
            os.rename(tmp, name, src_dir_fd=fd, dst_dir_fd=fd)
        except BaseException:
            try:
                os.unlink(tmp, dir_fd=fd)
            except OSError:
                pass
            raise
        os.fsync(fd)
    finally:
        os.close(fd)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except OSError as e:
        print("registry-write: " + str(e), file=sys.stderr)
        sys.exit(5)
