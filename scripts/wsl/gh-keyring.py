#!/usr/bin/python3
"""Unlock the GNOME Secret Service default collection for WSL gh."""

import fcntl
import os
import subprocess
import sys
from pathlib import Path

try:
    import dbus
except ImportError:
    sys.exit(
        "gh: python3-dbus がありません。sudo apt install python3-dbus を実行してください"
    )

LOGIN_PATH = "/org/freedesktop/secrets/collection/login"
SERVICE_NAME = "org.freedesktop.secrets"


class KeyringError(Exception):
    """Expected failures that can be reported without exposing details."""


def valid_password(password):
    return bool(password and password.strip()) and not any(
        byte in password for byte in b"\r\n\0"
    )


def password_bytes():
    account = os.environ.get("GH_OP_ACCOUNT", "my.1password.com")
    reference = os.environ.get(
        "GH_KEYRING_OP_REF", "op://Personal/WSL GNOME Keyring/password"
    )
    if not reference.startswith("op://") or any(char in reference for char in "\r\n\0"):
        raise KeyringError("1Password の参照先が無効です")
    executable = Path.home() / ".local/bin/op.exe"
    try:
        result = subprocess.run(
            [str(executable), "--account", account, "read", "--no-newline", reference],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            check=True,
        )
    except (OSError, subprocess.CalledProcessError):
        raise KeyringError(
            "1Password から Keyring のパスワードを取得できません"
        ) from None
    password = result.stdout
    if not valid_password(password):
        raise KeyringError("1Password のパスワードは空でない1行の値にしてください")
    return password


def session_bus():
    address = os.environ.get("DBUS_SESSION_BUS_ADDRESS")
    if address:
        return dbus.bus.BusConnection(address)
    runtime = os.environ.get("XDG_RUNTIME_DIR")
    bus_path = Path(runtime) / "bus" if runtime else None
    if bus_path is None or not bus_path.is_socket():
        raise KeyringError(
            "D-Bus セッションがありません。ユーザーバスを起動してください"
        )
    return dbus.bus.BusConnection(f"unix:path={bus_path}")


def login_service(bus):
    obj = bus.get_object(SERVICE_NAME, "/org/freedesktop/secrets")
    if obj.bus_name != bus.get_name_owner("org.gnome.keyring"):
        raise KeyringError("GNOME Keyring 以外の Secret Service は使えません")
    return (
        obj.bus_name,
        dbus.Interface(obj, "org.freedesktop.Secret.Service"),
        dbus.Interface(
            obj, "org.gnome.keyring.InternalUnsupportedGuiltRiddenInterface"
        ),
    )


def aliases(service):
    default = str(service.ReadAlias("default"))
    login = str(service.ReadAlias("login"))
    if default == login == "/":
        return None
    prefix = "/org/freedesktop/secrets/collection/"
    if (
        not default.startswith(prefix)
        or default == prefix + "session"
        or "/" in default[len(prefix) :]
        or (login != "/" and login != default)
    ):
        raise KeyringError(
            "既定コレクションが GNOME Keyring の永続コレクションではありません"
        )
    return default


def is_locked(bus, owner, path):
    obj = bus.get_object(owner, path)
    props = dbus.Interface(obj, "org.freedesktop.DBus.Properties")
    return bool(props.Get("org.freedesktop.Secret.Collection", "Locked"))


def secret_for(service, password):
    _, session_path = service.OpenSession("plain", "")
    return (session_path, dbus.ByteArray(b""), dbus.ByteArray(password), "text/plain")


def create_or_unlock(internal, service, path):
    secret = secret_for(service, password_bytes())
    try:
        if path:
            # --unlock starts another process, so it cannot unlock the running daemon.
            internal.UnlockWithMasterPassword(path, secret)
        else:
            internal.CreateWithMasterPassword(
                {"org.freedesktop.Secret.Collection.Label": "login"}, secret
            )
    except dbus.DBusException as error:
        if error.get_dbus_name() == "org.gnome.keyring.Error.Denied":
            raise KeyringError(
                "解除に失敗しました。既定のキーリングの現在のパスワードを"
                "1Passwordに設定してください。"
            ) from None
        raise


def ensure_keyring(bus):
    owner, service, internal = login_service(bus)
    path = aliases(service)
    if path and not is_locked(bus, owner, path):
        return
    create_or_unlock(internal, service, path)
    expected = path or LOGIN_PATH
    if aliases(service) != expected or is_locked(bus, owner, expected):
        raise KeyringError(
            "GNOME Keyring は解除されていません。パスワードを確認してください"
        )


def prepare():
    runtime = os.environ.get("XDG_RUNTIME_DIR")
    if not runtime or not Path(runtime).is_dir():
        raise KeyringError(
            "XDG_RUNTIME_DIR がありません。ユーザーセッションを確認してください"
        )
    lock_path = Path(runtime) / "gh-keyring.lock"
    fd = os.open(lock_path, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "r+") as lock_file:
        fcntl.flock(lock_file, fcntl.LOCK_EX)
        ensure_keyring(session_bus())


def main():
    try:
        prepare()
    except KeyringError as error:
        sys.exit(f"gh: {error}")
    except (dbus.DBusException, OSError):
        sys.exit("gh: D-Bus または GNOME Keyring を確認または解除できません")


if __name__ == "__main__":
    main()
