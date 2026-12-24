"""palmface-rows card UUID: the sleeping card, and the wake.

Typed into the row's shell by `sleep`. It grays the row (Charcoal, title "💤 <name>", status pill
"sleep"), prints a few lines and waits. It wakes on a lone Enter, or when the row has been the
focused workspace for AGENT_ROW_DWELL_S after having been seen unfocused (a click that stays).
Typed text that arrives together with an Enter (a paste, a cmux autoResume line) never wakes it.
Wake refuses when that session id is live anywhere else (no double run), restores the row's
color and title, drains stdin and execs `claude --resume <sid> <flags>` in the recorded cwd.
A card that ends without a wake (Ctrl-C, SIGTERM, SIGHUP) gives the row its own look back and marks
the record awake, like a wake minus the exec, and prints the line that gets the session back.
"""
import fcntl
import os
import select
import shlex
import signal
import sys
import termios
import time
import tty

from . import procs
from . import state
from .names import display_name
from .cmuxcli import STATUS_KEY, CHARCOAL, SLEEP_MARK, Cmux, CmuxError, is_uuid
from .poller import ensure_poller

FOCUS_STALE_S = 10.0   # cmux answers identify slowly when busy; 3 s made the card flap
FOCUS_WARN_S = 60.0    # say "click-wake unavailable" only after this long without focus updates


def _say(text):
    try:
        sys.stdout.write(text + "\n")
        sys.stdout.flush()
    except OSError:
        pass


def set_tab_title(text):
    """Set the terminal's own title (OSC 2) on this card's tty. The terminal tab is labelled by it:
    the shell titles it with the typed command line (the card line, path and UUID) and never
    resets it, because the card ends in an exec. No cmux call; nothing when stdout is no tty."""
    clean = "".join(c for c in str(text) if c >= " " and c != "\x7f")
    try:
        if sys.stdout.isatty():
            sys.stdout.write("\033]2;%s\007" % clean)
            sys.stdout.flush()
    except (OSError, ValueError):
        pass


def resume_line(rec):
    parts = ["claude", "--resume", rec.get("sid", "")] + list(rec.get("flags") or [])
    return "cd %s && %s" % (shlex.quote(rec.get("cwd") or "."), " ".join(shlex.quote(p) for p in parts))


def drain(fd):
    """Throw away every byte already typed (tty input queue and anything readable now)."""
    if fd is None:
        return
    try:
        if os.isatty(fd):
            termios.tcflush(fd, termios.TCIFLUSH)
    except (OSError, termios.error):
        pass
    try:
        fl = fcntl.fcntl(fd, fcntl.F_GETFL)
    except OSError:
        return
    try:
        fcntl.fcntl(fd, fcntl.F_SETFL, fl | os.O_NONBLOCK)
        while True:
            r, _, _ = select.select([fd], [], [], 0)
            if not r:
                break
            if not os.read(fd, 4096):
                break
    except (OSError, ValueError):
        pass
    finally:
        try:
            fcntl.fcntl(fd, fcntl.F_SETFL, fl)
        except OSError:
            pass


def is_lone_enter(data):
    """A wake key: the chunk is only Enter (\\r or \\n), nothing typed with it."""
    return bool(data) and data.strip(b"\r\n") == b"" and len(data) <= 2


