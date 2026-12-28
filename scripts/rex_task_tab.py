"""Run a command in a Rex tab while forwarding its original output streams."""

import codecs
import json
import os
import re
import select
import shutil
import signal
import socket
import stat
import subprocess
import sys
import tempfile
import threading
import time

TAB_MODE_ENV = "REX_TASK_LOG"
TAB_FD_ENV = "REX_TASK_LOG_FD"
TAB_MODES = ("events", "plain")
TERMINAL_CONTROL = re.compile(
    r"\x1b\[[0-?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b[@-_]|[\x00-\x08\x0b-\x1f\x7f-\x9f]"
)
MAX_TAB_LINE_BYTES = 4096


def send_json(connection, value):
    connection.sendall(json.dumps(value, separators=(",", ":")).encode() + b"\n")


def receive_json(connection):
    data = bytearray()
    while not data.endswith(b"\n"):
        part = connection.recv(4096)
        if not part:
            raise ConnectionError("bridge disconnected")
        data.extend(part)
    return json.loads(data)


def cancel_worker(signum, frame):
    raise SystemExit(128 + signum)


def group_exists(process):
    process.poll()
    try:
        os.killpg(process.pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def terminate_group(process):
    try:
        os.killpg(process.pid, signal.SIGTERM)
    except ProcessLookupError:
        return
    # Runners may need about 2 seconds to stop their own child process groups.
    deadline = time.monotonic() + 3
    while group_exists(process) and time.monotonic() < deadline:
        time.sleep(0.05)
    if group_exists(process):
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    try:
        process.wait(timeout=1)
    except subprocess.TimeoutExpired:
        pass


def write_all(fd, data):
    view = memoryview(data)
    while view:
        view = view[os.write(fd, view) :]


class TabWriter:
    """Best-effort writer for the Rex tab; each line clears the timer line first."""

    def __init__(self, fd):
        self.fd = fd
        self.failed = False
        self.lock = threading.Lock()

    def line(self, text):
        self.write(f"\r\x1b[2K{TERMINAL_CONTROL.sub('', text)}\n")

    def write(self, text):
        data = text.encode("utf-8", "replace")
        with self.lock:
            if self.failed:
                return
            try:
                write_all(self.fd, data)
            except OSError:
                self.failed = True

    def close(self):
        os.close(self.fd)


def open_tab(mode):
    if mode not in TAB_MODES:
        return None
    try:
        # With stdout closed, the bridge socket can take fd 1; never write tab text to it.
        if stat.S_ISSOCK(os.fstat(1).st_mode):
            return None
        return TabWriter(os.dup(1))
    except OSError:
        return None


class Relay:
    """Copies one child pipe to the parent fd unchanged and to the tab as lines."""

    def __init__(self, source, target_fd, tab):
        self.source = source
        self.target_fd = target_fd
        self.tab = tab
        self.draining = threading.Event()
        self.failed = False
        self.thread = threading.Thread(target=self.run, daemon=True)

    def run(self):
        fd = self.source.fileno()
        decoder = codecs.getincrementaldecoder("utf-8")("replace")
        pending = ""
        try:
            while not self.failed:
                chunk = self.read(fd)
                if not chunk:
                    break
                pending = self.forward(chunk, pending, decoder)
            pending += decoder.decode(b"", final=True)
            if pending:
                self.tab.line(pending)
        finally:
            # Closing the read end makes the child fail on its next write.
            self.source.close()

    def read(self, fd):
        """Return the next chunk, b"" at EOF, or None once draining finds nothing readable."""
        while True:
            ready, _, _ = select.select([fd], [], [], 0.1)
            if ready:
                return os.read(fd, 65536)
            if self.draining.is_set():
                return None

    def forward(self, chunk, pending, decoder):
        try:
            write_all(self.target_fd, chunk)
        except OSError:
            self.failed = True
        *lines, rest = (pending + decoder.decode(chunk)).split("\n")
        for line in lines:
            self.tab.line(line)
        if len(rest.encode("utf-8")) > MAX_TAB_LINE_BYTES:
            self.tab.line(rest)
            return ""
        return rest

    def drain(self):
        # Send the bytes the pipe already holds, then end without waiting for grandchildren.
        self.draining.set()


def relays_alive(relays):
    return any(relay.thread.is_alive() for relay in relays)


def start_relays(process, fds, tab):
    if tab is None:
        return []
    relays = [Relay(process.stderr, fds[1], tab)]
    if process.stdout is not None:
        relays.append(Relay(process.stdout, fds[0], tab))
    for relay in relays:
        relay.thread.start()
    return relays


def wait_and_report(connection, started, next_update):
    ready, _, _ = select.select([connection], [], [], 0.2)
    if ready and not connection.recv(1):
        raise SystemExit(1)
    now = time.monotonic()
    if now < next_update:
        return next_update
    print(f"\r\x1b[2K実行中... {int(now - started)}秒", end="", flush=True)
    return now + 1


def job_code(process, relays):
    # A child that succeeded but lost its output has not succeeded.
    if process.returncode == 0 and any(relay.failed for relay in relays):
        return 1
    return process.returncode


def wait_for_job(process, connection, relays):
    started = time.monotonic()
    print("\r\x1b[2K実行中...", end="", flush=True)
    next_update = started + 1
    while process.poll() is None:
        next_update = wait_and_report(connection, started, next_update)
    for relay in relays:
        relay.drain()
    while relays_alive(relays):
        next_update = wait_and_report(connection, started, next_update)
    code = job_code(process, relays)
    status = "完了" if code == 0 else f"失敗（終了コード {code}）"
    print(f"\r\x1b[2K{status}、経過 {int(time.monotonic() - started)}秒", flush=True)
    return 128 - code if code < 0 else code


def start_process(job, fds, tab, mode):
    received = []

    # Defer cancellation until the worker can clean up the new process group.
    def handler(signum, frame):
        received.append(signum)

    previous_handlers = {
        signum: signal.signal(signum, handler)
        for signum in (signal.SIGHUP, signal.SIGTERM)
    }
    stdout, stderr, pass_fds = fds[0], fds[1], ()
    if tab is not None:
        stdout = subprocess.PIPE if mode == "plain" else fds[0]
        stderr = subprocess.PIPE
    if tab is not None and mode == "events":
        job["env"][TAB_FD_ENV] = str(tab.fd)
        pass_fds = (tab.fd,)
    try:
        process = subprocess.Popen(
            job["argv"],
            cwd=job["cwd"],
            env=job["env"],
            stdin=subprocess.DEVNULL,
            stdout=stdout,
            stderr=stderr,
            start_new_session=True,
            close_fds=True,
            pass_fds=pass_fds,
        )
    except OSError:
        restore_handlers(previous_handlers)
        raise
    return process, received, previous_handlers


def restore_handlers(previous_handlers):
    for signum, handler in previous_handlers.items():
        signal.signal(signum, handler)


def cleanup_worker(fds, process, completed, relays, tab):
    if process is not None and not completed:
        terminate_group(process)
    if relays_alive(relays):
        # A relay blocked on a full parent pipe may still use these fds; process exit closes them.
        return
    for fd in fds:
        os.close(fd)
    if tab is not None:
        tab.close()


def raise_if_cancelled(received):
    if received:
        raise SystemExit(128 + received[0])


def worker(path):
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as connection:
        connection.connect(path)
        connection.sendall(b"R")
        message, fds, *_ = socket.recv_fds(connection, 1, 2)
        if message != b"J" or len(fds) != 2:
            raise RuntimeError("invalid bridge handoff")
        job = receive_json(connection)
        env = job["env"]
        env["REX_BLOCK"] = os.environ["REX_BLOCK"]
        env["PI_REX_TASK_TABS"] = "0"
        mode = env.pop(TAB_MODE_ENV, "")
        env.pop(TAB_FD_ENV, None)
        tab = open_tab(mode)
        process = None
        relays = []
        completed = False
        try:
            try:
                process, received, previous_handlers = start_process(job, fds, tab, mode)
            except OSError as error:
                code = 127 if isinstance(error, FileNotFoundError) else 126
                os.write(fds[1], b"OSError: command could not start\n")
                send_json(connection, {"exit": code})
                return code
            restore_handlers(previous_handlers)
            raise_if_cancelled(received)
            relays = start_relays(process, fds, tab)
            code = wait_for_job(process, connection, relays)
            completed = True
            send_json(connection, {"exit": code})
            return code
        finally:
            cleanup_worker(fds, process, completed, relays, tab)


def bridge_supported():
    return hasattr(socket, "send_fds") and hasattr(socket, "recv_fds")


def launch_available(argv):
    return (
        bridge_supported()
        and bool(os.environ.get("REX_BLOCK"))
        and bool(argv)
        and bool(shutil.which("rex"))
    )


def launch(label, argv):
    if not launch_available(argv):
        return None
    block = os.environ["REX_BLOCK"]
    with tempfile.TemporaryDirectory(prefix="rex-task-", dir="/tmp") as directory:
        os.chmod(directory, 0o700)
        path = os.path.join(directory, "bridge.sock")
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as server:
            server.bind(path)
            os.chmod(path, 0o600)
            server.listen(1)
            server.settimeout(10)
            command = [
                "rex",
                "window",
                "new",
                label,
                "-s",
                block,
                "-c",
                os.getcwd(),
                "--focus=false",
                "--shell=none",
                "--",
                sys.executable,
                "-I",
                os.path.abspath(__file__),
                "--worker",
                path,
            ]
            try:
                started = subprocess.run(
                    command,
                    stdin=subprocess.DEVNULL,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    check=False,
                    timeout=15,
                )
                if started.returncode:
                    code = (
                        128 - started.returncode
                        if started.returncode < 0
                        else started.returncode
                    )
                    print(f"rex window new failed (exit {code})", file=sys.stderr)
                    return code
                connection, _ = server.accept()
                with connection:
                    connection.settimeout(10)
                    if connection.recv(1) != b"R":
                        return 1
                    socket.send_fds(connection, [b"J"], [1, 2])
                    send_json(
                        connection,
                        {"argv": argv, "env": dict(os.environ), "cwd": os.getcwd()},
                    )
                    connection.settimeout(None)
                    result = receive_json(connection).get("exit")
                    return result if isinstance(result, int) else 1
            except subprocess.TimeoutExpired:
                print("Rex task tab startup timed out", file=sys.stderr)
                return 1
            except (OSError, ValueError) as error:
                print(
                    f"Rex task bridge failed: {type(error).__name__}", file=sys.stderr
                )
                return 1


def main():
    signal.signal(signal.SIGHUP, cancel_worker)
    signal.signal(signal.SIGTERM, cancel_worker)
    if len(sys.argv) > 2 and sys.argv[1] == "--worker":
        return worker(sys.argv[2])
    if len(sys.argv) < 5 or sys.argv[1] != "--label" or sys.argv[3] != "--":
        return 2
    argv = sys.argv[4:]
    result = launch(sys.argv[2], argv)
    if result is None:
        env = dict(os.environ)
        env["PI_REX_TASK_TABS"] = "0"
        env.pop(TAB_MODE_ENV, None)
        env.pop(TAB_FD_ENV, None)
        os.execvpe(argv[0], argv, env)
    return result


if __name__ == "__main__":
    raise SystemExit(main())
