import { afterEach, describe, spyOn, test } from "bun:test";
import {
  deepEqual as assertEquals,
  ok as assertTrue,
} from "node:assert/strict";
import { setImmediate } from "node:timers/promises";
import codexUsage from "../extensions/codex-usage.ts";
import * as claude from "../lib/claude-usage.ts";
import * as codex from "../lib/codex-usage.ts";
import type { UsageRow } from "../lib/provider-usage.ts";
import catalog from "../model-roles.json" with { type: "json" };
import settings from "../settings.json" with { type: "json" };

type WidgetFactory = (
  tui: unknown,
  theme: { fg: (_style: string, text: string) => string },
) => { render: (width: number) => string[] };

const snapshot = {
  planType: "pro",
  primary: { usedPercent: 18, windowDurationMins: 300 },
  secondary: { usedPercent: 36, windowDurationMins: 10_080 },
};

const claudeRow: UsageRow = {
  provider: "Claude",
  status: "ok",
  windows: [
    { label: "5h", remainingPercent: 77 },
    { label: "7d", remainingPercent: 44 },
  ],
};

// IDs come from the production catalog and settings so the fixture follows renames.
const [opusProvider, ...opusId] = catalog.roles["interactive.claude"].pi.split(
  "/",
);
const opus = { provider: opusProvider, id: opusId.join("/") };
const bootstrap = {
  provider: settings.defaultProvider,
  id: settings.defaultModel,
};

const deferred = <T>() => {
  let resolve!: (value: T) => void;
  const promise = new Promise<T>((res) => {
    resolve = res;
  });
  return { promise, resolve };
};

// Spies on every collector so no test can read credentials or call a network.
const mockCollectors = (
  codexImpl: () => Promise<unknown> = () => Promise.resolve(snapshot),
  claudeImpl: () => Promise<UsageRow> = () => Promise.resolve(claudeRow),
) => ({
  codex: spyOn(codex, "queryCodexUsage").mockImplementation(
    codexImpl as never,
  ),
  claude: spyOn(claude, "queryClaudeUsage").mockImplementation(
    claudeImpl as never,
  ),
  restore() {
    this.codex.mockRestore();
    this.claude.mockRestore();
  },
});

const createFakePi = (
  options: {
    throwOnSetModel?: boolean;
    unregistered?: boolean;
    setModelGate?: Promise<void>;
  } = {},
) => {
  const handlers = new Map<
    string,
    ((_event: unknown, ctx: unknown) => unknown)[]
  >();
  const commands = new Map<string, (args: string, ctx: unknown) => unknown>();
  const widgets = new Map<string, WidgetFactory | string[] | undefined>();
  const notifications: string[] = [];
  const selectedModels: { provider: string; id: string }[] = [];
  const pi = {
    on(type: string, handler: (_event: unknown, ctx: unknown) => unknown) {
      handlers.set(type, [...(handlers.get(type) ?? []), handler]);
    },
    registerCommand(
      name: string,
      spec: { handler: (args: string, ctx: unknown) => unknown },
    ) {
      commands.set(name, spec.handler);
    },
    setModel(model: { provider: string; id: string }) {
      selectedModels.push(model);
      if (options.throwOnSetModel) {
        return Promise.reject(new Error("setModel failed"));
      }
      return (options.setModelGate ?? Promise.resolve()).then(() => true);
    },
  };
  const createCtx = ({
    provider,
    model = provider ? { provider, id: "test-model" } : undefined,
    mode = "tui",
    entries = [],
    scoped = false,
  }: {
    provider?: string;
    model?: { provider: string; id: string };
    mode?: string;
    entries?: { type: string }[];
    scoped?: boolean;
  } = {}) => ({
    hasUI: mode === "tui",
    mode,
    model,
    scopedModels: scoped ? [{ model: bootstrap }] : [],
    sessionManager: { getEntries: () => entries },
    modelRegistry: {
      isUsingOAuth: () => false,
      find: (provider: string, id: string) =>
        options.unregistered ? undefined : { provider, id },
    },
    ui: {
      setStatus: () => {},
      setWidget: (
        key: string,
        value: WidgetFactory | string[] | undefined,
      ) => widgets.set(key, value),
      notify: (message: string) => notifications.push(message),
      theme: { fg: (_style: string, text: string) => text },
    },
  });
  const dispatch = async (
    type: string,
    ctx: unknown,
    event: Record<string, unknown> = {},
  ) => {
    for (const handler of handlers.get(type) ?? []) await handler(event, ctx);
  };
  const run = async (name: string, ctx: unknown) =>
    await commands.get(name)?.("", ctx);
  const renderWidget = (width = 120) => {
    const widget = widgets.get("codex-usage");
    if (typeof widget !== "function") return [];
    return widget(undefined, { fg: (_style, text) => text }).render(width);
  };
  return {
    pi,
    widgets,
    notifications,
    selectedModels,
    createCtx,
    dispatch,
    run,
    renderWidget,
  };
};

