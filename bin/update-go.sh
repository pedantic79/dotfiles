#!/usr/bin/env bash
#
# Install or update Go on Linux, without root or an existing Go install.
# Safe to re-run: only missing or incorrect pieces are changed.
#
#   ~/sdk/go<version>     toolchain (same layout as golang.org/dl)
#   ~/sdk/go              -> go<version>
#   ~/bin/{go,gofmt}      -> ../sdk/go/bin/{go,gofmt}

set -euo pipefail

SDK_DIR="$HOME/sdk"
BIN_DIR="$HOME/bin"
VERSION_RE='^go[0-9]+(\.[0-9]+)*((rc|beta)[0-9]+)?$'

usage() {
    cat <<USAGE
Usage: ${0##*/} [--prune] [version]

Installs the latest stable Go, or the given version (e.g. 1.24.2).

  --prune     remove other versions from ~/sdk, and their golang.org/dl
              wrappers from the Go bin directory
  -h, --help  show this help
USAGE
}

die() {
    echo "ERROR: $*" >&2
    exit 1
}

fetch() {
    curl --fail --silent --show-error --location --retry 3 --proto '=https' "$@"
}

# link <target> <path>: point the symlink at target, unless it already is.
link() {
    local target="$1" path="$2"

    [ "$(readlink "$path" || true)" != "$target" ] || return 0
    if [ -e "$path" ] && [ ! -L "$path" ]; then
        die "$path exists and is not a symlink, refusing to replace it"
    fi
    ln -sfT "$target" "$path"
    echo "Linked $path -> $target"
}

# golang.org/dl writes the same marker once a toolchain is fully unpacked.
is_installed() {
    [ -f "$SDK_DIR/$1/.unpacked-success" ] && [ -x "$SDK_DIR/$1/bin/go" ]
}

install_go() {
    local version="$1" arch archive url sha256

    case "$(uname -m)" in
        x86_64) arch=amd64 ;;
        aarch64) arch=arm64 ;;
        *) die "unsupported architecture $(uname -m)" ;;
    esac
    archive="$version.linux-$arch.tar.gz"
    url="https://dl.google.com/go/$archive"

    # Unpack beside the destination so the final mv is an atomic rename.
    WORK_DIR=$(mktemp -d "$SDK_DIR/.update-go.XXXXXX")
    trap 'rm -rf "$WORK_DIR"' EXIT

    echo "Downloading $url"
    sha256=$(fetch "$url.sha256") || die "could not find $version for linux-$arch"
    fetch --output "$WORK_DIR/$archive" "$url"
    echo "$sha256  $WORK_DIR/$archive" | sha256sum --check --quiet ||
        die "checksum mismatch for $archive"

    tar -C "$WORK_DIR" -xzf "$WORK_DIR/$archive"
    GOTOOLCHAIN=local "$WORK_DIR/go/bin/go" version >/dev/null
    touch "$WORK_DIR/go/.unpacked-success"

    # Anything already here is an incomplete install.
    rm -rf "${SDK_DIR:?}/$version"
    mv -T "$WORK_DIR/go" "$SDK_DIR/$version"
    echo "Installed $SDK_DIR/$version"
}

prune() {
    local keep="$1" gopath path name

    gopath=$("$SDK_DIR/$keep/bin/go" env GOPATH)
    for path in "$SDK_DIR"/go* "${gopath%%:*}"/bin/go*; do
        name=${path##*/}
        if [ -e "$path" ] && [[ $name =~ $VERSION_RE ]] && [ "$name" != "$keep" ]; then
            rm -rf "$path"
            echo "Removed $path"
        fi
    done
}

main() {
    local version="" prune=false

    while [ $# -gt 0 ]; do
        case "$1" in
            --prune) prune=true ;;
            -h | --help)
                usage
                return
                ;;
            -*) die "unknown option $1 (see --help)" ;;
            *)
                [ -z "$version" ] || die "expected at most one version"
                [ -n "$1" ] || die "version is empty"
                version="go${1#go}"
                ;;
        esac
        shift
    done

    [ "$(uname -s)" = "Linux" ] || die "this script only supports Linux"

    if [ -z "$version" ]; then
        # The first line is the version, the second its release time.
        version=$(fetch 'https://go.dev/VERSION?m=text') || die "could not look up the latest version"
        version=${version%%$'\n'*}
    fi
    [[ $version =~ $VERSION_RE ]] || die "invalid Go version '$version'"

    mkdir -p "$SDK_DIR" "$BIN_DIR"
    if is_installed "$version"; then
        echo "$version is already installed"
    else
        install_go "$version"
    fi

    link "$version" "$SDK_DIR/go"
    link ../sdk/go/bin/go "$BIN_DIR/go"
    link ../sdk/go/bin/gofmt "$BIN_DIR/gofmt"

    if [ "$prune" = true ]; then
        prune "$version"
    fi
}

main "$@"
