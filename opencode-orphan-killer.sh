#!/usr/bin/env bash
LOG="/tmp/opencode-daily-maintenance.log"
KILLED=""

# TTY=?? check — for processes that normally run in a terminal (opencode itself)
kill_no_tty() {
    local label="$1" pattern="$2"
    local pids
    pids=$(pgrep -f "$pattern" 2>/dev/null || true)
    for pid in $pids; do
        local tty
        tty=$(ps -o tty= -p "$pid" 2>/dev/null | tr -d ' ' || true)
        if [[ "$tty" == "??" ]]; then
            kill -9 "$pid" 2>/dev/null || true
            KILLED="$KILLED $label($pid)"
        fi
    done
}

# PPID=1 check — for child processes that are always headless (LSP, Playwright, hooks)
# PPID=1 means parent died and process was reparented to launchd
kill_parentless() {
    local label="$1" pattern="$2"
    local pids
    pids=$(pgrep -f "$pattern" 2>/dev/null || true)
    for pid in $pids; do
        local ppid
        ppid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ' || true)
        if [[ "$ppid" == "1" ]]; then
            kill -9 "$pid" 2>/dev/null || true
            KILLED="$KILLED $label($pid)"
        fi
    done
}

kill_no_tty "opencode" "opencode"
kill_no_tty "opencode-attach" "opencode attach"

kill_parentless "comment-checker" "comment-checker"
kill_parentless "hook" "CLAUDE_PROJECT_DIR"

kill_parentless "ts-lsp" "typescript-language-server"
kill_parentless "pyright" "pyright-langserver"
kill_parentless "eslint-lsp" "eslintServer"
kill_parentless "biome-lsp" "biome.*lsp-proxy"
kill_parentless "oxc-lsp" "oxc_language_server"
kill_parentless "vue-lsp" "vue-language-server"

kill_parentless "gopls" "gopls"
kill_parentless "rust-analyzer" "rust-analyzer"
kill_parentless "clangd" "clangd"
kill_parentless "sourcekit-lsp" "sourcekit-lsp"
kill_parentless "lua-lsp" "lua-language-server"
kill_parentless "svelte-lsp" "svelte-language-server"
kill_parentless "yaml-lsp" "yaml-language-server"
kill_parentless "bash-lsp" "bash-language-server"
kill_parentless "docker-lsp" "docker-langserver"
kill_parentless "zls" "zls"
kill_parentless "jdtls" "org.eclipse.equinox.launcher"
kill_parentless "kotlin-lsp" "kotlin-lsp"
kill_parentless "elixir-ls" "language_server.sh"
kill_parentless "csharp-ls" "csharp-ls"
kill_parentless "fsauto" "fsautocomplete"
kill_parentless "rubocop-lsp" "rubocop.*--lsp"
kill_parentless "terraform-ls" "terraform-ls"
kill_parentless "texlab" "texlab"
kill_parentless "tinymist" "tinymist"
kill_parentless "intelephense" "intelephense"
kill_parentless "astro-lsp" "astrojs/language-server"
kill_parentless "prisma-lsp" "prisma.*language-server"
kill_parentless "dart-lsp" "dart.*language-server"
kill_parentless "deno-lsp" "deno.*lsp"
kill_parentless "ocamllsp" "ocamllsp"
kill_parentless "gleam-lsp" "gleam.*lsp"
kill_parentless "clojure-lsp" "clojure-lsp"
kill_parentless "nixd" "nixd"
kill_parentless "haskell-lsp" "haskell-language-server"

kill_parentless "rg" "rg --files"
kill_parentless "sg" "oh-my-opencode/bin/sg"
kill_parentless "bun-opencode" "bun.*opencode"
kill_parentless "playwright-chrome" "chrome-headless-shell"
kill_parentless "playwright-chromium" "ms-playwright/chromium"
kill_parentless "playwright-server" "server.sh --headless"

if [ -n "$KILLED" ]; then
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] Killed orphans:$KILLED" >> "$LOG"
fi