test("widget shows every provider row regardless of the selected model", async () => {
  // Arrange
  const fake = createFakePi();
  const collectors = mockCollectors();
  try {
    codexUsage(fake.pi as never);

    // Act
    await fake.dispatch(
      "session_start",
      fake.createCtx({ provider: "anthropic" }),
    );
    await setImmediate();

    // Assert
    const lines = fake.renderWidget();
    assertEquals(lines.length, 1);
    assertTrue(
      lines[0]?.includes(
        "Codex 残り: 5h 82% · 7d 64% │ Claude 残り: 7d 44%",
      ),
    );
    assertTrue(!lines[0]?.includes("Claude 残り: 5h 77%"));
  } finally {
    collectors.restore();
  }
});

test("automatic Codex failure shows unavailable, keeps Claude, and respects the cooldown", async () => {
  // Arrange
  const fake = createFakePi();
  let fail = false;
  const collectors = mockCollectors(
    () =>
      fail
        ? Promise.reject(new Error("codex down"))
        : Promise.resolve(snapshot),
  );
  const now = spyOn(Date, "now").mockReturnValue(1_000_000);
  try {
    codexUsage(fake.pi as never);
    const ctx = fake.createCtx({ provider: "openai" });
    await fake.dispatch("session_start", ctx);
    await setImmediate();
    assertTrue(fake.renderWidget().join("\n").includes("Codex 残り: 5h 82%"));

    // Act & Assert
    now.mockReturnValue(1_300_000);
    fail = true;
    await fake.dispatch("agent_settled", ctx);
    await setImmediate();
    const failed = fake.renderWidget().join("\n");
    assertTrue(failed.includes("Codex 残り: 取得失敗"));
    assertTrue(!failed.includes("Codex 残り: 5h 82%"));
    assertTrue(failed.includes("Claude 残り: 7d 44%"));
    assertTrue(!failed.includes("5h 77%"));
    assertEquals(collectors.codex.mock.calls.length, 2);

    now.mockReturnValue(1_599_999);
    await fake.dispatch("agent_settled", ctx);
    await setImmediate();
    assertEquals(collectors.codex.mock.calls.length, 2);
    const cooling = fake.renderWidget().join("\n");
    assertTrue(cooling.includes("Codex 残り: 取得失敗"));
    assertTrue(!cooling.includes("Codex 残り: 5h 82%"));

    now.mockReturnValue(1_600_000);
    await fake.dispatch("agent_settled", ctx);
    assertEquals(collectors.codex.mock.calls.length, 3);
  } finally {
    now.mockRestore();
    collectors.restore();
  }
});

