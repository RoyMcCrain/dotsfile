"""Run a command in a Rex tab while forwarding its original output streams."""

import json
import os
import select
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time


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


def wait_for_job(process, connection):
    started = time.monotonic()
    print("実行中...", end="", flush=True)
    next_update = started + 1
    while process.poll() is None:
        ready, _, _ = select.select([connection], [], [], 0.2)
        if ready and not connection.recv(1):
            raise SystemExit(1)
        now = time.monotonic()
        if now >= next_update:
            print(f"\r実行中... {int(now - started)}秒", end="", flush=True)
            next_update = now + 1
    code = process.returncode
    status = "完了" if code == 0 else f"失敗（終了コード {code}）"
    print(f"\r{status}、経過 {int(time.monotonic() - started)}秒", flush=True)
    return 128 - code if code < 0 else code


def start_process(job, fds):
    received = []

    # Defer cancellation until the worker can clean up the new process group.
    def handler(signum, frame):
        received.append(signum)

    previous_handlers = {
        signum: signal.signal(signum, handler)
        for signum in (signal.SIGHUP, signal.SIGTERM)
    }
    try:
        process = subprocess.Popen(
            job["argv"],
            cwd=job["cwd"],
            env=job["env"],
            stdin=subprocess.DEVNULL,
            stdout=fds[0],
            stderr=fds[1],
            start_new_session=True,
            close_fds=True,
        )
    except OSError:
        restore_handlers(previous_handlers)
        raise
    return process, received, previous_handlers


def restore_handlers(previous_handlers):
    for signum, handler in previous_handlers.items():
        signal.signal(signum, handler)


def cleanup_worker(fds, process, completed):
    for fd in fds:
        os.close(fd)
    if process is not None and not completed:
        terminate_group(process)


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
        process = None
        completed = False
        try:
            try:
                process, received, previous_handlers = start_process(job, fds)
            except OSError as error:
                code = 127 if isinstance(error, FileNotFoundError) else 126
                os.write(fds[1], b"OSError: command could not start\n")
                send_json(connection, {"exit": code})
                return code
            restore_handlers(previous_handlers)
            raise_if_cancelled(received)
            code = wait_for_job(process, connection)
            completed = True
            send_json(connection, {"exit": code})
            return code
        finally:
            cleanup_worker(fds, process, completed)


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
        os.execvpe(argv[0], argv, env)
    return result


if __name__ == "__main__":
    raise SystemExit(main())
