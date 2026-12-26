import dbus from "@homebridge/dbus-native";

const [mode, collection, socket, destination] = process.argv.slice(2);
if (
  !mode || !collection || !socket || !destination ||
  !/^\/(?:[A-Za-z0-9_]+\/)*[A-Za-z0-9_]+$/.test(collection) ||
  !/^:[0-9]+\.[0-9]+$/.test(destination) || !socket.startsWith("/")
) {
  console.error("Keyring の引数が無効です");
  process.exit(1);
}
const password = await Bun.stdin.bytes();
if (
  password.length < 2 || password[password.length - 1] !== 0 ||
  password.slice(0, -1).some((b) => b === 0 || b === 10 || b === 13) ||
  !new TextDecoder().decode(password.slice(0, -1)).trim()
) {
  console.error("1Password のパスワードは空でない1行の値にしてください");
  process.exit(1);
}
const secret = password.slice(0, -1);
const timer = setTimeout(() => process.exit(1), 15_000);
const bus = (dbus as typeof dbus & {
  sessionBus: (
    options: { socket: string; authMethods: string[] },
  ) => ReturnType<typeof dbus.systemBus>;
}).sessionBus({ socket, authMethods: ["EXTERNAL"] });
bus.connection.on("error", () => process.exit(1));
const invoke = (
  path: string,
  iface: string,
  member: string,
  signature: string,
  body: unknown[],
) =>
  new Promise<unknown[]>((resolve, reject) => {
    bus.invoke(
      { destination, path, interface: iface, member, signature, body },
      (error: unknown, ...values: unknown[]) =>
        error ? reject(error) : resolve(values),
    );
  });
try {
  const root = "/org/freedesktop/secrets";
  const opened = await invoke(
    root,
    "org.freedesktop.Secret.Service",
    "OpenSession",
    "sv",
    ["plain", ["s", ""]],
  );
  const session = opened[1];
  if (
    typeof session !== "string" ||
    !/^\/(?:[A-Za-z0-9_]+\/)*[A-Za-z0-9_]+$/.test(session)
  ) throw new Error();
  const payload = [session, new Uint8Array(), secret, "text/plain"];
  if (mode === "create") {
    await invoke(
      root,
      "org.gnome.keyring.InternalUnsupportedGuiltRiddenInterface",
      "CreateWithMasterPassword",
      "a{sv}(oayays)",
      [[["org.freedesktop.Secret.Collection.Label", ["s", "login"]]], payload],
    );
  } else if (mode === "unlock") {
    await invoke(
      root,
      "org.gnome.keyring.InternalUnsupportedGuiltRiddenInterface",
      "UnlockWithMasterPassword",
      "o(oayays)",
      [collection, payload],
    );
  } else throw new Error();
} catch {
  console.error("GNOME Keyring の操作に失敗しました");
  process.exit(1);
} finally {
  clearTimeout(timer);
  bus.connection.stream.end();
}
