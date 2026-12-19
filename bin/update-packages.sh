#!/usr/bin/env bash

# Exit immediately if a command exits with a non-zero status,
# treat unset variables as an error, and prevent masking pipeline errors.
set -euo pipefail

# Setup colors for stdout messages if connected to a TTY
if [ -t 1 ]; then
    CYAN=$'\e[36m'
    NORMAL=$'\e[0m'
else
    CYAN=""
    NORMAL=""
fi

info() {
    echo "${CYAN}$1${NORMAL}"
}

update_rust() {
    if command -v rustup >/dev/null 2>&1; then
        info "Updating Rust toolchains..."
        rustup update
    fi

    if command -v cargo-install-update >/dev/null 2>&1; then
        info "Updating cargo packages..."
        if command -v rustup >/dev/null 2>&1 && rustup toolchain list | grep -q '^stable'; then
            cargo +stable install-update --all
        else
            cargo install-update --all
        fi
    fi
}

update_python() {
    if command -v uv >/dev/null 2>&1; then
        info "Updating python tools..."
        # On Darwin/macOS, Homebrew manages upgrading uv.
        if [ "${OS:-}" != "Darwin" ]; then
            uv self update || true
        fi
        uv tool upgrade --all || true
    fi
}

update_bun() {
    # On Darwin/macOS, Homebrew manages upgrading bun.
    [ "${OS:-}" = "Linux" ] || return 0

    # Only self-update the official installer's copy. "bun upgrade" replaces the
    # binary in place, which would clobber one owned by a package manager.
    local bun="${BUN_INSTALL:-$HOME/.bun}/bin/bun"
    [ -x "$bun" ] || return 0

    info "Updating bun..."
    "$bun" upgrade || true
}

update_neovim() {
    command -v nvim >/dev/null 2>&1 || return 0

    info "Updating Neovim plugins..."
    # Lazy's headless output is verbose and always exits 0, so run the update
    # quietly, report only failed tasks, and exit non-zero if any failed.
    # The trailing "+cquit 1" catches Lua errors that skip the final qall.
    #
    # nvim-treesitter's build hook starts parser updates without waiting for
    # them, so qall would kill them mid-build. Run the update again and block
    # on it; parsers already being built are awaited, not rebuilt.
    #
    # Parser builds need the tree-sitter CLI, which LazyVim installs with
    # Mason. Mason only adds its bin directory to PATH once it loads, which
    # never happens in this headless run, so add it before updating.
    local script='
vim.env.PATH = vim.fn.stdpath("data") .. "/mason/bin:" .. vim.env.PATH

local Config = require("lazy.core.config")
Config.options.headless = { process = false, log = false, task = false, colors = false }
require("lazy").update({ wait = true, show = false })

local failed = false
for _, plugin in pairs(Config.plugins) do
  for _, task in ipairs(plugin._.tasks or {}) do
    if task:has_errors() then
      failed = true
      io.stderr:write(("[%s] %s failed:\n%s\n"):format(plugin.name, task.name, task:output(vim.log.levels.ERROR)))
    end
  end
end

local has_ts, ts = pcall(require, "nvim-treesitter")
if has_ts and ts.get_installed then
  local ok, result = ts.update():pwait(10 * 60 * 1000)
  if not (ok and result) then
    failed = true
    io.stderr:write(("[nvim-treesitter] parser update failed: %s\n"):format(ok and "see :TSLog" or tostring(result)))
  end
end

vim.cmd(failed and "cquit 1" or "qall!")
'
    local output
    if ! output=$(nvim --headless "+lua $script" "+cquit 1" 2>&1); then
        echo "$output" >&2
        return 1
    fi
}

update_repo() {
    local repo="$1"

    if [ -d "$repo" ]; then
        info "Updating repository: $repo"
        (cd "$repo" && git up)
    fi
}

# Determine OS and Architecture
OS=$(uname -s)
ARCH=$(uname -m)

info "Running OS-specific package manager updates..."
if [ "$OS" = "Darwin" ]; then
    if command -v brew >/dev/null 2>&1; then
        brew update
        brew upgrade --yes
        brew cleanup -s --prune 0
    fi
elif [ "$OS" = "Linux" ]; then
    if [ -e "/etc/debian_version" ]; then
        sudo apt -y update && sudo apt -y upgrade
    fi

    if [ -x "$HOME/.appimage/appimageupdatetool-$ARCH.AppImage" ]; then
        for i in "$HOME/.appimage/"*.[Aa]pp[Ii]mage; do
            [ -e "$i" ] || continue
            "$HOME/.appimage/appimageupdatetool-$ARCH.AppImage" "$i"
        done
    fi
else
    echo "ERROR: Unsupported OS $OS"
    exit 1
fi

# Git repositories updates
info "Updating repositories..."
update_repo "$HOME/.dotfiles"
update_repo "$HOME/.omz_custom"

# Run language package updates
update_rust
update_python
update_bun
update_neovim

# ZSH update checking
if [ -n "${ZSH:-}" ] && [ -d "$ZSH" ]; then
    info "Updating Oh My Zsh..."
    if [ -f "$ZSH/tools/upgrade.sh" ]; then
        "$ZSH/tools/upgrade.sh" &&
            printf 'LAST_EPOCH=%d\n' $((EPOCHSECONDS / 86400)) >|"$ZSH/cache/.zsh-update"
    fi
fi