test("automatic refreshes respect the cooldown while manual refresh bypasses it", async () => {
  // Arrange
  const fake = createFakePi();
  const collectors = mockCollectors();
  const now = spyOn(Date, "now").mockReturnValue(1_000_000);
  try {
    codexUsage(fake.pi as never);
    const ctx = fake.createCtx({ provider: "openai" });
    await fake.dispatch("session_start", ctx);
    await setImmediate();

    // Act & Assert
    now.mockReturnValue(1_299_999);
    await fake.dispatch("agent_settled", ctx);
    assertEquals(collectors.codex.mock.calls.length, 1);

    now.mockReturnValue(1_300_000);
    await fake.dispatch("agent_settled", ctx);
    assertEquals(collectors.codex.mock.calls.length, 2);

    await fake.run("usage", ctx);
    assertEquals(collectors.codex.mock.calls.length, 3);
  } finally {
    now.mockRestore();
    collectors.restore();
  }
});

test("in-flight automatic events coalesce without aborting the refresh", async () => {
  // Arrange
  const fake = createFakePi();
  const pending = deferred<typeof snapshot>();
  const collectors = mockCollectors(() => pending.promise);
  const now = spyOn(Date, "now").mockReturnValue(1_000_000);
  try {
    codexUsage(fake.pi as never);
    const ctx = fake.createCtx();
    await fake.dispatch("session_start", ctx);
    now.mockReturnValue(1_300_000);

    // Act
    await fake.dispatch("model_select", ctx);
    await fake.dispatch("agent_settled", ctx);
    pending.resolve(snapshot);
    await setImmediate();

    // Assert
    assertEquals(collectors.codex.mock.calls.length, 1);
    assertEquals(collectors.codex.mock.calls[0]?.[0]?.signal?.aborted, false);
    assertTrue(fake.renderWidget().join("\n").includes("Codex 残り: 5h 82%"));
  } finally {
    now.mockRestore();
    collectors.restore();
  }
});

test("manual refresh supersedes automatic work and stale results cannot overwrite it", async () => {
  // Arrange
  const fake = createFakePi();
  const automatic = deferred<typeof snapshot>();
  const manual = deferred<typeof snapshot>();
  const collectors = mockCollectors(
    () => (collectors.codex.mock.calls.length === 1
      ? automatic.promise
      : manual.promise),
  );
  try {
    codexUsage(fake.pi as never);
    const ctx = fake.createCtx();
    await fake.dispatch("session_start", ctx);

    // Act
    const command = fake.run("usage", ctx);
    manual.resolve({
      ...snapshot,
      primary: { usedPercent: 80, windowDurationMins: 300 },
    });
    await command;
    automatic.resolve(snapshot);
    await setImmediate();

    // Assert
    assertEquals(collectors.codex.mock.calls[0]?.[0]?.signal?.aborted, true);
    assertTrue(fake.renderWidget().join("\n").includes("Codex 残り: 5h 20%"));
  } finally {
    collectors.restore();
  }
});

test("session shutdown cancels in-flight work and clears the widget", async () => {
  // Arrange
  const fake = createFakePi();
  const pending = deferred<typeof snapshot>();
  const collectors = mockCollectors(() => pending.promise);
  try {
    codexUsage(fake.pi as never);
    const ctx = fake.createCtx();
    await fake.dispatch("session_start", ctx);

    // Act
    await fake.dispatch("session_shutdown", ctx);
    pending.resolve(snapshot);
    await setImmediate();

    // Assert
    assertEquals(collectors.codex.mock.calls[0]?.[0]?.signal?.aborted, true);
    assertEquals(fake.widgets.get("codex-usage"), undefined);
  } finally {
    collectors.restore();
  }
});

test("a non-TUI trigger cancels pending TUI work without repopulating the widget", async () => {
  const fake = createFakePi();
  const pending = deferred<typeof snapshot>();
  const collectors = mockCollectors(() => pending.promise);
  try {
    codexUsage(fake.pi as never);
    await fake.dispatch("session_start", fake.createCtx());

    await fake.dispatch("agent_settled", fake.createCtx({ mode: "print" }));
    pending.resolve(snapshot);
    await setImmediate();

    assertEquals(collectors.codex.mock.calls[0]?.[0]?.signal?.aborted, true);
    assertEquals(
      fake.renderWidget().join("\n").includes("Codex 残り: 5h 82%"),
      false,
    );
  } finally {
    collectors.restore();
  }
});

