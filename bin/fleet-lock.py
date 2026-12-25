"""Cross-process exclusive lock for fleet coordination."""

from contextlib import contextmanager
import errno
import os
import threading
from typing import Iterator


_held_paths = set()
_held_paths_guard = threading.Lock()


def _is_contention(error):
    return error.errno in {
        errno.EACCES,
        errno.EAGAIN,
        getattr(errno, "EDEADLK", errno.EACCES),
        getattr(errno, "EDEADLOCK", errno.EACCES),
    }


@contextmanager
def fleet_lock(path: str | os.PathLike[str]) -> Iterator[bool]:
    """Yield whether an exclusive nonblocking kernel lock was acquired."""
    lock_path = os.path.normcase(os.path.abspath(os.fspath(path)))
    with _held_paths_guard:
        if lock_path in _held_paths:
            already_held = True
        else:
            _held_paths.add(lock_path)
            already_held = False

    if already_held:
        yield False
        return

    stream = None
    locked = False
    windows_lock = os.name == "nt"
    try:
        stream = open(lock_path, "a+b")
        if windows_lock:
            import msvcrt

            stream.seek(0)
            try:
                msvcrt.locking(stream.fileno(), msvcrt.LK_NBLCK, 1)
            except OSError as error:
                if not _is_contention(error):
                    raise
                yield False
                return
            locked = True
            stream.seek(0, os.SEEK_END)
            if stream.tell() == 0:
                stream.write(b"\0")
                stream.flush()
            stream.seek(0)
        else:
            import fcntl

            try:
                fcntl.flock(stream.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
            except OSError as error:
                if not _is_contention(error):
                    raise
                yield False
                return
            locked = True
        yield True
    finally:
        try:
            if locked:
                if windows_lock:
                    stream.seek(0)
                    msvcrt.locking(stream.fileno(), msvcrt.LK_UNLCK, 1)
                else:
                    fcntl.flock(stream.fileno(), fcntl.LOCK_UN)
        finally:
            try:
                if stream is not None:
                    stream.close()
            finally:
                with _held_paths_guard:
                    _held_paths.discard(lock_path)
