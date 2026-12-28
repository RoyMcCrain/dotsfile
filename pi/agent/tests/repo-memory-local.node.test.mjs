import assert from "node:assert/strict";
import * as realCrypto from "node:crypto";
import * as realFs from "node:fs";
import * as realFsPromises from "node:fs/promises";
import { stripTypeScriptTypes } from "node:module";
import { tmpdir } from "node:os";
import * as realPath from "node:path";
import { test } from "node:test";
import vm from "node:vm";
import { fileURLToPath, pathToFileURL } from "node:url";

const { basename, dirname, join, resolve } = realPath;
const { existsSync, mkdirSync, readFileSync } = realFs;
const { mkdir, mkdtemp, readFile, rm, writeFile } = realFsPromises;

const repoRoot = resolve(dirname(fileURLToPath(import.meta.url)), "../../..");
const extensionPath = resolve(
  repoRoot,
  "pi/agent/extensions/repo-memory-local.ts",
);
const extensionSource = stripTypeScriptTypes(
  readFileSync(extensionPath, "utf8"),
);

const memoryPathFor = (repoDir, homeDir) => {
  const base = basename(repoDir) || "repo";
  const safe = base.replace(/[^a-zA-Z0-9._-]/g, "_").slice(0, 80) || "repo";
  const hash = realCrypto.createHash("sha256").update(repoDir).digest("hex")
    .slice(0, 12);
  return join(
    homeDir,
    ".local",
    "state",
    "pi-repo-memory",
    `${safe}-${hash}`,
    "memory.md",
  );
};

const savedMemoryText = (curated) =>
  curated.endsWith("\n") ? curated : `${curated}\n`;

const defaultCurated = "## general\n- consolidated note\n";

/** @param {string} homeDir @param {{ unlink?: Function; writeFile?: Function }} [hooks] */
const loadExtension = async (homeDir, hooks = {}) => {
  const context = vm.createContext({ console, process, Buffer });
  const unlink = hooks.unlink ?? realFsPromises.unlink.bind(realFsPromises);
  const writeFileHook = hooks.writeFile ??
    realFsPromises.writeFile.bind(realFsPromises);
  const Type = {
    Object: (p) => ({ type: "object", properties: p }),
    Optional: (s) => ({ ...s, optional: true }),
    String: (o) => ({ type: "string", ...o }),
  };
  const linked = {
    "node:crypto": { createHash: realCrypto.createHash },
    "node:fs": { existsSync },
    "node:fs/promises": {
      appendFile: realFsPromises.appendFile.bind(realFsPromises),
      chmod: realFsPromises.chmod.bind(realFsPromises),
      mkdir: realFsPromises.mkdir.bind(realFsPromises),
      readFile: realFsPromises.readFile.bind(realFsPromises),
      writeFile: writeFileHook,
      unlink,
    },
    "node:os": { homedir: () => homeDir },
    "node:path": { basename, join, resolve },
    typebox: { Type },
  };

  const mod = new vm.SourceTextModule(extensionSource, {
    context,
    identifier: pathToFileURL(extensionPath).href,
  });
  await mod.link(async (specifier) => {
    const exports = linked[specifier];
    if (!exports) throw new Error(`unexpected import: ${specifier}`);
    const names = Object.keys(exports);
    const stub = new vm.SyntheticModule(names, () => {
      for (const name of names) stub.setExport(name, exports[name]);
    }, { context, identifier: specifier });
    await stub.link(() => {});
    await stub.evaluate();
    return stub;
  });
  await mod.evaluate();
  return mod.namespace.default;
};

