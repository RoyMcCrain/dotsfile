import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { setTimeout as sleep } from "node:timers/promises";

const START_SESSION =
  "start new session with options {duration:2, interval:hours, displaySleepAllowed:true}";

export default function awake(pi: ExtensionAPI) {
  const run = async (command: string, args: string[]) => {
    const result = await pi.exec(command, args, { timeout: 10_000 });
    if (result.code !== 0 || result.killed) {
      throw new Error(result.stderr.trim() || `${command} が失敗しました`);
    }
    return result.stdout;
  };

  const tellAmphetamine = (script: string) =>
    run("osascript", ["-e", `tell application "Amphetamine" to ${script}`]);

  const waitForSleepDisabled = async (expected: "0" | "1") => {
    for (let attempt = 0; attempt < 20; attempt++) {
      const settings = await run("pmset", ["-g"]);
      if (settings.match(/SleepDisabled\s+(\d)/)?.[1] === expected) return;
      await sleep(500);
    }
    throw new Error(`SleepDisabled が ${expected} になりませんでした`);
  };

  pi.registerCommand("awake", {
    description: "Amphetamineで2時間、蓋を閉じてもスリープしないようにする",
    handler: async (_args, ctx) => {
      try {
        // 前のセッションの解除が終わる前に始めると、抑止が切れたままになる。
        await tellAmphetamine("end session");
        await waitForSleepDisabled("0");
        await tellAmphetamine(START_SESSION);
        await waitForSleepDisabled("1");
        ctx.ui.notify("2時間、蓋を閉じてもスリープしません。", "info");
      } catch (error) {
        const reason = error instanceof Error ? error.message : String(error);
        ctx.ui.notify(`スリープ抑止を開始できませんでした: ${reason}`, "error");
      }
    },
  });
}
