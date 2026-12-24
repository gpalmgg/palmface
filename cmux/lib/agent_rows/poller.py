"""palmface-rows poll: the one shared focus poller.

Started by the first card, alive only while some card is alive. Once per AGENT_ROW_POLL_S (never
below 1.0 s outside tests) it asks cmux which workspace is focused and writes focus.json, whose
`since` changes only when the focused id changes. Asking cmux was chosen over mode-1004
focus events. A cmux error keeps the loop alive and lets focus.json age (cards then fall back to
Enter). It never sleeps or wakes a session itself.
"""
import fcntl
import os
import signal
import subprocess
import sys
import time

from . import procs
from . import state
from .cmuxcli import Cmux, CmuxError


def period():
    p = state.env_float("AGENT_ROW_POLL_S", 1.0)
    floor = 1.0 if state.is_default_state_dir() else 0.05   # tests use their own state dir
    return max(floor, p or 1.0)


def live_cards():
    return [(ws, pid) for ws, pid in state.asleep_entries() if pid and procs.alive(pid)]


def poller_alive():
    pid = state.read_pid_file(state.poller_pid_path())
    return bool(pid) and procs.alive(pid)


def ensure_poller():
    """Start `palmface-rows poll` detached unless a live one exists. The flock on poller.lock (see
    _take_lock) makes sure that two cards starting together still end up with exactly one poller."""
    if poller_alive():
        return False
    try:
        log = open(state.poller_log_path(), "a")
    except OSError:
        log = subprocess.DEVNULL
    try:
        subprocess.Popen([sys.executable, state.self_path(), "poll"], stdin=subprocess.DEVNULL,
                         stdout=log, stderr=log, start_new_session=True, close_fds=True)
    except OSError:
        return False
    finally:
        if log is not subprocess.DEVNULL:
            log.close()
    return True


_held = {"fd": None}      # the open lock file: the flock lives as long as this fd (or the process)


def _take_lock(lock):
    """Take poller.lock with flock; True if this process now holds it, False if another poller does.

    Whether the lock is held never depends on what the file says, so a file that is still empty (its
    holder has not written its pid yet), a leftover from a crashed poller and a pid that was reused
    all give the right answer. The kernel drops the flock when the holder dies. The holder may unlink
    the file as it exits: a caller that opened it just before checks that the path still names the
    file it locked, and tries again if not."""
    for _ in range(3):
        try:
            fd = os.open(lock, os.O_CREAT | os.O_RDWR, 0o600)
        except OSError:
            return False
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            os.close(fd)                 # another poller holds it
            return False
        try:
            same = os.fstat(fd).st_ino == os.stat(lock).st_ino
        except OSError:
            same = False
        if not same:
            os.close(fd)                 # the holder unlinked it under us: start over on the new file
            continue
        try:
            os.ftruncate(fd, 0)
            os.write(fd, ("%d\n" % os.getpid()).encode())
        except OSError:
            os.close(fd)
            return False
        _held["fd"] = fd
        return True
    return False


def _release_lock(lock):
    """Unlink the lock if it names this process, then drop the flock."""
    if state.read_pid_file(lock) == os.getpid():
        try:
            os.unlink(lock)
        except OSError:
            pass
    fd, _held["fd"] = _held["fd"], None
    if fd is not None:
        os.close(fd)


def cmd_poll():
    lock = state.poller_lock_path()
    pid_file = state.poller_pid_path()
    if not _take_lock(lock):
        return 0                          # another poller is alive: nothing to do
    stop = {"flag": False}

    def on_term(signum, frame):
        stop["flag"] = True

    signal.signal(signal.SIGTERM, on_term)
    signal.signal(signal.SIGINT, on_term)
    signal.signal(signal.SIGHUP, on_term)
    me = os.getpid()
    try:
        with open(pid_file + ".tmp", "w") as f:
            f.write("%d\n" % me)
        os.replace(pid_file + ".tmp", pid_file)
        cm = Cmux(timeout=5.0)
        step = period()
        last, since, empty = None, time.time(), 0
        while not stop["flag"]:
            t = time.time()
            try:
                focused = cm.identify()
            except CmuxError:
                focused = None            # focus.json ages; cards fall back to Enter
            if focused is not None:
                if focused != last:
                    last, since = focused, t
                state.write_focus(focused, since, me)
            empty = 0 if live_cards() else empty + 1
            if empty >= 2:
                break
            nap = step - (time.time() - t)
            end = time.time() + max(0.0, nap)
            while not stop["flag"] and time.time() < end:
                time.sleep(min(0.05, max(0.0, end - time.time())))
    finally:
        if state.read_pid_file(pid_file) == me:
            try:
                os.unlink(pid_file)
            except OSError:
                pass
        _release_lock(lock)
    return 0