class Card(object):
    def __init__(self, ws, rec, cm):
        self.ws = ws
        self.rec = rec
        self.cm = cm
        self.me = os.getpid()
        self.fd = None
        self.old_tty = None
        self.tick = state.env_float("AGENT_ROW_CARD_TICK_S", 0.3) or 0.3
        self.dwell = state.env_float("AGENT_ROW_DWELL_S", 1.5)
        self.stale_s = state.env_float("AGENT_ROW_FOCUS_STALE_S", FOCUS_STALE_S)
        self.warn_s = state.env_float("AGENT_ROW_FOCUS_WARN_S", FOCUS_WARN_S)

    # ------------------------------------------------------------ terminal
    def tty_on(self):
        try:
            self.fd = sys.stdin.fileno()
        except (AttributeError, ValueError, OSError):
            self.fd = None
            return
        if os.isatty(self.fd):
            try:
                self.old_tty = termios.tcgetattr(self.fd)
                tty.setcbreak(self.fd)          # keys one by one, no echo; Ctrl-C still works
            except termios.error:
                self.old_tty = None

    def tty_off(self):
        # TCSANOW, not TCSADRAIN: cbreak only touched input flags, and on a pty TCSADRAIN blocks
        # until the terminal has read all pending output (a closing or stuck terminal never does).
        if self.fd is not None and self.old_tty is not None:
            try:
                termios.tcsetattr(self.fd, termios.TCSANOW, self.old_tty)
            except termios.error:
                pass
            self.old_tty = None

    # ------------------------------------------------------------ look
    def gray(self):
        set_tab_title(SLEEP_MARK + display_name(self.rec))
        try:
            self.cm.set_color(self.ws, CHARCOAL)
            self.cm.rename(self.ws, SLEEP_MARK + display_name(self.rec))
            self.cm.set_status(self.ws, STATUS_KEY, "sleep")
        except CmuxError:
            _say("(cmux did not take the gray look; the session is asleep anyway)")

    def restore(self, rec):
        try:
            if rec.get("color_before"):
                self.cm.set_color(self.ws, rec["color_before"])
            else:
                self.cm.clear_color(self.ws)
        except CmuxError:
            pass
        try:
            if rec.get("title_custom", True) and rec.get("title_before"):
                self.cm.rename(self.ws, rec["title_before"])
            else:
                self.cm.clear_name(self.ws)
        except CmuxError:
            pass
        try:
            self.cm.clear_status(self.ws, STATUS_KEY)
        except CmuxError:
            pass

    # ------------------------------------------------------------ wake
    def try_wake(self, how):
        """Execs claude on success (never returns). Returns None when refused (keep sleeping),
        or an exit code when the exec failed (the card ends, the row stays asleep)."""
        rec = state.read_row(self.ws) or self.rec
        sid = rec.get("sid")
        if procs.is_live_sid(sid, exclude=[self.me]):
            _say("already running elsewhere: not starting a second copy")
            return None
        self.restore(rec)
        # the tab goes back to the row's own title (what it showed before the sleep)
        set_tab_title(rec.get("title_before") or display_name(rec))
        rec["state"] = "awake"
        rec["card_pid"] = None
        rec["woke_by"] = how
        state.write_row(rec)
        state.clear_asleep(self.ws)
        drain(self.fd)
        self.tty_off()
        claude = os.environ.get("AGENT_ROW_CLAUDE_BIN") or "claude"
        argv = [claude, "--resume", sid] + list(rec.get("flags") or [])
        try:
            os.chdir(rec.get("cwd") or ".")
            _say("waking %s" % display_name(rec))
            os.execvp(claude, argv)
        except OSError:
            pass
        _say("could not start claude; run this to get it back:")
        _say(resume_line(rec))
        rec["state"] = "asleep"
        rec["card_pid"] = None
        state.write_row(rec)
        self.gray()                          # still asleep: the row stays gray
        return 1

    def end_without_wake(self):
        """The card ended and nothing was woken: the row gets its own look back and the record turns
        awake (the owner may start the session by hand). Only while the record is still this card's
        sleep; the stored title, color and title_custom stay for the next sleep."""
        try:
            rec = state.read_row(self.ws) or self.rec
            if rec.get("state") != "asleep" or rec.get("card_pid") not in (None, "", self.me):
                return
            self.restore(rec)
            set_tab_title(rec.get("title_before") or display_name(rec))
            rec["state"] = "awake"
            rec["card_pid"] = None
            state.write_row(rec)
        except OSError:
            pass

    # ------------------------------------------------------------ loop
    def prepare(self):
        """Before the screen is printed: cbreak on, then drain. Anything typed before this is not a
        key; nothing may discard input after the prompt is on screen (cbreak's TCSAFLUSH and the
        drain would eat an Enter typed the instant the prompt appeared)."""
        self.tty_on()
        drain(self.fd)

    def run(self):
        """The wait loop. prepare() has already run; it must not drain again."""
        stdin_open = self.fd is not None
        armed, warned, started = False, False, time.time()
        last_kick = 0.0
        while True:
            ready = False
            if stdin_open:
                try:
                    r, _, _ = select.select([self.fd], [], [], self.tick)
                    ready = bool(r)
                except (OSError, ValueError):
                    stdin_open = False
            else:
                time.sleep(self.tick)
            if ready:
                try:
                    data = os.read(self.fd, 1024)
                except OSError:
                    data = b""
                if not data:
                    stdin_open = False
                elif is_lone_enter(data):
                    res = self.try_wake("enter")
                    if res is not None:
                        return res
            now = time.time()
            f = state.read_focus()
            fresh = f is not None and now - float(f.get("ts") or 0) <= self.stale_s
            if not fresh:
                if now - started > self.stale_s:
                    stale_for = now - max(started, float((f or {}).get("ts") or 0))
                    if not warned and stale_for >= self.warn_s:
                        _say("click-wake is unavailable right now (no focus updates); Enter still wakes")
                        warned = True
                    if now - last_kick > 5.0:
                        ensure_poller()
                        last_kick = now
                continue
            if warned:
                _say("click-wake is back")
                warned = False
            focused = str(f.get("focused") or "").upper()
            if focused != self.ws:
                armed = True
                continue
            if armed and now - float(f.get("since") or now) >= self.dwell:
                res = self.try_wake("click")
                if res is not None:
                    return res
                armed = False                # refused: it must be seen unfocused again first


def cmd_card(ws):
    if not is_uuid(ws):
        sys.stderr.write("usage: palmface-rows card UUID\n")
        return 2
    ws = ws.upper()
    rec = state.read_row(ws)
    me = os.getpid()
    if not rec or rec.get("state") != "asleep":
        _say("no sleeping session for this row")
        return 1
    other = rec.get("card_pid")
    if other and other != me and procs.alive(other) and state.asleep_pid(ws) == other:
        _say("a card is already running for this row")
        return 1
    rec["card_pid"] = me
    rec["slept_at"] = rec.get("slept_at") or state.now_iso()
    rec = state.write_row(rec)
    state.mark_asleep(ws, me)
    card = Card(ws, rec, Cmux())

    def on_signal(signum, frame):
        raise SystemExit(1)

    for sig in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, on_signal)
    card.gray()
    ensure_poller()
    slept = str(rec.get("slept_at") or "")
    try:
        card.prepare()                       # cbreak + drain first: the prompt below is the go signal
        if sys.stdout.isatty():
            sys.stdout.write("\033[3J\033[H\033[2J")   # clear the typed card command and resume text
            sys.stdout.flush()
        _say(SLEEP_MARK + display_name(rec))
        _say("   project: " + (os.path.basename((rec.get("cwd") or "").rstrip("/")) or "?"))
        _say("   slept " + (slept[11:16] if len(slept) >= 16 else slept))
        _say("   Enter or a click wakes it")
        return card.run()
    except (KeyboardInterrupt, SystemExit):
        _say("")
        card.end_without_wake()
        _say("card ended; the session is not running. To get it back: %s" % resume_line(state.read_row(ws) or rec))
        return 1
    finally:
        drain(card.fd)
        card.tty_off()
        state.clear_asleep(ws, only_pid=me)
