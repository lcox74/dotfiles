#!/usr/bin/env bash
set -Eeuo pipefail

if [[ $EUID -eq 0 ]]; then
    echo "Run this script as your normal WSL user, not with sudo."
    exit 1
fi

ZSHRC="$HOME/.zshrc"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

append_once() {
    local line="$1"

    touch "$ZSHRC"
    grep -qxF -- "$line" "$ZSHRC" ||
        printf '%s\n' "$line" >>"$ZSHRC"
}

# System packages.
#
# I would keep a full `apt-get upgrade` separate from this development
# bootstrap script.
sudo apt-get update
sudo apt-get install -y \
    build-essential \
    ca-certificates \
    curl \
    fd-find \
    git \
    ripgrep \
    tree-sitter-cli \
    unzip \
    xz-utils \
    zsh \
    python3-full \
    python3-pip \
    python3-venv

mkdir -p "$HOME/.local/bin" "$HOME/.config"

# Ubuntu calls the fd executable "fdfind".
ln -sf "$(command -v fdfind)" "$HOME/.local/bin/fd"

# ---------------------------------------------------------------------------
# Zsh and Oh My Zsh
# ---------------------------------------------------------------------------

# Download the installer to a file first: a failed `curl` inside
# `sh -c "$(...)"` would expand to an empty script and succeed silently.
if [[ ! -d "$HOME/.oh-my-zsh" ]]; then
    curl -fsSLo "$TMP_DIR/omz-install.sh" \
        https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh
    sh "$TMP_DIR/omz-install.sh" --unattended
fi

# Powerlevel10k.
P10K_DIR="$HOME/.oh-my-zsh/custom/themes/powerlevel10k"

if [[ -d "$P10K_DIR/.git" ]]; then
    git -C "$P10K_DIR" pull --ff-only
else
    git clone --depth=1 \
        https://github.com/romkatv/powerlevel10k.git \
        "$P10K_DIR"
fi

if grep -q '^ZSH_THEME=' "$ZSHRC"; then
    sed -i.bak \
        's|^ZSH_THEME=.*|ZSH_THEME="powerlevel10k/powerlevel10k"|' \
        "$ZSHRC"
else
    printf '%s\n' \
        'ZSH_THEME="powerlevel10k/powerlevel10k"' \
        >>"$ZSHRC"
fi

# Use one PATH entry rather than appending several overlapping entries.
append_once \
    'export PATH="/usr/local/bin:$HOME/.local/bin:/usr/local/go/bin:$HOME/go/bin:$PATH"'

# Make Zsh the default shell. This takes effect after restarting WSL.
if [[ "$(getent passwd "$USER" | cut -d: -f7)" != "$(command -v zsh)" ]]; then
    sudo chsh -s "$(command -v zsh)" "$USER"
fi

# ---------------------------------------------------------------------------
# NVM and Node.js
# ---------------------------------------------------------------------------

export NVM_DIR="$HOME/.nvm"

if [[ ! -s "$NVM_DIR/nvm.sh" ]]; then
    NVM_VERSION="$(
        curl -fsSL https://api.github.com/repos/nvm-sh/nvm/releases/latest |
            python3 -c 'import json, sys; print(json.load(sys.stdin)["tag_name"])'
    )"

    curl -fsSL \
        "https://raw.githubusercontent.com/nvm-sh/nvm/${NVM_VERSION}/install.sh" |
        PROFILE="$ZSHRC" bash
fi

# Load NVM into this Bash process. Do not source ~/.zshrc from Bash.
# NVM does not support `set -u`, so relax it while nvm runs.
set +u
# shellcheck disable=SC1090,SC1091
. "$NVM_DIR/nvm.sh"

nvm install --lts
nvm alias default 'lts/*'
set -u

# ---------------------------------------------------------------------------
# Go
# ---------------------------------------------------------------------------

# Resolves to the latest stable version, e.g. "go1.26.5".
GO_VERSION="$(curl -fsSL 'https://go.dev/VERSION?m=text')"
GO_VERSION="${GO_VERSION%%$'\n'*}"

GO_ARCH="$(dpkg --print-architecture)"

case "$GO_ARCH" in
amd64 | arm64) ;;
*)
    echo "Unsupported Go architecture: $GO_ARCH"
    exit 1
    ;;
esac

GO_ARCHIVE="${GO_VERSION}.linux-${GO_ARCH}.tar.gz"

curl -fsSLo "$TMP_DIR/$GO_ARCHIVE" \
    "https://dl.google.com/go/$GO_ARCHIVE"

# The checksum comes from the same server as the archive, so this only
# guards against corrupted downloads, not a compromised server.
GO_SHA256="$(curl -fsSL "https://dl.google.com/go/${GO_ARCHIVE}.sha256")"

printf '%s  %s\n' \
    "$GO_SHA256" \
    "$TMP_DIR/$GO_ARCHIVE" |
    sha256sum -c -

sudo rm -rf /usr/local/go
sudo tar -C /usr/local -xzf "$TMP_DIR/$GO_ARCHIVE"

# ---------------------------------------------------------------------------
# Neovim
# ---------------------------------------------------------------------------

# The official tarball avoids requiring snapd/systemd in WSL. The "stable"
# release tag tracks the latest stable version. Stable releases do not
# publish checksums, so this relies on TLS to github.com.
case "$(dpkg --print-architecture)" in
amd64)
    NVIM_ARCH="x86_64"
    ;;
arm64)
    NVIM_ARCH="arm64"
    ;;
*)
    echo "Unsupported Neovim architecture: $(dpkg --print-architecture)"
    exit 1
    ;;
esac

NVIM_ARCHIVE="nvim-linux-${NVIM_ARCH}.tar.gz"

curl -fsSLo "$TMP_DIR/$NVIM_ARCHIVE" \
    "https://github.com/neovim/neovim/releases/download/stable/${NVIM_ARCHIVE}"

sudo rm -rf /opt/nvim
sudo mkdir -p /opt/nvim

sudo tar \
    -C /opt/nvim \
    --strip-components=1 \
    -xzf "$TMP_DIR/$NVIM_ARCHIVE"

sudo ln -sf /opt/nvim/bin/nvim /usr/local/bin/nvim

# Make newly installed commands available to this Bash process.
export PATH="/usr/local/bin:$HOME/.local/bin:/usr/local/go/bin:$HOME/go/bin:$PATH"
hash -r

# ---------------------------------------------------------------------------
# Neovim configuration
# ---------------------------------------------------------------------------

NVIM_CONFIG="$HOME/.config/nvim"

if [[ -d "$NVIM_CONFIG/.git" ]]; then
    git -C "$NVIM_CONFIG" pull --ff-only
elif [[ -e "$NVIM_CONFIG" ]]; then
    echo "$NVIM_CONFIG already exists and is not a Git repository."
    echo "Not overwriting it."
    exit 1
else
    git clone \
        https://github.com/lcox74/nvim \
        "$NVIM_CONFIG"
fi

# ---------------------------------------------------------------------------
# Verification
# ---------------------------------------------------------------------------

printf '\nInstalled:\n'

zsh --version
node --version
npm --version
go version
nvim --version | head -n1

cat <<'MESSAGE'

Setup complete.

Close all WSL and Windows Terminal sessions, then reopen Ubuntu.

Run the Powerlevel10k wizard:

  p10k configure

Then start Neovim and install/update the plugins:

  nvim -c 'lua vim.pack.update()'

In Neovim's package confirmation buffer, run:

  :write

Afterwards, run:

  :checkhealth config

MESSAGE