test("a non-TUI usage command cancels pending TUI work", async () => {
  const fake = createFakePi();
  const pending = deferred<typeof snapshot>();
  const collectors = mockCollectors(() => pending.promise);
  try {
    codexUsage(fake.pi as never);
    await fake.dispatch("session_start", fake.createCtx());

    await fake.run("usage", fake.createCtx({ mode: "print" }));
    pending.resolve(snapshot);
    await setImmediate();

    assertEquals(collectors.codex.mock.calls[0]?.[0]?.signal?.aborted, true);
    assertEquals(
      fake.renderWidget().join("\n").includes("Codex 残り: 5h 82%"),
      false,
    );
  } finally {
    collectors.restore();
  }
});

test("non-TUI sessions perform no collection", async () => {
  // Arrange
  const fake = createFakePi();
  const collectors = mockCollectors();
  try {
    codexUsage(fake.pi as never);

    // Act
    await fake.dispatch("session_start", fake.createCtx({ mode: "print" }));
    await fake.run("usage", fake.createCtx({ mode: "print" }));

    // Assert
    assertEquals(collectors.codex.mock.calls.length, 0);
    assertEquals(collectors.claude.mock.calls.length, 0);
  } finally {
    collectors.restore();
  }
});

test("codex-usage alias runs the same all-provider refresh", async () => {
  // Arrange
  const fake = createFakePi();
  const collectors = mockCollectors();
  try {
    codexUsage(fake.pi as never);

    // Act
    await fake.run("codex-usage", fake.createCtx());
    await setImmediate();

    // Assert
    assertEquals(collectors.codex.mock.calls.length, 1);
    assertEquals(collectors.claude.mock.calls.length, 1);
    assertTrue(fake.renderWidget().join("\n").includes("Claude 残り"));
  } finally {
    collectors.restore();
  }
});

// ---- Startup model choice ----

type CtxOptions = {
  mode?: string;
  scoped?: boolean;
  entries?: { type: string }[];
  model?: { provider: string; id: string };
};
type FakeOptions = Parameters<typeof createFakePi>[0];
type StartOptions = {
  codex?: Promise<unknown>;
  claude?: Promise<UsageRow>;
  reason?: string;
  args?: string[];
  ctx?: CtxOptions;
  fake?: FakeOptions;
};

const unknownSnapshot = { planType: "pro" };
const zeroSnapshot = {
  primary: { usedPercent: 100, windowDurationMins: 300 },
  secondary: { usedPercent: 100, windowDurationMins: 10_080 },
};
const claudeUnknown = (): UsageRow => ({
  provider: "Claude",
  status: "unknown",
});
const claudeSevenDayOnly = (sevenDay: number): UsageRow => ({
  provider: "Claude",
  status: "ok",
  windows: [{ label: "7d", remainingPercent: sevenDay }],
});
const claudeFiveHourOnly = (fiveHour: number): UsageRow => ({
  provider: "Claude",
  status: "ok",
  windows: [{ label: "5h", remainingPercent: fiveHour }],
});
const claudeWith = (fiveHour: number, sevenDay: number): UsageRow => ({
  provider: "Claude",
  status: "ok",
  windows: [
    { label: "5h", remainingPercent: fiveHour },
    { label: "7d", remainingPercent: sevenDay },
  ],
});

