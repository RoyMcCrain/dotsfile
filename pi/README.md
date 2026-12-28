# Pi Coding Agent config

`pi/agent` is intended to be linked to Pi's global config directory
(`~/.pi/agent`). Keep secrets out of this repository: use environment variables,
1Password CLI commands, or `~/.pi/agent/auth.json`.

## Install

Pi is installed by the global devbox npm setup:

```bash
devbox global run setup-npm
```

Manual install:

```bash
npm install -g --ignore-scripts @earendil-works/pi-coding-agent
```

The verified Pi 1.5.2 runtime clamps OpenAI and Azure Responses
`max_output_tokens` to a minimum of 16. This behavior is provided by Pi itself;
older versions have not been verified here.

## Link this config

The dotfiles setup scripts link the tracked files into `~/.pi/agent` without
touching `auth.json`. Run the following command to generate and link Pi's global context file:

```bash
./scripts/build_env/setup.sh
```

`~/.pi/agent/AGENTS.md` links to `~/.agents/generated/pi-AGENTS.md`, which combines the seven shared rules in `agents/rules/` (language, japanese-writing, testing, principles, typescript, required-tools, vcs) with `pi/agent/AGENTS.md`. After changing any shared rule or `pi/agent/AGENTS.md`, run `bash scripts/build_env/sync_agent_rules.sh` to regenerate the file.

For one-off testing without symlinks, the following commands use `pi/agent/AGENTS.md` without the shared rules:

```bash
PI_CODING_AGENT_DIR=$PWD/pi/agent pi --list-models
PI_CODING_AGENT_DIR=$PWD/pi/agent pi
```

## `/explain` prompt

`/explain` creates an explainer artifact to understand an implementation before
human review; `/explain <target/focus>` narrows its scope. Pi and Claude share
`skills/explainer/prompts/explain.md`; Pi discovers it through the explicit
`prompts` entry in `pi/agent/settings.json`. Run `/reload` after changing the
prompt or settings so Pi picks up the edits. This command does not run a review.

## Shift+Enter (WSL / Windows Terminal)

Mac Ghostty sends Kitty keyboard protocol for `Shift+Enter`, so pi inserts a
newline. Windows Terminal does not, unless you remap it.

In Windows Terminal `settings.json` (`Ctrl+Shift+,` → Open JSON file), bind
`shift+enter` to Kitty CSI u `ESC[13;2u`:

```json
{
  "command": { "action": "sendInput", "input": "\u001b[13;2u" },
  "keys": "shift+enter"
}
```

Do **not** send `\u001b\r` (ESC+CR). Pi treats that as a different chord, so
`Shift+Enter` will not insert a newline.

Windows Terminal usually reloads `settings.json` automatically. If it does not,
fully close and reopen the terminal. Fallback without this remap: `Ctrl+J`.

## Model setup

Use Pi's built-in subscription flow when possible:

```text
/login
/model
```

In `/model`, highlight a model and press `Ctrl+S` to save it as the default for
new sessions (`defaultProvider` and `defaultModel` in `settings.json`).
Resuming a session restores its previously selected model.

#### Startup model choice (interactive TUI)

A fresh interactive start uses the `settings.json` bootstrap (the
`interactive.codex` role). After the startup refresh, `codex-usage.ts` compares
only the remaining **weekly (7d)** percentages. It switches to
`interactive.claude` (latest Claude Opus) if Claude has more left. A missing
weekly window counts as unknown; the 5h window is not compared. A positive
balance beats unknown, and unknown beats zero. Ties and two unknowns keep
Astra. Codex CLI quota is a proxy for OpenAI Pi models. No snapshots are
persisted, and no extra calls are made.

One rule comes before that comparison: if exactly one provider has at least 30%
of its weekly quota left and that window resets within 48 hours, it is chosen
so the quota is not lost. A provider with any exhausted window, including 5h,
does not qualify. If both qualify, the normal comparison applies.

Automatic selection respects explicit `--model`, `--models`, `--provider`,
`--api-key`, scoped models, and other saved defaults. It never runs in non-TUI
modes, on resume, fork, or reload, or in sessions with messages. Session flags
(`--continue`, `--resume`, `--session`, `--fork`) apply only at launch: a later
`/new` can make a fresh choice if it starts on Astra.

The first prompt waits for the choice. A manual model change, manual refresh,
or shutdown cancels the pending choice for that session and releases the wait.

Pi 1.10.0 `setModel` changes only the current session; it is restored on resume
and is not saved as the global default (tested on 1.10). `settings.json` stays
the static fallback. The `interactive.*` roles are independent of `review.*`
and `impl.*`.

### Model roles (single source of truth)

Model IDs change often, so skills and review runners never hardcode them. They
reference **roles** defined in `pi/agent/model-roles.json`:

