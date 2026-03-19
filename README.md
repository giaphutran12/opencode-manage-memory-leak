# opencode Memory Leak Management

Automated cleanup for [opencode](https://github.com/opencode-ai/opencode) + [oh-my-opencode](https://github.com/code-yeongyu/oh-my-openagent) memory leaks on macOS.

## The Problem

opencode has known memory leaks that cause processes to grow unbounded and orphan child processes when sessions end:

- **Heap leak**: TUI listeners, LSP maps, subagent sessions never freed ([#16697](https://github.com/opencode-ai/opencode/issues/16697))
- **Orphan zombies**: processes survive terminal close, reparent to PID 1 ([#15348](https://github.com/opencode-ai/opencode/issues/15348))
- **SQLite bloat**: `auto_vacuum=OFF`, no WAL checkpoint, sessions never pruned ([#16729](https://github.com/opencode-ai/opencode/issues/16729))
- **oh-my-opencode**: `task()` child sessions never deallocated ([#1486](https://github.com/code-yeongyu/oh-my-openagent/issues/1486))

A single orphaned opencode process can hold **~4.7 GB** of RAM. Multiple orphans + leaked LSP servers + Playwright headless browsers can push swap to 6-8 GB on a 16 GB machine.

## The Solution

Two scripts managed by launchd:

| Job | Schedule | What it does |
|-----|----------|-------------|
| **orphan-killer** | Every 10 min + boot | Checks 40+ process patterns — only kills ones with `TTY=??` (confirmed orphans). Active sessions are never touched |
| **daily-upgrade** | 3 AM + boot | Full nuke (kills everything), vacuums SQLite DB, upgrades opencode + oh-my-opencode |

## Installation

```bash
# 1. Copy scripts
mkdir -p ~/.opencode/bin
cp opencode-orphan-killer.sh ~/.opencode/bin/
cp opencode-daily-upgrade.sh ~/.opencode/bin/
chmod +x ~/.opencode/bin/opencode-orphan-killer.sh
chmod +x ~/.opencode/bin/opencode-daily-upgrade.sh

# 2. Edit the daily-upgrade script paths to match your system:
#    - OPENCODE_BIN, BUNX, DB_PATH
#    - oh-my-opencode install flags (--claude, --openai, etc.)

# 3. Copy launchd plists (edit paths inside if your username differs)
cp com.opencode.orphan-killer.plist ~/Library/LaunchAgents/
cp com.opencode.daily-upgrade.plist ~/Library/LaunchAgents/

# 4. Load both agents
launchctl load ~/Library/LaunchAgents/com.opencode.orphan-killer.plist
launchctl load ~/Library/LaunchAgents/com.opencode.daily-upgrade.plist

# 5. Verify
launchctl list | grep opencode
```

## Quick Commands

```bash
# Check status
launchctl list | grep opencode

# Disable tonight's 3 AM nuke (agents running overnight)
launchctl unload ~/Library/LaunchAgents/com.opencode.daily-upgrade.plist

# Re-enable
launchctl load ~/Library/LaunchAgents/com.opencode.daily-upgrade.plist

# Force run orphan killer now
bash ~/.opencode/bin/opencode-orphan-killer.sh

# Emergency kill everything
pkill -KILL -f opencode; pkill -KILL -f "chrome-headless-shell"; pkill -KILL -f "ms-playwright/chromium"; pkill -KILL -f "typescript-language-server"; pkill -KILL -f "pyright-langserver"

# Check logs
tail -30 /tmp/opencode-daily-maintenance.log
```

## How the Orphan Killer Works

Two detection methods, because different process types need different checks:

### `kill_no_tty` — for opencode itself

opencode always runs in a terminal. **TTY=??** means it lost its terminal (user closed the tab, session ended) but the process survived. Active sessions have TTY=`s000`, `s001`, etc. and are never touched.

### `kill_parentless` — for child processes (LSP, Playwright, hooks)

LSP servers, headless browsers, and hooks are **always** TTY=?? even when actively in use — they're background processes by nature. TTY alone can't tell us if they're orphaned.

Instead we check **PPID=1**: when a parent process dies on macOS, its children get reparented to PID 1 (launchd). If a Playwright browser's parent agent is still alive, PPID = the agent's PID. Once the agent dies, PPID becomes 1 — that's when we kill it.

```
Agent alive:    Playwright (PPID=1791) → agent process (PID=1791) is controlling it → SAFE
Agent dead:     Playwright (PPID=1)    → reparented to launchd → ORPHAN → KILL
```

This means headed browsers actively being used by an agent are never killed, even though they show TTY=??.

---

## Complete Process Map

Every subprocess that opencode + oh-my-opencode can spawn, sourced from the actual codebases.

### KILL — They become zombies and eat RAM

| Process | What it is | Why it orphans | pkill pattern |
|---------|-----------|---------------|---------------|
| **opencode** (TTY=??) | Main app after terminal closes | No SIGHUP handler, reparents to PID 1 | `pkill -f opencode` |
| **opencode attach** | OMO tmux subagent pane | Separate OS process in tmux | `pkill -f "opencode attach"` |
| **bash/zsh -l** | Persistent login shell for AI commands | Spawned with `detached: true` | PPID-based detection |
| **comment-checker** | OMO hook | Spawned with `detached: true` | `pkill -f comment-checker` |
| **Hook commands** | Any OMO hook with a shell command | All hooks use `detached: true` on macOS | `pkill -f CLAUDE_PROJECT_DIR` |
| **Skill MCP servers** | User-configured MCP tools (stdio) | Cleanup errors silently swallowed | Varies by config |
| **Playwright Chromium** | Headless browser from dev-browser skill | Agent finishes but browser persists | `pkill -f "ms-playwright/chromium"` |
| **Playwright headless shell** | Lightweight headless Chrome | Same as above | `pkill -f "chrome-headless-shell"` |

### KILL — Long-lived LSP servers, leak on crash

All 35+ LSP language servers. Started when you open a project, supposed to die when opencode exits — but don't if opencode crashes.

<details>
<summary>Full LSP server list (click to expand)</summary>

| LSP Server | pkill pattern | Auto-downloaded? |
|-----------|---------------|-----------------|
| typescript-language-server | `pkill -f typescript-language-server` | via bun x |
| pyright-langserver | `pkill -f pyright-langserver` | Yes |
| gopls | `pkill -f gopls` | Yes |
| rust-analyzer | `pkill -f rust-analyzer` | No |
| clangd | `pkill -f clangd` | Yes |
| biome lsp-proxy | `pkill -f "biome.*lsp-proxy"` | Yes |
| lua-language-server | `pkill -f lua-language-server` | Yes |
| oxc_language_server | `pkill -f oxc_language_server` | No |
| vue-language-server | `pkill -f vue-language-server` | Yes |
| svelte-language-server | `pkill -f svelte-language-server` | Yes |
| eslintServer | `pkill -f eslintServer` | Yes |
| yaml-language-server | `pkill -f yaml-language-server` | Yes |
| intelephense (PHP) | `pkill -f intelephense` | Yes |
| sourcekit-lsp (Swift) | `pkill -f sourcekit-lsp` | No |
| zls (Zig) | `pkill -f zls` | Yes |
| jdtls (Java) | `pkill -f "org.eclipse.equinox.launcher"` | Yes |
| kotlin-lsp | `pkill -f kotlin-lsp` | Yes |
| elixir-ls | `pkill -f language_server.sh` | Yes |
| csharp-ls | `pkill -f csharp-ls` | Yes |
| fsautocomplete (F#) | `pkill -f fsautocomplete` | Yes |
| rubocop --lsp | `pkill -f "rubocop.*--lsp"` | Yes |
| terraform-ls | `pkill -f terraform-ls` | Yes |
| texlab (LaTeX) | `pkill -f texlab` | Yes |
| tinymist (Typst) | `pkill -f tinymist` | Yes |
| bash-language-server | `pkill -f bash-language-server` | Yes |
| docker-langserver | `pkill -f docker-langserver` | Yes |
| astro-ls | `pkill -f "astrojs/language-server"` | Yes |
| prisma language-server | `pkill -f "prisma.*language-server"` | No |
| dart language-server | `pkill -f "dart.*language-server"` | No |
| deno lsp | `pkill -f "deno.*lsp"` | No |
| ocamllsp | `pkill -f ocamllsp` | No |
| gleam lsp | `pkill -f "gleam.*lsp"` | No |
| clojure-lsp | `pkill -f clojure-lsp` | No |
| nixd | `pkill -f nixd` | No |
| haskell-language-server | `pkill -f haskell-language-server` | No |

</details>

### Usually Fine — Short-lived

| Process | What it is |
|---------|-----------|
| `rg` (ripgrep) | Code search — exits quickly |
| `sg` (ast-grep) | AST code search — exits quickly |
| `git` | Git commands — short-lived |
| Formatters (prettier, biome, rustfmt, etc.) | Code formatting after file write |

### Don't Kill — Not separate processes

| Process | Why it's fine |
|---------|-------------|
| Background subagent sessions | HTTP API sessions inside opencode, not OS processes |
| File watcher (@parcel/watcher) | Native module inside opencode process |
| Bun Worker thread (TUI) | Thread, not process — dies with parent |
| Clipboard (osascript, xclip) | Exits instantly |
| Editor ($EDITOR) | opencode waits for it |
| Browser (OAuth) | Intentionally outlives opencode |
| Remote MCPs (context7, exa, tavily) | HTTP — no local process |

---

## Key Architectural Findings

1. **Bash tool processes** are spawned with `detached: true` — they become process group leaders. When opencode dies, they're reparented to PID 1.

2. **Background agents are NOT separate OS processes** — they're opencode sessions via HTTP API. The opencode server manages them in-process.

3. **tmux subagent panes ARE separate OS processes** — each `opencode attach` in a tmux pane is a full OS process with title prefix `omo-subagent-`.

4. **Hook commands use `detached: true`** on Unix — the most dangerous orphan vector for user-configured hooks.

5. **Skill MCP stdio servers** cleanup errors are silently swallowed via `catch(() => {})`.

6. **opencode spawns MCP processes per tool call** (not long-lived), while oh-my-opencode's skill MCPs are long-lived.

## Source References

- opencode: [`anomalyco/opencode`](https://github.com/anomalyco/opencode) @ `f2d3a4c` / [`opencode-ai/opencode`](https://github.com/opencode-ai/opencode) @ `73ee493`
- oh-my-opencode: [`code-yeongyu/oh-my-openagent`](https://github.com/code-yeongyu/oh-my-openagent) @ `6625670`

## License

MIT