describe("startup model choice", () => {
  const argv = process.argv;
  let spies: ReturnType<typeof mockCollectors> | undefined;
  const restore = () => {
    spies?.restore();
    spies = undefined;
  };

  afterEach(() => {
    restore();
    process.argv = argv;
  });

  // One startup from the bootstrap; returns the fake and the start context.
  const start = async (options: StartOptions = {}) => {
    const {
      codex = Promise.resolve(snapshot),
      claude = Promise.resolve(claudeWith(90, 80)),
      reason = "startup",
      args = [],
      ctx = {},
      fake: fakeOptions = {},
    } = options;
    restore();
    const fake = createFakePi(fakeOptions);
    spies = mockCollectors(() => codex, () => claude);
    codexUsage(fake.pi as never);
    process.argv = ["pi", "pi-script", ...args];
    const startCtx = fake.createCtx({ model: bootstrap, ...ctx });
    await fake.dispatch("session_start", startCtx, { reason });
    await setImmediate();
    return { fake, ctx: startCtx };
  };

  test("startup compares only weekly remaining quota, regardless of window order", async () => {
    const weeklyFirst = {
      primary: snapshot.secondary,
      secondary: zeroSnapshot.primary,
    };
    const cases: [codex: unknown, claude: UsageRow, switches: boolean][] = [
      [snapshot, claudeWith(30, 90), true],
      [weeklyFirst, claudeWith(90, 50), false],
      [snapshot, claudeWith(90, 64), false],
      [{ primary: snapshot.primary }, claudeWith(10, 40), true],
      // Known positive beats unknown; unknown beats a known zero.
      [unknownSnapshot, claudeWith(10, 40), true],
      [zeroSnapshot, claudeUnknown(), true],
      // Both unknown and both zero keep the bootstrap.
      [unknownSnapshot, claudeUnknown(), false],
      [zeroSnapshot, claudeWith(0, 0), false],
      // A 7d-only row is compared by its weekly window; a 5h-only row is unknown.
      [snapshot, claudeSevenDayOnly(70), true],
      [snapshot, claudeFiveHourOnly(90), false],
    ];
    for (const [codex, claude, switches] of cases) {
      const { fake } = await start({
        codex: Promise.resolve(codex),
        claude: Promise.resolve(claude),
      });

      assertEquals(fake.selectedModels, switches ? [opus] : []);
    }
  });

  test("a weekly quota expiring within 48 hours is preferred unless both are", async () => {
    const hoursFromNow = (hours: number) => Date.now() / 1000 + hours * 3600;
    const cases: [
      claude: [remaining: number, hours: number],
      codex: [remaining: number, hours: number],
      switches: boolean,
    ][] = [
      [[40, 36], [80, 72], true],
      [[90, 72], [40, 36], false],
      [[40, 36], [80, 36], false],
      [[80, 36], [40, 36], true],
    ];
    for (const [claudeQuota, codexQuota, switches] of cases) {
      const { fake } = await start({
        claude: Promise.resolve<UsageRow>({
          provider: "Claude",
          status: "ok",
          windows: [{
            label: "7d",
            remainingPercent: claudeQuota[0],
            resetsAt: hoursFromNow(claudeQuota[1]),
          }],
        }),
        codex: Promise.resolve({
          primary: {
            usedPercent: 100 - codexQuota[0],
            windowDurationMins: 10_080,
            resetsAt: hoursFromNow(codexQuota[1]),
          },
        }),
      });
      assertEquals(fake.selectedModels, switches ? [opus] : []);
    }
  });

  test("an expiring weekly quota is not preferred while its 5h window is exhausted", async () => {
    const { fake } = await start({
      claude: Promise.resolve<UsageRow>({
        provider: "Claude",
        status: "ok",
        windows: [
          { label: "5h", remainingPercent: 0 },
          {
            label: "7d",
            remainingPercent: 40,
            resetsAt: Date.now() / 1000 + 3600,
          },
        ],
      }),
    });
    assertEquals(fake.selectedModels, []);
  });

  test("blocked starts keep the bootstrap, while allowed variants still switch", async () => {
    const cases: [options: StartOptions, switches: boolean][] = [
      [{ args: ["--model", "x"] }, false],
      [{ args: ["--models=x"] }, false],
      [{ args: ["--provider", "x"] }, false],
      [{ args: ["--api-key", "x"] }, false],
      [{ args: ["--resume"] }, false],
      [{ args: ["-c"] }, false],
      [{ args: ["--session=x"] }, false],
      [{ args: ["--fork"] }, false],
      [{ reason: "resume" }, false],
      [{ reason: "fork" }, false],
      [{ reason: "reload" }, false],
      [{ ctx: { mode: "print" } }, false],
      [{ ctx: { scoped: true } }, false],
      [{ ctx: { entries: [{ type: "message" }] } }, false],
      [{ ctx: { model: { provider: "dummy", id: "unrelated" } } }, false],
      [{ reason: "new", args: ["--resume"] }, true],
      [{ args: ["--", "--model", "x"] }, true],
      [
        {
          ctx: {
            entries: [{ type: "model_change" }, {
              type: "thinking_level_change",
            }],
          },
        },
        true,
      ],
    ];
    for (const [options, switches] of cases) {
      const { fake } = await start(options);

      assertEquals(fake.selectedModels, switches ? [opus] : []);
    }
  });

  test("manual changes, agent start, shutdown, and manual refresh cancel the pending choice", async () => {
    for (
      const trigger of [
        "model_select",
        "agent_start",
        "session_shutdown",
        "usage",
      ]
    ) {
      const pending = deferred<UsageRow>();
      const { fake, ctx } = await start({ claude: pending.promise });
      if (trigger === "usage") {
        spies?.claude.mockImplementation(() =>
          Promise.resolve(claudeWith(10, 10))
        );
      }

      await (trigger === "usage"
        ? fake.run(trigger, ctx)
        : fake.dispatch(trigger, ctx));
      pending.resolve(claudeWith(90, 80));
      await setImmediate();

      assertEquals(fake.selectedModels, []);
    }
  });

  test("an early input waits for the valid startup choice before it runs", async () => {
    // Arrange
    const pending = deferred<UsageRow>();
    const modelSet = deferred<void>();
    const { fake } = await start({
      claude: pending.promise,
      fake: { setModelGate: modelSet.promise },
    });
    let settled = false;

    // Act
    const input = fake.dispatch("input", fake.createCtx({ model: bootstrap }))
      .then(() => {
        settled = true;
      });
    await setImmediate();
    const waitingForQuota = !settled;
    pending.resolve(claudeWith(90, 80));
    await setImmediate();
    const waitingForSwitch = !settled;
    modelSet.resolve();
    await input;

    // Assert
    assertTrue(waitingForQuota);
    assertTrue(waitingForSwitch);
    assertEquals(fake.selectedModels, [opus]);
  });

  test("a manual model change releases a waiting input before stale startup queries", async () => {
    // Arrange
    const pending = deferred<UsageRow>();
    const { fake, ctx } = await start({ claude: pending.promise });
    let settled = false;
    void fake.dispatch("input", ctx).then(() => {
      settled = true;
    });
    await setImmediate();
    assertEquals(settled, false);

    // Act
    await fake.dispatch("model_select", ctx);
    await setImmediate();
    const releasedBeforeQuery = settled;
    pending.resolve(claudeWith(90, 80));
    await setImmediate();

    // Assert
    assertTrue(releasedBeforeQuery);
    assertEquals(fake.selectedModels, []);
  });

  test("a failed lookup or switch keeps the bootstrap and the widget", async () => {
    const cases: [fake: FakeOptions, selected: (typeof opus)[]][] = [
      [{ throwOnSetModel: true }, [opus]],
      [{ unregistered: true }, []],
    ];
    for (const [fake, selected] of cases) {
      const started = await start({ fake });

      assertEquals(started.fake.selectedModels, selected);
      assertTrue(started.fake.renderWidget().join("\n").includes("Codex 残り"));
    }
  });

  test("later refreshes never switch the model", async () => {
    const { fake, ctx } = await start({
      claude: Promise.resolve(claudeWith(10, 10)),
    });
    spies?.claude.mockImplementation(() => Promise.resolve(claudeWith(90, 90)));

    await fake.run("usage", ctx);
    await setImmediate();

    assertEquals(spies?.claude.mock.calls.length, 2);
    assertEquals(fake.selectedModels, []);
  });
});