const wirePi = (extension, repoDir) => {
  const tools = new Map();
  const commands = new Map();
  const handlers = new Map();
  const pi = {
    on(event, handler) {
      const list = handlers.get(event) ?? [];
      list.push(handler);
      handlers.set(event, list);
    },
    registerTool(tool) {
      tools.set(tool.name, tool);
    },
    registerCommand(name, command) {
      commands.set(name, command);
    },
  };
  extension(pi);
  return {
    tools,
    commands,
    sessionStart: async () => {
      for (const h of handlers.get("session_start") ?? []) {
        await h({}, { cwd: repoDir });
      }
    },
    indexPrompt: async (base = "base") => {
      for (const h of handlers.get("before_agent_start") ?? []) {
        const r = await h({ systemPrompt: base });
        if (r?.systemPrompt) return r.systemPrompt;
      }
      return base;
    },
  };
};

// The default model reply; tests pass `complete` to return a different assistant message.
const defaultComplete = () =>
  Promise.resolve({ content: [{ type: "text", text: defaultCurated }] });

/** Mirrors ctx.modelRegistry.streamSimple(): returns a stream whose result() is the message. */
const registryFor = (complete = defaultComplete) => ({
  streamSimple: () => ({ result: () => complete() }),
});

const baseCtx = (overrides = {}) => ({
  hasUI: false,
  model: { id: "test-model" },
  modelRegistry: registryFor(),
  ui: { notify() {}, confirm: () => Promise.resolve(true) },
  ...overrides,
});

const review = (pi, ctx = baseCtx()) =>
  pi.tools.get("review_memory").execute("", {}, undefined, undefined, ctx);

const reviewWithUi = async (pi, uiCtx) => {
  const notifications = [];
  const ctx = uiCtx({
    ui: {
      notify: (message, level = "info") =>
        notifications.push({ message, level }),
    },
  });
  const result = await review(pi, ctx);
  return { result, notifications };
};

/** @param {{ memory?: string; backup?: string; hooks?: object; failMemoryWrite?: boolean }} [opts] */
const setup = async (opts = {}) => {
  const root = await mkdtemp(join(tmpdir(), "pi-repo-mem-"));
  const home = join(root, "home");
  const repo = join(root, "repo");
  mkdirSync(home, { recursive: true });
  mkdirSync(join(repo, ".git"), { recursive: true });

  const memoryPath = memoryPathFor(repo, home);
  if (opts.memory !== undefined || opts.backup !== undefined) {
    await mkdir(dirname(memoryPath), { recursive: true });
    if (opts.memory !== undefined) {
      await writeFile(memoryPath, opts.memory, "utf8");
    }
    if (opts.backup !== undefined) {
      await writeFile(`${memoryPath}.bak`, opts.backup, "utf8");
    }
  }

  const hooks = { ...opts.hooks };
  if (opts.failMemoryWrite) {
    hooks.writeFile = (path, data, options) =>
      String(path) === memoryPath
        ? Promise.reject(new Error("mock memory write failed"))
        : realFsPromises.writeFile(path, data, options);
  }

  const pi = wirePi(await loadExtension(home, hooks), repo);
  await pi.sessionStart();
  const modelRegistry = registryFor(hooks.complete);

  const notifications = [];
  const uiCtx = (extra = {}) => {
    const { ui: extraUi, ...rest } = extra;
    return baseCtx({
      hasUI: true,
      modelRegistry,
      ui: {
        notify: (message, level = "info") =>
          notifications.push({ message, level }),
        confirm: () => Promise.resolve(true),
        ...extraUi,
      },
      ...rest,
    });
  };
  const ctx = (extra = {}) => baseCtx({ modelRegistry, ...extra });

  return { root, memoryPath, pi, notifications, uiCtx, ctx };
};

test("review_memory success removes backup, updates memory and index", async (t) => {
  const original =
    "- 2020-01-01T00:00:00.000Z [t] first note\n- 2020-01-01T00:00:00.000Z [t] second note\n";
  const curated = "## general\n- consolidated note\n";
  const { root, memoryPath, pi, ctx } = await setup({
    memory: original,
    hooks: {
      complete: () =>
        Promise.resolve({ content: [{ type: "text", text: curated }] }),
    },
  });
  t.after(() => rm(root, { recursive: true, force: true }));

  assert.match(await pi.indexPrompt(), /2 notes saved/);
  const text = (await review(pi, ctx())).content[0].text;
  assert.match(text, /2 → 1 notes/);
  assert.match(text, /Temporary \.bak backup removed after successful save\./);
  assert.doesNotMatch(text, /backup was kept|Failed/i);
  assert.equal(await readFile(memoryPath, "utf8"), savedMemoryText(curated));
  assert.equal(existsSync(`${memoryPath}.bak`), false);
  assert.match(await pi.indexPrompt(), /1 notes saved/);
});