```bash
~/.pi/agent/resolve-model.sh --list                      # role -> model id -> label
~/.pi/agent/resolve-model.sh review.codex                 # -> Pi model id
~/.pi/agent/resolve-model.sh impl.default                 # -> legacy Luna model; runner compares each provider's tightest valid remaining quota window
~/.pi/agent/resolve-model.sh --field cursor ROLE          # -> Cursor Agent model id (compatibility)
~/.pi/agent/resolve-model.sh --review-level 2              # -> Codex/Claude Pi reviewer TSV (L2)
~/.pi/agent/resolve-model.sh --label research.xai
~/.pi/agent/resolve-model.sh --apply                      # update model in an existing live Codex config
~/.pi/agent/resolve-model.sh --check                      # check model in an existing live Codex config
```

Parallel-review uses exactly two Pi headless reviewers, Codex and Claude, at L1/L2 only. Unspecified level defaults to offline L1; `--level auto` is an offline L1 alias. Only explicit levels 1/2 are accepted (3..5 are rejected). No alternate routing, API key, or runtime caller is used. Chunking is local: raw patch bytes >=15000 or >=400 newlines selects `12000`, otherwise `none`; splitting respects file boundaries and never splits or truncates a single diff section.

New history records explicit offline decisions. Older history formats are unsupported and excluded with warnings. Inspect current records offline, including unfinished runs:

```bash
bun --config=/dev/null --no-env-file --no-install run "$HOME/.agents/skills/parallel-review/scripts/review_history.ts" decisions \
  --repository "$PWD"
```

Repeated decisions for the same patch are not independent samples.

If you installed the retired Jev weekly LaunchAgent, unload it and remove its plist so it cannot keep invoking the removed `audit.ts`:

```bash
launchctl bootout "gui/$(id -u)/com.roymc.jev-audit.weekly"
rm "$HOME/Library/LaunchAgents/com.roymc.jev-audit.weekly.plist"
```

Saved review history and audit results are left untouched.

Current roles are `review.codex`, `review.claude`, `interactive.codex`,
`interactive.claude`, `impl.default`, `impl.haiku`, `impl.luna`, `impl.muse`,
`research.xai`, `research.agy`, and `codex.default`. `interactive.*` drives only the TUI startup
choice above; the thinking suffix is omitted so Pi's own thinking setting applies. Claude and OpenAI
handle default implementation and review; Grok is reserved for research (plus the lightweight `research.agy` agy model for URL-candidate search).
`impl.muse` uses Meta Muse Spark 1.3 Contributor with explicit sharing approval.
These roles do not restrict Pi's built-in interactive model catalog or delete
credentials. Removed skills/extensions require Pi `/reload` or restart to
disappear from an existing session.

To move to a new model version, update `model-roles.json` (role model IDs,
`reviewLevels` tier models, and role labels). Skills pick it up immediately because
`run_pi_review.sh --role ROLE` resolves Pi models through the same catalog.
Parallel-review tiers resolve with `--review-level N` as two `pi` backend rows
(`backend<TAB>model<TAB>initial<TAB>retry`). L1 uses Codex Astra :xhigh + Sonnet :high;
L2 uses Astra :max + Fable :max. Catalog is the sole source of exact model IDs.
Claude roles use the virtual `claude-code/claude-{fable,opus,sonnet,haiku}-latest`
models from `extensions/claude-latest.ts`, which route each request to the newest
installed `claude-<family>-<major>[-<minor>]`; new releases need no catalog bump.
OpenAI roles do the same through `openai/gpt-{astra,sol,terra,luna}-latest` and
`extensions/openai-latest.ts` (no role uses Sol or Terra yet). `codex.default` stays pinned because Codex CLI with
a ChatGPT account rejects newer API-only models.
Timeouts are L1 600/600s and L2 600/900s (initial/retry).
Each reviewer retries once after failure or timeout.

If `roles["codex.default"].id` changes, run
`~/.pi/agent/resolve-model.sh --apply` and `~/.pi/agent/resolve-model.sh --check`
to update and verify only the model of an existing live Codex config.

Roles and tier models live in `roles` and `reviewLevels`; these are separate from Pi's optional
interactive model scope. Users can configure the scope with Pi's built-in
`/scoped-models` command, and Pi's default is to cycle all models with usable
authentication. The resolver does not manage or check that scope. `--apply` and
`--check` synchronize/check only the model of an existing live Codex config;
changing Pi roles takes effect on resolution and does not require syncing settings.

`extensions/openai-context.ts` sets a 500K context window for all OpenAI GPT
Astra and Sol chat models, including healthcare variants and snapshots. New
versions do not need entries in `models.json`. With the 50K reserve in
`settings.json`, Pi starts auto-compaction above 450K tokens. This setting
does not change the backend's actual capacity.

The isolated review runner disables extension discovery, so it explicitly
loads this extension for Astra and Sol when present. Without the extension,
Pi uses its normal model settings.

`--apply` / `--check` cover only the model in an existing live Codex config:

| Target                                    | Key     | Source role / field |
| ----------------------------------------- | ------- | ------------------- |
| `~/.codex/config.toml` (local, app-owned) | `model` | `codex.default.id`  |

Codex config ownership:

- Live config lives at `${CODEX_HOME:-$HOME/.codex}/config.toml` as a regular
  local file. `CODEX_CONFIG_FILE` overrides that path for resolver tooling;
  `CODEX_HOME` overrides the default directory when `CODEX_CONFIG_FILE` is unset.
- Curated manual defaults are in `codex/config.toml.example` (no `model` key).
  `scripts/build_env/setup_codex_config.sh` initializes the live file only when
  missing: it prepends `model` from `roles["codex.default"].id`, then appends
  the template. Existing files are never overwritten; reruns are idempotent.
- Any machine still using the legacy repo symlink must detach **before**
  checkout/pull/rebase that deletes tracked `codex/config.toml`. Untracking keeps
  the file only in the author workspace (via `.gitignore`); consumer checkouts
  lose the tracked file and leave a dangling `~/.codex/config.toml` link if not
  migrated first. Tracked contents remain recoverable from VCS history; do not
  replace old settings with template defaults.
- Legacy migration is **explicit**, never automatic during normal setup. Stop all
  Codex apps, CLIs, and other config writers first; the helper lock serializes
  helper invocations only (apps that ignore the lock can still race). Normal
  setup refuses a known legacy symlink with an error; run `--migrate-legacy`
  only after writers are quiescent. Unrelated symlinks are left alone; broken
  links and directories fail with actionable recovery guidance.
- **Pre-update migration** (run from repo root while still on old code; choose a
  revision that contains the migration helper, e.g. `main@origin` after merge):

```bash
(set -euo pipefail
  umask 077
  codex_home="${CODEX_HOME:-$HOME/.codex}"
  config="${codex_home}/config.toml"
  workdir="$(mktemp -d /tmp/codex-migrate.XXXXXX)"
  backup="${workdir}/config-backup.toml"
  helper="${workdir}/setup_codex_config.sh"
  trap 'rm -f "$helper"' EXIT
  cp -L "$config" "$backup"
  chmod 600 "$backup"
  jj git fetch
  jj file show -r 'main@origin' scripts/build_env/setup_codex_config.sh >"$helper"
  [[ -s "$helper" ]]
  bash "$helper" --migrate-legacy "$PWD"
  [[ -f "$config" && ! -L "$config" ]]
  cmp -s "$config" "$backup"
  echo "backup kept at $backup (private directory $workdir; remove when done)"
)
```

  Only after the block succeeds, update the checkout. Do not run it against a real HOME unless
  you intend to migrate; back up outside the repo at mode 600 and verify the
  resulting regular file matches the backup only after the helper succeeds.
- **Already updated with a broken link:** normal setup fails safe. Restore from
  the pre-update backup, or extract a known old revision's config into a
  separate recovery file for inspection (`jj file show -r OLD_REV codex/config.toml`),
  then restore your local regular file. Never silently reinitialize from template.
- **Stale lock** at `${CODEX_HOME:-$HOME/.codex}/.config-setup.lock`: confirm no setup helper
  is active and all Codex config writers are stopped, then remove the empty
  lock directory.
- Run the helper standalone: `bash scripts/build_env/setup_codex_config.sh`
  (optional `--migrate-legacy`, optional repo-root argument; default derives from
  script location). Setup entrypoints invoke the same helper without
  `--migrate-legacy`.

Pi runtime settings, including any manually configured `enabledModels` scope,
are not managed or checked by the resolver. `--apply` / `--check` only update/check
the model of an existing live Codex config; a missing Codex config remains a no-op.

Tracked custom providers:

- `lm-studio/*` (disabled by default; when `local-openai.ts` is reenabled,
  dynamically loaded from `LM_STUDIO_BASE_URL` or `http://localhost:1234/v1`)
  — remove `-extensions/local-openai.ts` from settings and run `/reload` to use it.

Built-in subscription providers (via `/login`):

- `anthropic/*` — Claude Pro/Max OAuth (built into Pi; no extra package)

Pi's optional interactive model scope is user-managed with `/scoped-models`;
it is not a catalog role allowlist. Implementation runs via isolated headless Pi
(`skills/impl/scripts/run_impl.sh`), not the main session model.

Environment variables:

```bash
export LM_STUDIO_BASE_URL="http://localhost:1234/v1"  # Optional
export LM_STUDIO_API_KEY="..."           # Optional; dummy key is used if unset
```

### Claude Pro/Max (`anthropic`)

