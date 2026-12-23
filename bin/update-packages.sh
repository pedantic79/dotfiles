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

# Run one update step and remember whether it failed, so that it does not stop
# the steps after it. Calling the step with "||" or "if" would turn off "set -e"
# inside it, so run it in a subshell that sets its own.
#
# Ctrl-C stops the whole run. The status check also covers sudo, which can run
# its command in a separate terminal, where Ctrl-C never reaches this script.
# If apt turns that into an ordinary failure, the next step starts and needs a
# second Ctrl-C.
failed=()
step() {
    local status

    set +e
    (
        trap 'exit 130' INT
        set -e
        "$@"
    )
    status=$?
    set -e

    [ "$status" -ne 130 ] || exit 130
    [ "$status" -eq 0 ] || failed+=("$*")
}

update_system() {
    info "Running OS-specific package manager updates..."
    if [ "$OS" = "Darwin" ]; then
        if command -v brew >/dev/null 2>&1; then
            brew update
            brew upgrade --yes
            brew cleanup -s --prune 0
        fi
    elif [ -e "/etc/debian_version" ]; then
        sudo apt -y update
        sudo apt -y upgrade
    fi
}

update_appimages() {
    local tool="$HOME/.appimage/appimageupdatetool-$ARCH.AppImage"
    [ "$OS" = "Linux" ] && [ -x "$tool" ] || return 0

    info "Updating AppImages..."
    local i status=0
    for i in "$HOME/.appimage/"*.[Aa]pp[Ii]mage; do
        [ -e "$i" ] || continue
        "$tool" "$i" || status=1
    done
    return "$status"
}

# Oh My Zsh already has this directory in fpath. The cargo file only loads the
# completions of the active toolchain, so it also follows toolchain switches.
update_rust_completions() {
    [ -n "${ZSH:-}" ] && [ -d "$ZSH" ] || return 0

    local dir="$ZSH/cache/completions" cargo rustup
    cargo=$(rustup completions zsh cargo)
    rustup=$(rustup completions zsh)

    mkdir -p "$dir"
    printf '%s\n' "$cargo" >"$dir/_cargo"
    printf '%s\n' "$rustup" >"$dir/_rustup"
}

update_rust() {
    if command -v rustup >/dev/null 2>&1; then
        info "Updating Rust toolchains..."
        rustup update
        update_rust_completions
    fi

    if command -v cargo-install-update >/dev/null 2>&1; then
        info "Updating cargo packages..."
        if command -v rustup >/dev/null 2>&1 && rustup toolchain list | grep '^stable' >/dev/null; then
            cargo +stable install-update --all
        else
            cargo install-update --all
        fi
    fi
}

update_python() {
    if command -v uv >/dev/null 2>&1; then
        info "Updating python tools..."
        # On Darwin/macOS, Homebrew manages upgrading uv. Elsewhere, "uv self
        # update" fails if a package manager installed uv, so ignore that.
        if [ "${OS:-}" != "Darwin" ]; then
            uv self update || true
        fi
        uv tool upgrade --all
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
    "$bun" upgrade
}

update_neovim() {
    command -v nvim >/dev/null 2>&1 || return 0

    info "Updating Neovim plugins..."
    # Lazy's headless output is verbose and always exits 0, so run the update
    # quietly, report only failed tasks, and exit non-zero if any failed.
    # The trailing "+cquit 1" catches Lua errors that skip the final qall.
    #
    # nvim-treesitter's build hook starts parser updates without waiting for
    # them, so qall would kill them mid-build. Updating again waits for those
    # builds, but only for 60 seconds each and without seeing whether they
    # failed. A second pass retries what is still out of date, so use its
    # result. A build that fails after those 60 seconds can still be missed;
    # the next run retries it.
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
  local ok, result
  for _ = 1, 2 do
    ok, result = ts.update():pwait(10 * 60 * 1000)
  end

  if not (ok and result) then
    failed = true
    io.stderr:write(("[nvim-treesitter] parser update failed: %s\n"):format(ok and "see the output above" or tostring(result)))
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

update_omz() {
    [ -n "${ZSH:-}" ] && [ -f "$ZSH/tools/upgrade.sh" ] || return 0

    info "Updating Oh My Zsh..."
    "$ZSH/tools/upgrade.sh"
    printf 'LAST_EPOCH=%d\n' $(($(date +%s) / 86400)) >|"$ZSH/cache/.zsh-update"
}

# Determine OS and Architecture
OS=$(uname -s)
ARCH=$(uname -m)

if [ "$OS" != "Darwin" ] && [ "$OS" != "Linux" ]; then
    echo "ERROR: Unsupported OS $OS" >&2
    exit 1
fi

step update_system
step update_appimages

step update_repo "$HOME/.dotfiles"
step update_repo "$HOME/.omz_custom"

step update_rust
step update_python
step update_bun
step update_neovim
step update_omz

if [ "${#failed[@]}" -gt 0 ]; then
    echo "Failed steps:" >&2
    printf '  %s\n' "${failed[@]}" >&2
    exit 1
fi