test("review_memory calls the active model through ctx.modelRegistry", async (t) => {
  // pi-ai/compat cannot see providers added by extensions (e.g. claude-code-stream-json),
  // so the call must go through the registry with the active model.
  const calls = [];
  const { root, memoryPath, pi } = await setup({ memory: "- first note\n- second note\n" });
  t.after(() => rm(root, { recursive: true, force: true }));
  const model = { id: "extension-model", api: "claude-code-stream-json" };
  const ctx = baseCtx({
    model,
    modelRegistry: {
      streamSimple: (calledModel, context) => {
        calls.push({ calledModel, context });
        return { result: () => Promise.resolve({ content: [{ type: "text", text: "## general\n- one\n" }] }) };
      },
    },
  });

  const text = (await review(pi, ctx)).content[0].text;

  assert.match(text, /2 → 1 notes/);
  assert.equal(calls.length, 1);
  assert.equal(calls[0].calledModel, model);
  assert.match(calls[0].context.messages[0].content[0].text, /first note/);
  assert.equal(await readFile(memoryPath, "utf8"), "## general\n- one\n");
});

test("remember skips duplicate after review_memory consolidation", async (t) => {
  const curated = "## testing\n- Use Bun for tests.\n";
  const { root, memoryPath, pi, ctx } = await setup({
    memory: "- 2020-01-01T00:00:00.000Z [testing] Use Bun for tests.\n",
    hooks: {
      complete: () => Promise.resolve({ content: [{ type: "text", text: curated }] }),
    },
  });
  t.after(() => rm(root, { recursive: true, force: true }));

  await review(pi, ctx());
  const consolidated = await readFile(memoryPath, "utf8");
  const result = await pi.tools.get("remember").execute(
    "",
    { note: "Use Bun for tests.", topic: "testing" },
    undefined,
    undefined,
    baseCtx(),
  );

  assert.equal(result.content[0].text, "Already remembered.");
  assert.equal(await readFile(memoryPath, "utf8"), consolidated);
});

for (const memory of [
  "- 2020-01-01T00:00:00.000Z [testing] Use Bun for tests.\n",
  "- 2020-01-01T00:00:00.000Z Use Bun for tests.\n",
]) {
  test(`remember deduplicates existing writer format: ${memory.includes("[testing]") ? "topic" : "no topic"}`, async (t) => {
    const { root, memoryPath, pi } = await setup({ memory });
    t.after(() => rm(root, { recursive: true, force: true }));
    const result = await pi.tools.get("remember").execute(
      "", { note: "Use Bun for tests." }, undefined, undefined, baseCtx(),
    );
    assert.equal(result.content[0].text, "Already remembered.");
    assert.equal(await readFile(memoryPath, "utf8"), memory);
  });
}

test("remember saves a distinct note when it is only a substring match", async (t) => {
  const memory = "## testing\n- Use Bun for tests and scripts\n";
  const { root, memoryPath, pi } = await setup({ memory });
  t.after(() => rm(root, { recursive: true, force: true }));
  const result = await pi.tools.get("remember").execute(
    "", { note: "Use Bun for tests" }, undefined, undefined, baseCtx(),
  );
  assert.equal(result.content[0].text, "Saved to repo memory.");
  const saved = await readFile(memoryPath, "utf8");
  assert.ok(saved.startsWith(memory));
  assert.match(saved, /- \d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z Use Bun for tests\n/);
});