Pi 0.84+ includes Claude Pro/Max OAuth. No `pi-anthropic-oauth` package is
required. Third-party harness usage draws from
[extra usage](https://claude.ai/settings/usage) and is billed per token, not
against Claude plan rate limits.

```bash
pi --list-models anthropic
pi --model anthropic/claude-sonnet-4-6
```

Auth (pick one):

1. Preferred: already logged in via Claude Code, then sync Keychain tokens:

   ```bash
   ./scripts/build_env/sync_pi_claude_auth.sh
   ```

2. Or inside pi: `/login` → **Anthropic (Claude Pro/Max)** (browser PKCE OAuth)

Check readiness:

```bash
pi auth check --provider anthropic --json
```

### Implementation delegation (`impl` skill)

Non-trivial implementation delegates to an **isolated headless Pi child** (no parent
settings/skills/context). The caller prepares the prompt and validates afterward. Haiku
uses the Claude subscription through Claude Code CLI and the installed, pinned
`pi-claude-code` package; only that provider package is explicitly allowlisted when
Haiku is selected, while other extension discovery remains disabled. The child
forces usage-credit opt-in off, but this is not a guarantee against a charge on the
initial request. `impl.haiku` uses the Claude subscription, so Claude Code must
be installed and logged in. The provider ref is pinned in
`pi/agent/settings.json` under `packages`; `pi update --extensions`
restores that configured ref rather than switching to unpinned HEAD.

```bash
~/.pi/agent/resolve-model.sh impl.default
pi auth check --provider openai-codex --json
bash "$HOME/.agents/skills/impl/scripts/run_impl.sh" --prompt /tmp/impl-prompt.md --cwd "$PWD"
```

- Runner `impl.default` compares each provider's smallest valid remaining window: Claude OAuth five-hour / seven-day and Codex CLI primary / secondary (Codex is a reference, not Luna's per-app quota). Before that comparison, it prefers the only side whose weekly window has at least 30% left and resets within 48 hours, unless another window is exhausted. If one side is unknown it chooses a known positive side and avoids a known zero; both known zero stops before dispatch. Ties and both-unknown alternate Haiku/Luna per runs root using SQLite; priority choices do not advance fallback state. Direct resolver `impl.default` remains the legacy Luna model. Explicit `impl.haiku` and `impl.luna` roles pin one model and bypass usage queries. Quota snapshots and credentials are not persisted; the Claude provider remains explicitly allowlisted and usage-credit opt-in stays disabled.
- Change candidate models through `impl.haiku.pi` / `impl.luna.pi` in `model-roles.json` (not skills/runners). `impl.default.pi` is only for direct resolver compatibility. Install/update the pinned provider package with `pi update --extensions` if the selected provider reports it missing.
- Run metrics persist under `~/.local/share/impl/runs` (or `IMPL_RUNS_DIR` / `run_impl.sh --runs-dir`); offline report:

```bash
bun --config=/dev/null --no-env-file --no-install run "$HOME/.agents/skills/impl/scripts/impl_history.ts" report \
  --out "$TMPDIR/impl-report-out"
```

- Offline reports show per-metric slice denominators (known/expected) and honest partial cost subtotals; JSON `caseKey` is the full grouping identity (HTML uses a short label). CLI rejects duplicate flags and extra positional args. `running` runs must omit elapsed/exit/finished in stored metadata.
- `executionStatus: completed` ≠ tests passed; record parent validation:

```bash
bun --config=/dev/null --no-env-file --no-install run "$HOME/.agents/skills/impl/scripts/impl_history.ts" set-validation \
  --run "$RUN_DIR" --status passed
```
- Deprecated alias skill: `cursor-impl` (`/skill:cursor-impl`) — follow `impl` canonical docs

Isolation is **not** a filesystem sandbox; scope work via the prompt.

### Explicit Meta Muse model selection (opt-in)

The Meta Muse Spark 1.3 Contributor model is a normal Pi model. Pick it
deliberately in a **new, OSS-appropriate session**; do not select it in an
existing session, because prior history, context, and tool results may be sent.

- In Pi, run `/model` and search for `contributor` (or `muse-spark-1.3-contributor`), then select it.
- Authenticate with `/login` if Pi offers Meta, or set `META_API_KEY` as described in the installed Pi providers documentation.
- Meta may use submitted content for training. Share only material you have the right to share and have approved.

The standard impl skill can also run it as a fixed role, with explicit file-scoped
approval and no fallback. Use the normal runner:

```bash
"$HOME/.agents/skills/impl/scripts/run_impl.sh" --role impl.muse --share-with-meta \
  --cwd "$PWD" --prompt TASK.md --files FILES.txt
```

Role selection is automatic for model choice only. When `--role` is omitted and
the active Pi model is Meta Muse Wonder or Muse Spark (read from the `PI_PROVIDER`
and `PI_MODEL` variables that Pi injects into model-callable Bash), the runner uses
`impl.muse`. Other models keep `impl.default`, and an explicit `--role` always wins.
This does not share anything: `--share-with-meta`, `--cwd`, and `--files` are still
required, and missing approval stops before Pi or any quota lookup. Do not treat
the automatic choice as consent to send content to Meta.

