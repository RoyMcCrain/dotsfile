import { expect, test } from "bun:test";
import awake from "../extensions/awake.ts";

type Handler = (args: string, ctx: unknown) => Promise<void>;

// 実機と同じく、解除が終わる前に開始すると抑止が切れたままになる Amphetamine を模す。
const setup = (options: { active: boolean; broken?: boolean }) => {
  const state = { sleepDisabled: options.active, releasing: false };
  const notices: Array<{ message: string; level: string }> = [];
  const scripts: string[] = [];
  let handler: Handler | undefined;

  const exec = (command: string, args: string[]) => {
    const script = args.join(" ");
    if (command === "pmset") {
      const stdout = ` SleepDisabled\t\t${state.sleepDisabled ? 1 : 0}\n`;
      if (state.releasing) {
        state.sleepDisabled = false;
        state.releasing = false;
      }
      return Promise.resolve({ stdout, stderr: "", code: 0, killed: false });
    }
    scripts.push(script);
    if (options.broken) {
      return Promise.resolve({
        stdout: "",
        stderr: "Can't get application",
        code: 1,
        killed: false,
      });
    }
    if (script.includes("end session")) state.releasing = state.sleepDisabled;
    if (script.includes("start new session") && !state.releasing) {
      state.sleepDisabled = true;
    }
    return Promise.resolve({ stdout: "", stderr: "", code: 0, killed: false });
  };

  awake({
    exec,
    registerCommand: (_name: string, command: { handler: Handler }) => {
      handler = command.handler;
    },
  } as never);

  const run = () =>
    handler!("", {
      ui: {
        notify: (message: string, level: string) =>
          notices.push({ message, level }),
      },
    });
  return { run, state, notices, scripts };
};

for (const active of [false, true]) {
  test(`2時間のスリープ抑止が有効になる (既存セッション: ${active})`, async () => {
    const { run, state, notices, scripts } = setup({ active });

    await run();

    expect(state.sleepDisabled && !state.releasing).toBe(true);
    expect(scripts.at(-1)).toContain("duration:2, interval:hours");
    expect(notices.map(({ level }) => level)).toEqual(["info"]);
  });
}

test("Amphetamine を操作できなければ失敗を知らせる", async () => {
  const { run, notices } = setup({ active: false, broken: true });

  await run();

  expect(notices).toHaveLength(1);
  expect(notices[0].level).toBe("error");
  expect(notices[0].message).toContain("Can't get application");
});