test("repo-memory-review command success removes backup after confirm", async (t) => {
  const { root, memoryPath, pi, notifications, uiCtx } = await setup({
    memory: "- first note\n- second note\n",
    hooks: {
      complete: () =>
        Promise.resolve({
          content: [{ type: "text", text: "## general\n- one note\n" }],
        }),
    },
  });
  t.after(() => rm(root, { recursive: true, force: true }));

  assert.match(await pi.indexPrompt(), /2 notes saved/);
  await pi.commands.get("repo-memory-review").handler("", uiCtx());
  assert.equal(await readFile(memoryPath, "utf8"), "## general\n- one note\n");
  assert.equal(existsSync(`${memoryPath}.bak`), false);
  assert.match(await pi.indexPrompt(), /1 notes saved/);
  assert.ok(
    notifications.some(({ message, level }) =>
      level === "info" &&
      /2 → 1 notes/.test(message) &&
      /temporary \.bak removed/i.test(message)
    ),
  );
  assert.ok(
    notifications.some(({ message }) => /Reviewing repo memory/.test(message)),
  );
});

const runConsolidation = async (pi, via, { uiCtx, ctx }) => {
  if (via === "tool") {
    return { kind: "tool", result: await review(pi, ctx()) };
  }
  const notifications = [];
  const commandCtx = uiCtx({
    ui: {
      notify: (message, level = "info") =>
        notifications.push({ message, level }),
    },
  });
  await pi.commands.get("repo-memory-review").handler("", commandCtx);
  return { kind: "command", notifications };
};

for (const via of ["tool", "command"]) {
  test(`${via}: save failure keeps backup bytes and leaves memory and index unchanged`, async (t) => {
    const original = "- 2020-01-01T00:00:00.000Z note one\n";
    const { root, memoryPath, pi, uiCtx, ctx } = await setup({
      memory: original,
      failMemoryWrite: true,
      hooks: {
        complete: () =>
          Promise.resolve({
            content: [{ type: "text", text: "## general\n- consolidated\n" }],
          }),
      },
    });
    t.after(() => rm(root, { recursive: true, force: true }));

    const indexBefore = await pi.indexPrompt();
    const outcome = await runConsolidation(pi, via, { uiCtx, ctx });

    if (via === "tool") {
      assert.match(
        outcome.result.content[0].text,
        /Failed to apply consolidated memory: .*mock memory write failed/,
      );
      assert.doesNotMatch(
        outcome.result.content[0].text,
        /removed after successful save/i,
      );
    } else {
      assert.ok(
        outcome.notifications.some(({ message, level }) =>
          level === "error" &&
          /Failed to review repo memory: .*mock memory write failed/.test(
            message,
          )
        ),
      );
      assert.ok(
        !outcome.notifications.some(({ message }) =>
          /temporary \.bak removed/i.test(message)
        ),
      );
    }

    assert.equal(await readFile(memoryPath, "utf8"), original);
    assert.equal(await readFile(`${memoryPath}.bak`, "utf8"), original);
    assert.equal(await pi.indexPrompt(), indexBefore);
  });
}

test("no-output and cancellation leave memory and preexisting backup unchanged", async (t) => {
  const original = "- 2020-01-01T00:00:00.000Z keep me\n";
  const sentinel = "PREEXISTING_BACKUP_SENTINEL\n";
  const { root, memoryPath, pi, ctx } = await setup({
    memory: original,
    backup: sentinel,
    hooks: { complete: () => Promise.resolve({ content: [] }) },
  });
  t.after(() => rm(root, { recursive: true, force: true }));

  assert.match(
    (await review(pi, ctx())).content[0].text,
    /Consolidation produced no output; memory left unchanged\./,
  );
  assert.equal(await readFile(memoryPath, "utf8"), original);
  assert.equal(await readFile(`${memoryPath}.bak`, "utf8"), sentinel);

  const cancel = await setup({
    memory: original,
    backup: sentinel,
    hooks: {
      complete: () =>
        Promise.resolve({
          content: [{ type: "text", text: "## general\n- new\n" }],
        }),
    },
  });
  t.after(() => rm(cancel.root, { recursive: true, force: true }));

  await cancel.pi.commands.get("repo-memory-review").handler(
    "",
    cancel.uiCtx({ ui: { confirm: () => Promise.resolve(false) } }),
  );
  assert.equal(await readFile(cancel.memoryPath, "utf8"), original);
  assert.equal(await readFile(`${cancel.memoryPath}.bak`, "utf8"), sentinel);
});