`FILES.txt` lists approved regular text files, one worktree-relative path per
line. To add a file, create it empty first and list it. The child can read, edit,
and write only listed files. Run shell commands, lint, and tests outside the
child. `impl.muse` is never used as a fallback or for review.

`--share-with-meta` acknowledges that submitted inputs and outputs may be used
for training; it does not guarantee any retention policy. Inspect the prompt and
approved files, including unpublished changes. Exclude confidential and personal
data and avoid concurrent edits to approved files during the run. The local
marker checks are not a complete secret scanner or an OS sandbox.

## Extensions

Configured by `settings.json` via `extensions/*.ts` and npm packages. The
monorepo guidance loader injects directory rules on first relevant file access,
while full explicit reads and already-loaded canonical aliases are deduplicated.
Four unused extensions are excluded by default: after-compaction continuation,
LM Studio discovery, OpenRouter balance polling, and Markdown compaction-log
duplication. Their sources remain available for opt-in. To reenable one, remove
its matching
`-extensions/<filename>` entry from `pi/agent/settings.json` and run
`/reload` or restart Pi to apply the settings change.

| Extension / package             | Purpose                                                              |
| ------------------------------- | -------------------------------------------------------------------- |
| `local-openai.ts` (disabled)    | Auto-register LM Studio models from `LM_STUDIO_BASE_URL` at startup. |
| `codex-usage.ts`                | Show remaining Codex and Claude usage in a widget below the editor. Refresh with `/usage` (alias `/codex-usage`). |
| `timeline.ts`                   | Track local task progress and automatic tool activity with `timeline_tasks` / `/timeline`. |
| `openrouter-balance.ts` (disabled) | Show OpenRouter prepaid balance in Pi's status bar. Refresh with `/openrouter-balance`. |
| `auto-continue-after-compact.ts` (disabled) | Automatically continue after compaction. |
| `cmux-session-name.ts`          | Sync unnamed Pi session names from the caller cmux workspace `custom_title` for `/resume` search. |
| `rex-session-context.ts`        | In the Rex TUI, syncs task titles and progress to the session and owner tab. Foreground Pi enables separate nonfocusing tabs for impl, Grok web, and agy URL search; set `PI_REX_TASK_TABS=0` to opt out. Uses local Python 3.9+. |
| `minimal-footer.ts`             | Replace the built-in footer's token/cache/cost chunk with a minimal footer (path, context, model + provider when several are available, thinking, statuses). Applies on `/reload`. |
| `workspace-cd.ts`               | Fork/switch Pi session cwd after jj workspace setup (`switch_workspace_cwd` tool, `/workspace-cd`). |
| `save-compaction-log.ts` (disabled) | Optional Markdown copies of compaction summaries in `~/.pi/agent/compaction-logs/`; native summaries remain in session JSONL. |
| `repo-memory-local.ts`          | Local-only repo memory: `recall_memory` / `remember` / `review_memory` tools + `/repo-memory-review` command. |

Reload after editing extensions:

```text
/reload
```

### Local execution timeline

`timeline_tasks` reads or replaces the current flat plan; updates are complete snapshots. Omitted tasks leave the plan, `[]` clears it, and completed tasks stay until explicitly omitted. `{note: "..."}` appends a concise public note without changing tasks; `{tasks, note}` updates both. Use one or two short what/why/next sentences at significant milestones (initial plan, meaningful approach/decision changes, and validation outcomes), not per-tool noise. The quiet widget uses at most two lines for current progress and individually timed live tools. `/timeline` is a focused overlay that follows the latest activity initially; on wide terminals (90+ columns) it shows CURRENT PLAN and ACTIVITY side by side, while narrower terminals show the focused pane. Tab switches panes; arrows and PgUp/PgDn navigate, and scroll expanded activity/task details; Enter opens or closes details. 1=all, 2=plan and notes, 3=all tool executions (including failures), 4=failures only; `g` or Home jumps to the oldest activity and pauses follow, while `G` or End jumps to the latest activity and resumes follow. Both jumps close details. Press `/` to live-search Activity by case-insensitive ordered subsequence across projected titles and details; Enter commits the filter and Esc restores the previous query. Reopen `/` to edit the committed query, or commit an empty query to clear it. Search intersects with the 1–4 category filter; `g`/`G` and Home/End jump among matching results. Search does not inspect raw tool arguments/output or the independent Current Plan pane. Esc closes the overlay outside search; Ctrl+C closes it at any time. Scrolling pauses follow so new events and elapsed refreshes do not steal the reader's position. Times are displayed in JST (`Asia/Tokyo`); stored timestamps remain UTC.

Plans support up to 50 tasks with 120-character titles; explicitly supplied notes are limited to 320 characters and append to the latest 200 history records, independently of the current plan. This first version has no nested/weighted tasks or periodic LLM reports. `duration` is execution time supplied by Pi; `elapsed` is the preflight-to-completion fallback on older hosts.

