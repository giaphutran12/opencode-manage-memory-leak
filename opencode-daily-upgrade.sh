#!/usr/bin/env bash
# =============================================================================
# opencode daily maintenance: kill leaky processes, vacuum DB, update + restart
# Managed by launchd: com.opencode.daily-upgrade
#
# Known issues addressed:
#   - Heap leak: TUI listeners, LSP maps, subagent sessions never freed (#16697)
#   - Orphan zombies: processes survive terminal close, reparent to PID 1 (#15348)
#   - SQLite bloat: auto_vacuum=OFF, no WAL checkpoint, sessions never pruned (#16729)
#   - oh-my-opencode: task() child sessions never deallocated (#1486)
# =============================================================================

set -euo pipefail

LOG="/tmp/opencode-daily-maintenance.log"
DB_PATH="$HOME/.local/share/opencode/opencode.db"
OPENCODE_BIN="$HOME/.opencode/bin/opencode"
BUNX="$HOME/.bun/bin/bunx"
SQLITE3="/usr/bin/sqlite3"
RETENTION_DAYS=20

# launchd runs with a minimal PATH — set what we need
export PATH="$HOME/.opencode/bin:$HOME/.bun/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" >> "$LOG"; }

log "========== opencode maintenance start =========="

# ─── Phase 1: Kill ALL opencode processes ────────────────────────────────────
# The memory leak is in the heap — orphaned processes hold ~4.7 GB each.
# Must kill: main process, orphans (TTY=?), LSP children, MCP servers.

log "Phase 1: Full process kill"
KILLED=0

if pgrep -f "$OPENCODE_BIN" > /dev/null 2>&1; then
    pkill -TERM -f "$OPENCODE_BIN" 2>/dev/null || true
    sleep 3
    pkill -KILL -f "$OPENCODE_BIN" 2>/dev/null || true
    KILLED=1
    log "  Killed opencode main processes"
fi

ORPHAN_PIDS=$(ps aux | awk '/opencode/ && $7 == "??" && !/awk/ && !/grep/ && !/daily-upgrade/ && !/orphan-killer/ {print $2}')
if [ -n "$ORPHAN_PIDS" ]; then
    echo "$ORPHAN_PIDS" | xargs kill -9 2>/dev/null || true
    log "  Killed orphans: $ORPHAN_PIDS"
    KILLED=1
fi

KILL_PATTERNS=(
    # OMO processes
    "opencode attach"
    "comment-checker"
    "bun.*opencode"
    "CLAUDE_PROJECT_DIR"
    # LSP servers — your languages (TS/JS, Python)
    "typescript-language-server"
    "pyright-langserver"
    "eslintServer"
    "biome.*lsp-proxy"
    "oxc_language_server"
    "vue-language-server"
    # LSP servers — other languages (may appear from project detection)
    "gopls"
    "rust-analyzer"
    "clangd"
    "sourcekit-lsp"
    "lua-language-server"
    "svelte-language-server"
    "yaml-language-server"
    "bash-language-server"
    "docker-langserver"
    "intelephense"
    "astrojs/language-server"
    "zls"
    "org.eclipse.equinox.launcher"
    "kotlin-lsp"
    "language_server.sh"
    "csharp-ls"
    "fsautocomplete"
    "rubocop.*--lsp"
    "terraform-ls"
    "texlab"
    "tinymist"
    "prisma.*language-server"
    "dart.*language-server"
    "deno.*lsp"
    "ocamllsp"
    "gleam.*lsp"
    "clojure-lsp"
    "nixd"
    "haskell-language-server"
    # MCP servers
    "opencode.*mcp"
    "opencode.*serve"
    # Tool binaries
    "oh-my-opencode/bin/sg"
    "oh-my-opencode/bin/rg"
    "chrome-headless-shell"
    "ms-playwright/chromium"
    "server.sh --headless"
)
for pattern in "${KILL_PATTERNS[@]}"; do
    if pgrep -f "$pattern" > /dev/null 2>&1; then
        pkill -KILL -f "$pattern" 2>/dev/null || true
        log "  Killed: $pattern"
        KILLED=1
    fi
done

rm -rf "$HOME/.opencode/node_modules/.cache/" 2>/dev/null && log "  Cleared OMO cache" || true

if [ "$KILLED" -eq 0 ]; then
    log "  No opencode processes found to kill"
fi

# ─── Phase 2: SQLite DB maintenance ─────────────────────────────────────────
# DB has auto_vacuum=OFF and sessions are never pruned. 1 GB+ is common.

if [ -f "$DB_PATH" ]; then
    DB_SIZE_BEFORE=$(du -sh "$DB_PATH" | cut -f1)
    log "Phase 2: DB maintenance (current size: $DB_SIZE_BEFORE)"

    $SQLITE3 "$DB_PATH" <<-SQL 2>> "$LOG" || log "  WARN: DB prune failed (opencode may be locking it)"
		PRAGMA foreign_keys = ON;
		DELETE FROM session
		WHERE time_created < (strftime('%s','now','-${RETENTION_DAYS} days') * 1000);
		DELETE FROM part WHERE session_id NOT IN (SELECT id FROM session);
		DELETE FROM message WHERE session_id NOT IN (SELECT id FROM session);
		DELETE FROM todo WHERE session_id NOT IN (SELECT id FROM session);
		PRAGMA wal_checkpoint(TRUNCATE);
		VACUUM;
SQL

    DB_SIZE_AFTER=$(du -sh "$DB_PATH" | cut -f1)
    log "  DB size: $DB_SIZE_BEFORE -> $DB_SIZE_AFTER"
else
    log "Phase 2: DB not found at $DB_PATH — skipping"
fi

# ─── Phase 3: Update opencode binary ────────────────────────────────────────

log "Phase 3: Updating opencode binary"
if [ -x "$OPENCODE_BIN" ]; then
    CURRENT_VER=$("$OPENCODE_BIN" --version 2>/dev/null || echo "unknown")
    log "  Current version: $CURRENT_VER"

    "$OPENCODE_BIN" upgrade >> "$LOG" 2>&1 || log "  WARN: opencode upgrade failed (non-fatal)"

    NEW_VER=$("$OPENCODE_BIN" --version 2>/dev/null || echo "unknown")
    log "  After upgrade: $NEW_VER"
else
    log "  WARN: opencode binary not found at $OPENCODE_BIN"
fi

# ─── Phase 4: Update oh-my-opencode plugin ───────────────────────────────────
# The installer deep-merges config — user customizations in oh-my-opencode.json
# are preserved. Auth tokens, skills, sessions are never touched.

log "Phase 4: Updating oh-my-opencode plugin"
if [ -x "$BUNX" ]; then
    "$BUNX" oh-my-opencode@latest install --no-tui \
        --claude=max20 --openai=yes --gemini=yes --copilot=no --zai-coding-plan=yes \
        >> "$LOG" 2>&1 || log "  WARN: oh-my-opencode update failed (non-fatal)"
    log "  oh-my-opencode plugin updated"
else
    log "  WARN: bunx not found at $BUNX — skipping plugin update"
fi

# ─── Phase 5: Summary ───────────────────────────────────────────────────────

MEM_FREE=$(vm_stat 2>/dev/null | awk '/Pages free/ {gsub(/\./,"",$3); printf "%.0f MB", $3 * 4096 / 1024 / 1024}')
log "Phase 5: Done. Free memory: ${MEM_FREE:-unknown}"
log "========== opencode maintenance end ============"
log ""