for (
  const [label, ctxPatch, expected] of [
    ["empty memory", {}, /No repo memory to consolidate\./],
    [
      "no model",
      { model: undefined },
      /No model selected; cannot consolidate repo memory\./,
    ],
    [
      "model call fails",
      {
        modelRegistry: registryFor(() =>
          Promise.resolve({ content: [], stopReason: "error", errorMessage: "missing key" })
        ),
      },
      /Cannot consolidate repo memory: missing key/,
    ],
  ]
) {
  test(`review_memory skips consolidation when ${label}`, async (t) => {
    const { root, memoryPath, pi } = await setup({
      memory: label === "empty memory" ? undefined : "- 2020-01-01 note\n",
    });
    t.after(() => rm(root, { recursive: true, force: true }));
    assert.match(
      (await review(pi, baseCtx(ctxPatch))).content[0].text,
      expected,
    );
    assert.equal(existsSync(`${memoryPath}.bak`), false);
  });
}

const bakUnlinkHook = (mode, realUnlink) => async (path) => {
  if (!String(path).endsWith(".bak")) return realUnlink(path);
  if (mode === "fail") {
    return Promise.reject(new Error("mock unlink failed"));
  }
  await realUnlink(path);
  const err = new Error("ENOENT: no such file");
  err.code = "ENOENT";
  throw err;
};

test("review_memory with UI warns when backup cleanup fails", async (t) => {
  const original = "- first note\n- second note\n";
  const curated = "## general\n- consolidated\n";
  const realUnlink = realFsPromises.unlink.bind(realFsPromises);
  const { root, memoryPath, pi, uiCtx, ctx } = await setup({
    memory: original,
    hooks: {
      complete: () =>
        Promise.resolve({ content: [{ type: "text", text: curated }] }),
      unlink: bakUnlinkHook("fail", realUnlink),
    },
  });
  t.after(() => rm(root, { recursive: true, force: true }));

  const { result, notifications } = await reviewWithUi(pi, uiCtx);
  assert.equal(await readFile(memoryPath, "utf8"), savedMemoryText(curated));
  assert.equal(await readFile(`${memoryPath}.bak`, "utf8"), original);
  assert.match(result.content[0].text, /2 → 1 notes/);
  assert.match(
    result.content[0].text,
    /Temporary \.bak backup could not be removed: .*mock unlink failed/,
  );
  assert.ok(
    notifications.some(({ message, level }) =>
      level === "warning" &&
      /2 → 1 notes/.test(message) &&
      /Temporary \.bak backup could not be removed: .*mock unlink failed/
        .test(message)
    ),
  );
  assert.ok(
    !notifications.some(({ message, level }) =>
      level === "error" || /temporary \.bak removed/i.test(message)
    ),
  );
});