Timeline history is stored as custom entries in the current Pi session branch, not in separate files, and is not injected into model context; `timeline_tasks` returns only the current plan. Tool records contain only tool IDs/names, timestamps, outcomes, and available timing; tool arguments, commands, paths, output, prompts, and responses are not copied. Task titles and explicitly supplied notes are deliberately supplied by the model, so do not put secrets in them. Notes are public summaries only: never include private reasoning/thinking streams, full prompts, commands, or copied tool output. The completion count reflects declared task statuses, not independently verified work. It is local progress/history only: no workers, model routing, external telemetry, or live visibility into subprocesses launched inside other tools.

### Provider remaining usage dashboard

`codex-usage.ts` adds a persistent widget below the editor that shows both
providers at once, regardless of the selected model. Both providers share one
line, separated by ` │ `:

```text
Codex 残り: 5h 82% ↻11/17 01:00 · 7d 64% ↻11/21 09:00 │ Claude 残り: 7d 44% ↻11/23 06:00
```

- **Claude 5h is hidden in display only.** The 5h window is still collected;
  Codex windows are always shown. If Claude has only a 5h window, it shows
  `Claude 残り: 不明`.
- **Narrow terminals wrap** the shared line instead of hiding either provider.

- **Remaining, not used.** Codex and Claude percentages are the share of each
  window still available. Values are rounded only for display.
- **Reset times** are shown in local time when the provider reports a valid
  date. Unknown or malformed dates are omitted rather than guessed.
- **States.** `不明` means the provider returned no valid quota window (for
  example, a plan-only Codex snapshot). `認証エラー` is an auth rejection,
  `未設定` means the credentials are not configured, and `取得失敗` is any other
  sanitized failure. A failing provider does not hide the others.

### Codex and Codex CLI

Codex quota is read through the locally logged-in `codex app-server`, so Codex
CLI must be installed and logged in. The extension only queries; it never starts
inference to measure quota and never writes credentials or config.

### Claude

Claude usage uses the Claude Code OAuth credential (read-only). The credential
file is `$PI_CLAUDE_CODE_CONFIG_DIR/.credentials.json`, else
`$CLAUDE_CONFIG_DIR/.credentials.json`, else `~/.claude/.credentials.json`. For
the default config dir only, the macOS Keychain item `Claude Code-credentials`
is used when no file is found. A custom config dir never falls back to the
default keychain, so it cannot silently show a different account. The request
uses the Anthropic OAuth usage endpoint with `redirect: "error"` and a bounded
timeout.

### Refresh and cooldown

