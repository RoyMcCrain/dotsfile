# AGENTS.md

This file provides guidance to Codex (Codex.ai/code) when working with code in this repository.

## Repository Overview

dotfiles repository for macOS/WSL2 development environment. Uses devbox for tool management, goda-pm.vim (Go) for Neovim plugin management, and jujutsu (jj) as git-compatible VCS.

## Required Tools (MUST)

Hard requirements for every agent in this environment (not Pi-only).

- MUST read `agents/rules/required-tools.md` before running commands and follow every rule in it. It lists the required tools (`fd`, `rg`, `jq`/`yq`, `ast-grep`, `sd`, `taplo`, `shellcheck`/`shfmt`) and the forbidden legacy alternatives.

## GitHub PR Screenshot Attachments

When a user requests screenshot attachments on a GitHub PR, use the installed `gh` CLI: `gh pr create ... --attach './screenshot.png#UI state'` for a new PR or `gh pr edit <number> --attach './screenshot.png#UI state'` for an existing PR. Do not use cmux-browser or Playwright for GitHub upload unless explicitly requested; if CLI attachment is unavailable or fails, report it rather than falling back to browser upload. See the canonical shared policy: `claude/rules/browser-automation.md`.

## Commands

### Environment Setup
```bash
./scripts/build_env/setup_fish.sh       # Create dotfile symlinks
devbox global install                   # Install tools from devbox.json
devbox global run setup-npm             # Install npm global packages (neovim, typescript)
```

### Neovim Configuration
```bash
# nvim/goda-pm, nvim/goda-cmp, nvim/goda-fi are separate Go modules
go -C nvim/goda-fi test ./...
go -C nvim/goda-fi vet ./...

# In Neovim
:PmInstall   # Install plugins
:PmUpdate    # Update plugins
:PmRefresh   # Rebuild plugin state
:PmClean     # Remove unused plugins
```

### Troubleshooting goda
```bash
rm -fr ~/.cache/goda-pm ~/.cache/nvim/goda-{pm,cmp,fi}  # Clear plugins and built binaries
# Then: start Neovim, wait for the state, restart, :PmInstall, restart
```

### AI Commit (LM Studio)
```bash
./scripts/ai-commit.sh   # Generate commit message (requires LM Studio on port 1234)
```

## Structure

- `/nvim/` - Neovim config
  - `/goda-pm/`, `/goda-cmp/`, `/goda-fi/` - Plugin manager, completion and finder configs (Go modules, built on demand)
  - `init.lua` - Main Neovim config
  - `/lua/plugins/` - Lua plugin configs
  - `/toml/` - Plugin definitions (TOML)
- `/fish/` - Fish shell config
  - `config.fish`, `abbreviations.fish`, `/functions/`
- `/devbox/devbox.json` - Tool definitions (symlinked to ~/.local/share/devbox/global/default/)
- `/scripts/build_env/` - Setup scripts (cross-environment)
- `/scripts/wsl/` - WSL2専用の個人PC設定(systemdユニット、NAS認証情報同期等)
- `/claude/` - Claude Code config (symlinked to ~/.claude/)
  - `/rules/` - Coding rules (KISS, TypeScript, React, etc.)
  - `/skills/` - Claude-only real skills (e.g. `crm-postmortem`) plus symlinks to shared skills in `skills/`
  - `/hooks/` - Automation hooks
  - `settings.json` - Claude Code settings
- `/skills/` - **Canonical shared skills** for Pi, Codex, Claude (via symlinks), and other agents. Exposed globally via `~/.agents/skills/` by setup scripts; intentionally not Pi's project-local `.agents/skills` discovery path.
- `/codex/` - OpenAI Codex CLI config (symlinked to ~/.codex/)
  - `/skills/` - Codex-native skill overrides (`codex-review`)
- `/antigravity/` - Antigravity CLI (agy) config (symlinked to ~/.gemini/antigravity-cli/, 旧 Gemini CLI)
- `gitconfig`, `jjconfig.toml` - VCS configs

## Architecture

### Neovim
- **goda-pm.vim** plugin manager on goda.vim (Go)
- Lazy-loaded plugins via TOML definitions

### Tool Management
- **devbox** manages all development tools globally
- Tools defined in `/devbox/devbox.json`
- Refresh: `devbox global shellenv --preserve-path-stack -r`

### VCS
- **jujutsu (jj)** as primary, git-compatible
- Config: `jjconfig.toml` (symlinked to ~/.config/jj/config.toml)

### AI Tools
- **Codex** - Primary AI assistant with custom rules/skills/hooks
  - 重い MCP プラグインは `enabledPlugins` で `false` 化しオンデマンド運用（手順は `Codex/rules/plugins.md`）
- **Codex CLI** - OpenAI Codex for design consultation and code review
- **Antigravity CLI (agy)** - research and documentation (旧 Gemini CLI、brew cask `antigravity-cli`)