for (
  const [via, cleanupMode] of [
    ["tool", "fail"],
    ["command", "fail"],
    ["tool", "enoent"],
    ["command", "enoent"],
  ]
) {
  test(`${via}: backup cleanup ${cleanupMode} saves memory and updates index`, async (t) => {
    const original = "- first note\n- second note\n";
    const curated = "## general\n- consolidated\n";
    const realUnlink = realFsPromises.unlink.bind(realFsPromises);
    const { root, memoryPath, pi, uiCtx, ctx } = await setup({
      memory: original,
      hooks: {
        complete: () =>
          Promise.resolve({ content: [{ type: "text", text: curated }] }),
        unlink: bakUnlinkHook(cleanupMode, realUnlink),
      },
    });
    t.after(() => rm(root, { recursive: true, force: true }));

    const outcome = await runConsolidation(pi, via, { uiCtx, ctx });
    assert.equal(await readFile(memoryPath, "utf8"), savedMemoryText(curated));
    assert.match(await pi.indexPrompt(), /1 notes saved/);

    if (cleanupMode === "fail") {
      assert.equal(await readFile(`${memoryPath}.bak`, "utf8"), original);
      assert.equal(existsSync(`${memoryPath}.bak`), true);
      if (via === "tool") {
        const text = outcome.result.content[0].text;
        assert.match(text, /2 → 1 notes/);
        assert.match(
          text,
          /Temporary \.bak backup could not be removed: .*mock unlink failed/,
        );
        assert.doesNotMatch(text, /^Failed to apply/i);
        assert.doesNotMatch(text, /removed after successful save/i);
      } else {
        assert.ok(
          outcome.notifications.some(({ message, level }) =>
            level === "warning" &&
            /2 → 1 notes/.test(message) &&
            /Temporary \.bak backup could not be removed: .*mock unlink failed/
              .test(message)
          ),
        );
        assert.ok(
          !outcome.notifications.some(({ message, level }) =>
            level === "error" || /temporary \.bak removed/i.test(message)
          ),
        );
      }
    } else {
      assert.equal(existsSync(`${memoryPath}.bak`), false);
      if (via === "tool") {
        const text = outcome.result.content[0].text;
        assert.match(
          text,
          /Temporary \.bak backup removed after successful save\./,
        );
        assert.doesNotMatch(text, /could not be removed/i);
      } else {
        assert.ok(
          outcome.notifications.some(({ message, level }) =>
            level === "info" &&
            /2 → 1 notes/.test(message) &&
            /temporary \.bak removed/i.test(message)
          ),
        );
      }
    }
  });
}

const topicMemory = [
  "## jj workspaces",
  "- Copy devbox.json first.",
  "",
  "## LINE integration",
  "- Rich-menu links are shared.",
  "- Safari can loop on liff.line.me.",
  "",
  "## Go, SQL tooling",
  "- Keep sqlc pinned.",
  "- 2020-01-01T00:00:00.000Z [Frontend testing] Safari needs real devices.",
  "",
].join("\n");

const recall = async (pi, params = {}) =>
  (await pi.tools.get("recall_memory").execute("", params)).content[0].text;

test("index lists heading and tag topics with note counts", async (t) => {
  const { root, pi } = await setup({ memory: topicMemory });
  t.after(() => rm(root, { recursive: true, force: true }));
  assert.match(
    await pi.indexPrompt(),
    /Topics: jj workspaces\(1\) \| LINE integration\(2\) \| Go, SQL tooling\(1\) \| Frontend testing\(1\)/,
  );
});

test("recall_memory returns every note under a matching topic", async (t) => {
  const { root, pi } = await setup({ memory: topicMemory });
  t.after(() => rm(root, { recursive: true, force: true }));
  assert.equal(
    await recall(pi, { query: "line integration" }),
    "- [LINE integration] Safari can loop on liff.line.me.\n- [LINE integration] Rich-menu links are shared.",
  );
});

test("recall_memory puts notes matching more words first", async (t) => {
  const { root, pi } = await setup({ memory: topicMemory });
  t.after(() => rm(root, { recursive: true, force: true }));
  assert.equal(
    await recall(pi, { query: "Safari testing" }),
    "- [Frontend testing] Safari needs real devices.\n- [LINE integration] Safari can loop on liff.line.me.",
  );
});

test("recall_memory without a match lists the topics to choose from", async (t) => {
  const { root, pi } = await setup({ memory: topicMemory });
  t.after(() => rm(root, { recursive: true, force: true }));
  const text = await recall(pi, { query: "kubernetes" });
  assert.match(text, /No repo memory notes match "kubernetes"/);
  assert.match(text, /LINE integration\(2\)/);
});