Automatic refresh attempts occur at session start, after model switches, and
after settled runs, but no more than once every five minutes. Refreshes run in
the background and never block startup. The startup refresh may also make the
startup model choice described in [Model setup](#startup-model-choice-interactive-tui).
No usage snapshot is stored or logged. The Codex CLI is only a proxy for OpenAI
Pi, because the widget reads the local `codex app-server`, not Pi's own quota.
Manual `/usage` and settled-run refreshes never change the model. Run `/usage` (or the `/codex-usage`
alias) to refresh all providers immediately, bypassing the cooldown. There is
no background polling. Cancelled in-flight refreshes do not consume the
cooldown. Shutdown cancels pending work and clears the widget. Non-TUI modes
perform no collection.

### OpenRouter prepaid balance

When explicitly reenabled, `openrouter-balance.ts` adds a compact TUI status such as
`OpenRouter $12.34` via the extension status bar (alongside other extension
statuses). Its balance polling applies only when the extension is reenabled; it
otherwise makes no requests. When enabled, it is shown in TUI mode regardless of
the selected main model, because other independent features may use OpenRouter
when the primary provider is not OpenRouter.

The balance comes from OpenRouter's management API (`GET /api/v1/credits`), not
from the inference key (`OPEN_ROUTER_API_KEY`).

**Credential flow (1Password → Pi):**

1. Store `OPEN_ROUTER_MANAGEMENT_KEY` in a dedicated [1Password Environment](../README.md#environments),
   separate from the inference key. Pi and its child processes inherit this variable.
2. Enable 1Password Desktop CLI integration. This extension is disabled by
   default; to enable polling, remove `-extensions/openrouter-balance.ts` from
   `pi/agent/settings.json`, then **fully restart** Pi through the Environment:

   ```sh
   op run --environment '<environment-id>' -- pi
   ```

   The extension source is discovered by the `extensions/*.ts` glob (repo
   symlink under `~/.pi/agent/extensions`).

**`/reload` limits:** `/reload` reloads extensions and other Pi resources, but
it does **not** re-read the parent shell environment. After changing the
Environment or Pi setting, quit Pi and start it again with `op run` —
`/reload` alone will not pick up the new value.

Usage refreshes at session start and after each settled agent run. Run
`/openrouter-balance` to force a refresh. Automatic failures stay silent and
clear stale status; manual refresh shows a short Japanese message on failure.
Print, JSON, and RPC modes do not call the API. TUI without UI (`hasUI: false`)
also skips the API.

### cmux session names

`cmux-session-name.ts` gives unnamed Pi sessions a display name from the caller
cmux workspace's **custom title** (`custom_title` only — not the generated
`title` such as `π - dotsfile`). This makes `/resume` searchable for sessions
started via `/skill:jj-workspace` or other cmux task workflows.

The sync runs on `session_start` (workspace already renamed before Pi starts)
and once on the first `agent_settled` (common case where the agent renames the
workspace during the first task). Each extension instance performs at most two
cmux lookups total (startup plus first settled). Later `agent_settled` events do
not query cmux again. Lookups are serialized so subprocesses never overlap.

It scopes to `CMUX_WORKSPACE_ID`, queries `cmux workspace list --json`
non-interactively via `pi.exec` (preferring `CMUX_BUNDLED_CLI_PATH`), and calls
`pi.setSessionName()` with the normalized custom title.

An automatic name assigned at startup can update once after the first task when
the workspace `custom_title` changes. Existing manual Pi session names are
preserved: a non-empty name that differs from the extension's last auto-assigned
name is treated as manual (including resumed/stored session names). The
extension re-checks after the async cmux lookup so a concurrent manual name is
never overwritten. Custom titles are normalized before use: C0/C1 control
characters are replaced with spaces, whitespace runs collapse to a single space,
and the result is capped at 120 Unicode code points. Failures (missing cmux,
timeout, malformed JSON, missing workspace/custom title) fail silently.

### workspace cwd switch

`workspace-cd.ts` moves a **persisted** Pi session into another directory without
losing conversation history. A child shell cannot change Pi's cwd, so the
extension forks the current session with `SessionManager.forkFrom()` and switches
to the fork via `ctx.switchSession()`.

- **`switch_workspace_cwd` tool** — LLM-callable; used by `jj-workspace` as the
  **final tool** after workspace creation, setup, and cmux `custom_title`/description
  sync. Validates the destination path (`realpath`, must exist and be a directory),
  requires a persisted source session (`getSessionFile()`), stores the canonical target
  in extension-local state, returns `terminate: true`, and does **not** queue a follow-up
  message. After the current run `agent_settled` and Pi is idle, dispatches internal
  `/workspace-cd-continue <encoded-path>` with `expandPromptTemplates: true`. That
  command switches sessions in a fresh context and sends one short continuation message
  so the original task resumes in the new cwd automatically. Do not call any tools after
  it in the old session.
- **`/workspace-cd <path>`** — manual fork/switch without auto-continuation.
  Relative paths resolve from the current Pi cwd. Same cwd is a no-op.
- **`/workspace-cd-continue <encoded-path>`** — internal entrypoint dispatched after
  settlement by the tool; not for manual use. If `switchSession` is cancelled, the
  just-created fork session file is removed best-effort before surfacing the error.

Requires a persisted source session (`getSessionFile()`). In-memory sessions
cannot cross cwd; the tool throws `WorkspacePathError` before scheduling termination.
Command errors surface via Pi's extension error UI.

### Repo memory

`repo-memory-local.ts` stores durable, repo-specific notes **outside** the repo
(`~/.local/state/pi-repo-memory/<repo>-<hash>/memory.md`, `chmod 600`, never
versioned). A small index with topic names and note counts is injected at
`session_start`, so the agent can recall only the relevant topics.

- `recall_memory` — read saved notes. `query` takes space-separated topic names or
  keywords; notes matching any word are returned, best match first. Without `query`
  the whole file is returned.
- `remember` — append one durable note (deduped; `[topic]` tag optional).
- `review_memory` — **agent-callable** consolidation tool. Saying e.g. 「メモリ整理して」
  triggers it: it rewrites `memory.md` in one LLM pass (using the current model)
  with a temporary `.bak` backup removed after a successful save.

The same consolidation is also available as a user slash command (interactive,
asks to confirm before overwriting):

```text
/repo-memory-review
```

Both paths consolidate `memory.md` in **one LLM pass** (dedupe, prune
obsolete/one-off items, regroup under `## <topic>` headings, each bullet ≤ 220
chars, timestamps dropped) and write a temporary `.bak` backup that is **removed
after a successful save** (retained if saving fails). The `review_memory` tool
overwrites directly (no confirm); the slash command asks to confirm and reports
before/after note counts. A cleanup failure after saving is reported as a success
with a warning, not a failed consolidation; an already absent backup is harmless.
The extension also nudges (session_start index) to consolidate once memory grows
past ~16KB.

Focused regression tests (Node 24):

```bash
node --experimental-vm-modules --test pi/agent/tests/repo-memory-local.node.test.mjs
```

Run the full repository checks with `bash scripts/run_tests.sh`. It runs Pi's
`*.test.ts` and the six migrated shared-skill `*_test.ts` files with Bun,
`*.node.test.mjs` with Node's test runner, and Bats suites. TypeScript checking
uses `tsc` for Pi's assertion helper and a focused config covering the six
migrated skills. Install the local tooling first with `bun install --cwd pi/agent`.

Bun has no runtime permission sandbox equivalent to Deno's `--allow-*` flags.
The runner uses clean environments and private HOME/TMPDIR/XDG directories, but
this is not a filesystem or network sandbox; application-level validation and
secret protections remain in place.

## Skills

Do not duplicate shared skills under `pi/agent/skills/`. Pi discovers
`~/.agents/skills/` automatically.

### Single source of truth

Which skill directories are linked into `~/.agents/skills/` is defined by
`scripts/build_env/list_shared_agent_skills.sh`. It enumerates every immediate
directory under `skills/` (each must contain `SKILL.md`) plus Codex-native
overrides from `codex/skills/`. Canonical setup consumes this inventory — adding a
shared skill under `skills/` requires no inventory edit.

After changing skills, re-run your dotfiles setup (or link manually) so
`~/.agents/skills/` picks up the new symlinks.

### Canonical layout

| Location | Role |
| -------- | ---- |
| `skills/` | **Canonical shared skills** for Pi, Codex, Claude (via symlinks), and other agents |
| `claude/skills/` | Claude-only real skills (e.g. `crm-postmortem`) plus relative symlinks to `skills/` |
| `codex/skills/` | Codex-native overrides (`codex-review`) |

Shared skills must exist once under `skills/`. Root `skills/` is the canonical source and is intentionally not Pi's project-local `.agents/skills` discovery directory; setup exposes it globally under `~/.agents/skills/`. `claude/skills/` exposes
them to Claude Code via relative symlinks (never duplicate `SKILL.md` content).
Pi skill-collision warnings appear if both places hold real directories with the
same name. Shared `SKILL.md` files do not use host-specific `metadata.target_agent`;
exposure is controlled by which runtime directory links the skill.

### Pi skill inventory (by category)

**Review** (plain 「レビューして」 → `parallel-review` Codex + Claude fixed pair; every default parallel review also includes `security-review`'s common security guidance):

単独の「レビューして」は preflight 後に `parallel-review` を実行（秘密検査と送信許可の停止条件を維持）。未指定 level は offline L1、`--level auto` も offline L1 alias。
| Skill | Trigger |
| ----- | ------- |
| `parallel-review` | 「レビューして」（単独） |
| `security-review` | 通常の parallel-review に共通セキュリティ指示を提供。明示的な「セキュリティ観点でレビュー」/「セキュリティのパラレルレビュー」/ `security review` / `/skill:security-review` は同じ parallel-review workflow をセキュリティ専用で実行 |
| `review-report` | 「レビューレポート作って」 |
| `implementation-report` | 「実装レポート作って」 |
| `review-verify` | 「裏取りして」 / verification パケット |
| `codex-review` / `claude-review` | 単体 reviewer を明示指定時 |

**Implementation & PR**:

| Skill | Trigger |
| ----- | ------- |
| `impl` | 実装委譲（`/skill:impl`、隔離 Pi + `impl.default`） |
| `cursor-impl` | 非推奨 alias（`/skill:cursor-impl` → `impl` と同方針） |
| `cheap-pr` | 「PR 作って」等 |

**Workflow**:

| Skill | Trigger |
| ----- | ------- |
| `jj-workspace` | workspace 切り、Sentry 調査 |

**Web research** (canonical under `skills/`):

| Skill | Invoke | Notes |
| ----- | ------ | ----- |
| `ax` | `/skill:ax` | Simple known public official raw-Markdown fetch only; classify cross-research first, validate response, Firecrawl fallback |
| `grok-search` | `/skill:grok-search` | Ordinary Web search/discovery with Grok `web_search`; agy URL-candidate search supplements/falls back; canonical source: `skills/grok-search` |
| `firecrawl` | `/skill:firecrawl` | Official-page/body verification, gaps, JS, scrape/crawl, multi-page; source dir: `skills/firecrawl-cli` |
| `firecrawl-agent` | `/skill:firecrawl-agent` | structured extraction |
| `cross-research` | `/skill:cross-research` | Grok Web Search lead + agy URL-candidate search + targeted Firecrawl 並列検証 |
| `antigravity-research` | `/skill:antigravity-research` | agy のみ（未検証サマリ、URL 候補検索の補完・フォールバック） |

**cmux** (20 skills): `cmux`, `cmux-architecture`, … — all under `skills/`
and auto-discovered by `list_shared_agent_skills.sh`.

Model IDs for review/impl roles: `pi/agent/model-roles.json` →
`resolve-model.sh` (never hardcode in skills).