test("recall_memory keeps the best match when results exceed the limit", async (t) => {
  const filler = Array.from({ length: 200 }, (_, i) => `- safari ${i} ${"x".repeat(200)}`);
  const memory = ["## notes", "- safari webkit best", ...filler, ""].join("\n");
  const { root, pi } = await setup({ memory });
  t.after(() => rm(root, { recursive: true, force: true }));
  const text = await recall(pi, { query: "safari webkit" });
  assert.ok(text.startsWith("- [notes] safari webkit best\n"));
  assert.ok(Buffer.byteLength(text, "utf8") <= 24 * 1024);
});

test("recall_memory without a query returns the whole file", async (t) => {
  const { root, pi } = await setup({ memory: topicMemory });
  t.after(() => rm(root, { recursive: true, force: true }));
  assert.equal(await recall(pi), topicMemory.trim());
});

test("an untagged remembered note does not join the heading above it", async (t) => {
  const memory = "## Go tooling\n- Keep sqlc pinned.\n- 2020-01-01T00:00:00.000Z Safari caches redirects.\n";
  const { root, pi } = await setup({ memory });
  t.after(() => rm(root, { recursive: true, force: true }));
  assert.match(await pi.indexPrompt(), /Topics: Go tooling\(1\)$/);
  assert.equal(await recall(pi, { query: "go tooling" }), "- [Go tooling] Keep sqlc pinned.");
  assert.equal(await recall(pi, { query: "safari" }), "- Safari caches redirects.");
});

test("an indented remembered note keeps its tag", async (t) => {
  const memory = "## Go tooling\n  - 2020-01-01T00:00:00.000Z [LINE] Safari loops.\n";
  const { root, pi } = await setup({ memory });
  t.after(() => rm(root, { recursive: true, force: true }));
  assert.equal(await recall(pi, { query: "safari" }), "- [LINE] Safari loops.");
});

test("recall_memory keeps the newest of equally relevant notes within the limit", async (t) => {
  const filler = Array.from({ length: 200 }, (_, i) => `- safari ${i} ${"x".repeat(200)}`);
  const memory = ["## notes", ...filler, "- safari newest", ""].join("\n");
  const { root, pi } = await setup({ memory });
  t.after(() => rm(root, { recursive: true, force: true }));
  assert.ok((await recall(pi, { query: "safari" })).startsWith("- [notes] safari newest\n"));
});

test("recall_memory skips an oversized note but returns the others", async (t) => {
  const memory = `## notes\n- safari short\n- safari ${"x".repeat(25 * 1024)}\n`;
  const { root, pi } = await setup({ memory });
  t.after(() => rm(root, { recursive: true, force: true }));
  assert.equal(await recall(pi, { query: "safari" }), "- [notes] safari short");
});

for (const [query, note, matches] of [
  ["line", "The deploy pipeline is slow", false],
  ["test", "Testing needs Bun", true],
  ["landing", "Check UpsertLandingLineUser", true],
  ["upsertlandinglineuser", "Check UpsertLandingLineUser", true],
  ["連携", "LINE連携を確認する", true],
  ["| -", "Keep a - b | c", false],
  ["c++ (a.b", "Build C++ first", true],
  ["a.b", "Use aXb here", false],
]) {
  test(`recall_memory query "${query}" ${matches ? "matches" : "ignores"} "${note}"`, async (t) => {
    const { root, pi } = await setup({ memory: `## misc\n- ${note}\n` });
    t.after(() => rm(root, { recursive: true, force: true }));
    const text = await recall(pi, { query });
    assert.equal(text.startsWith("- [misc]"), matches);
  });
}

test("topic lists stay small and keep the index header", async (t) => {
  const memory = Array.from({ length: 500 }, (_, i) => `## topic number ${i}\n- note ${i}\n`).join("");
  const { root, pi } = await setup({ memory });
  t.after(() => rm(root, { recursive: true, force: true }));
  assert.match(await pi.indexPrompt(), /## Repo memory \(on-demand\)\n500 notes saved/);
  assert.ok(Buffer.byteLength(await recall(pi, { query: "kubernetes" }), "utf8") <= 1024);
});

test("jj workspace shares memory with the main workspace", async () => {
  const root = await mkdtemp(join(tmpdir(), "pi-repo-memory-ws-"));
  try {
    const homeDir = join(root, "home");
    const mainDir = join(root, "main");
    const workspaceDir = join(root, "main-task");
    await mkdir(join(mainDir, ".jj", "repo"), { recursive: true });
    await mkdir(join(workspaceDir, ".jj"), { recursive: true });
    await writeFile(join(workspaceDir, ".jj", "repo"), "../../main/.jj/repo");

    const workspace = wirePi(await loadExtension(homeDir), workspaceDir);
    await workspace.sessionStart();
    await workspace.tools.get("remember").execute(
      "id",
      { note: "learned in workspace" },
      undefined,
      undefined,
      baseCtx(),
    );

    const main = wirePi(await loadExtension(homeDir), mainDir);
    await main.sessionStart();
    const recalled = await main.tools.get("recall_memory").execute("id", {});
    assert.match(recalled.content[0].text, /learned in workspace/);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test("review_memory keeps notes another session adds during consolidation", async (t) => {
  let memoryFile = "";
  const { root, memoryPath, pi, ctx } = await setup({
    memory: "- first note\n",
    hooks: {
      complete: async () => {
        await realFsPromises.appendFile(memoryFile, "- added meanwhile\n");
        return defaultComplete();
      },
    },
  });
  t.after(() => rm(root, { recursive: true, force: true }));
  memoryFile = memoryPath;

  await review(pi, ctx());

  assert.equal(
    await readFile(memoryPath, "utf8"),
    `${defaultCurated}- added meanwhile\n`,
  );
});

for (const via of ["tool", "command"]) {
  test(`${via}: another session's rewrite is kept and reported as skipped, not failed`, async (t) => {
    let memoryFile = "";
    const rewritten = "## general\n- rewritten elsewhere\n";
    const { root, memoryPath, pi, uiCtx, ctx } = await setup({
      memory: "- first note\n",
      hooks: {
        complete: async () => {
          await writeFile(memoryFile, rewritten);
          return defaultComplete();
        },
      },
    });
    t.after(() => rm(root, { recursive: true, force: true }));
    memoryFile = memoryPath;

    const outcome = await runConsolidation(pi, via, { uiCtx, ctx });

    const report = via === "tool"
      ? { message: outcome.result.content[0].text, level: "info" }
      : outcome.notifications.at(-1);
    assert.equal(await readFile(memoryPath, "utf8"), rewritten);
    assert.equal(existsSync(`${memoryPath}.bak`), false);
    assert.match(report.message, /^Skipped: another session rewrote repo memory/);
    assert.equal(report.level, "info");
  });
}

test("remember saves a note at the length limit in full", async (t) => {
  const { root, memoryPath, pi } = await setup();
  t.after(() => rm(root, { recursive: true, force: true }));
  const note = `${"x".repeat(219)}Z`;

  const result = await pi.tools.get("remember").execute(
    "", { note }, undefined, undefined, baseCtx(),
  );

  assert.equal(result.content[0].text, "Saved to repo memory.");
  assert.ok((await readFile(memoryPath, "utf8")).endsWith(` ${note}\n`));
});

test("remember rejects a note over the length limit instead of cutting it", async (t) => {
  const memory = "- first note\n";
  const { root, memoryPath, pi } = await setup({ memory });
  t.after(() => rm(root, { recursive: true, force: true }));

  const result = await pi.tools.get("remember").execute(
    "", { note: "x".repeat(221) }, undefined, undefined, baseCtx(),
  );

  assert.match(result.content[0].text, /^Not saved: .*221 characters.*220/);
  assert.equal(await readFile(memoryPath, "utf8"), memory);
});
