#!/usr/bin/env bash
# Full install: nvim + tmux + shell + Rust + Go + Node + gh + lazygit + tree-sitter
#               + fzf + NerdFont + ghostty (terminal + config)
# Linux (Debian/Ubuntu via apt, Arch via pacman) + pinned release binaries.
# macOS Apple Silicon: Homebrew (Brewfile). macOS Intel: pinned release binaries.
set -euo pipefail

OS="$(uname -s)"     # Linux or Darwin — every OS-specific branch keys off this
case "$OS" in
  Linux|Darwin) ;;
  *) echo "error: unsupported OS $OS (Linux and macOS only)" >&2; exit 1 ;;
esac

DOTFILES="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ARCH="$(uname -m)"   # x86_64 or aarch64 (Linux), x86_64 or arm64 (macOS)

# Where the CLI tools come from. Homebrew publishes no Intel bottles for recent
# macOS (none at all on macOS 26), so `brew install` there compiles everything
# from source — Rust, Node and LLVM included — and takes hours. Intel Macs use
# the same pinned release binaries as Linux instead; Apple Silicon keeps Homebrew.
if [ "$OS" = Darwin ] && [ "$ARCH" = x86_64 ]; then
  TOOLS_FROM=binaries
elif [ "$OS" = Darwin ]; then
  TOOLS_FROM=brew
else
  TOOLS_FROM=binaries
fi

# Distro id for the Linux package-manager branch (Debian/Ubuntu apt vs Arch pacman).
DISTRO=""
if [ "$OS" = Linux ] && [ -r /etc/os-release ]; then
  . /etc/os-release
  DISTRO="${ID:-}"
fi

# Retry transient network errors on downloads (flaky HTTP/2, refused conns).
CURL_RETRY=(--retry 3 --retry-delay 2 --retry-connrefused)

# ── pinned tool versions ─────────────────────────────────────────────────────
# Single source of truth. To upgrade a tool: bump its line, commit, and re-run
# ./install.sh — the version-aware guards below will replace the old binary.
# Renovate opens bump PRs automatically (see renovate.json); the `# renovate:`
# comment on the line ABOVE each pin maps it to its upstream source — keep them.
# These pins cover Linux and Intel macOS; Apple Silicon takes current Homebrew
# versions (Brewfile). The tmux/ripgrep/fd pins are Intel-macOS-only (Linux
# gets those from apt/pacman).
#
# renovate: datasource=github-releases depName=neovim/neovim
NVIM_VERSION=0.12.7
# renovate: datasource=golang-version depName=go
GO_VERSION=1.27.4
# renovate: datasource=github-releases depName=cli/cli
GH_VERSION=2.106.1
# renovate: datasource=github-releases depName=jesseduffield/lazygit
LAZYGIT_VERSION=0.67.0
# renovate: datasource=github-releases depName=tree-sitter/tree-sitter
TREE_SITTER_VERSION=0.27.2
# renovate: datasource=node-version depName=node versioning=node
NODE_VERSION=26.14.0
# renovate: datasource=github-releases depName=junegunn/fzf
FZF_VERSION=0.75.0
# renovate: datasource=github-releases depName=tmux/tmux-builds
TMUX_VERSION=3.8
# renovate: datasource=github-releases depName=BurntSushi/ripgrep
RIPGREP_VERSION=16.0.0
# renovate: datasource=github-releases depName=sharkdp/fd
FD_VERSION=10.5.2
# renovate: datasource=github-releases depName=ryanoasis/nerd-fonts
NERD_FONT_VERSION=3.5.1
# renovate: datasource=github-releases depName=mkasberg/ghostty-ubuntu versioning=loose
GHOSTTY_DEB_RELEASE=1.4.0-0-ppa2

# Run with sudo when not root (containers run as root; desktops don't)
maybe_sudo() { [ "$(id -u)" -eq 0 ] && "$@" || sudo "$@"; }

load_brew() {
  # Put Homebrew on PATH if it's installed but this shell hasn't loaded it.
  local b
  command -v brew &>/dev/null && return
  for b in /opt/homebrew/bin/brew /usr/local/bin/brew; do   # Apple Silicon, Intel
    if [ -x "$b" ]; then eval "$("$b" shellenv)"; return; fi
  done
}

install_brew_packages() {
  # Apple Silicon: CLI tools + Nerd Font from the Brewfile. --no-upgrade installs
  # only what's missing; upgrading stays a deliberate `brew upgrade`.
  load_brew
  if ! command -v brew &>/dev/null; then
    echo "error: Homebrew is required on macOS — install it from https://brew.sh, then re-run" >&2
    exit 1
  fi
  brew bundle install --no-upgrade --file="$DOTFILES/Brewfile"
}

install_packages() {
  if [ "$DISTRO" = "arch" ]; then
    # Arch: pacman. The Arch package is `fd` (not Debian's `fd-find`). git+curl
    # are installed here, before install.sh's later `git clone` (tmux plugins)
    # needs them — the CI container has no git preinstalled (tarball checkout).
    # -Syu, not -Sy: Arch does not support partial upgrades. With -Sy, new
    # packages land on an old base (e.g. gtk4 4.24 on an older glib2, so
    # ghostty fails with "undefined symbol: g_timeout_source_new_ns").
    maybe_sudo pacman -Syu --noconfirm --needed \
      git curl unzip tmux ripgrep fd \
      base-devel xclip fontconfig
    return
  fi
  maybe_sudo apt-get update -qq
  maybe_sudo apt-get install -y \
    git curl unzip tmux ripgrep fd-find \
    build-essential xclip fontconfig
}

install_mac_base() {
  # Intel macOS: git and the C toolchain (rustup's linker, nvim-treesitter's
  # parser builds) come from the Xcode Command Line Tools. /usr/bin/git is only
  # a stub until they're installed, so check for them rather than for git.
  if ! xcode-select -p &>/dev/null; then
    echo "error: the Xcode Command Line Tools are required — run: xcode-select --install" >&2
    echo "       then re-run ./install.sh" >&2
    exit 1
  fi
}

install_tmux() {
  # Intel macOS only (Linux uses apt/pacman). Official static build, no deps.
  local have; have=$("$HOME/.local/bin/tmux" -V 2>/dev/null | awk '{print $2}' || true)
  if [ "$have" = "$TMUX_VERSION" ]; then
    echo "tmux $TMUX_VERSION already installed"; return
  fi
  echo "installing tmux $TMUX_VERSION ($ARCH)..."
  local tmp; tmp=$(mktemp -d)
  curl -fL "${CURL_RETRY[@]}" "https://github.com/tmux/tmux-builds/releases/download/v${TMUX_VERSION}/tmux-${TMUX_VERSION}-macos-${ARCH}.tar.gz" \
    -o "$tmp/tmux.tar.gz"
  tar -xf "$tmp/tmux.tar.gz" -C "$tmp" tmux
  mkdir -p "$HOME/.local/bin"
  install -m755 "$tmp/tmux" "$HOME/.local/bin/tmux"
  rm -rf "$tmp"
  echo "installed $("$HOME/.local/bin/tmux" -V)"
}

install_ripgrep() {
  # Intel macOS only (Linux uses apt/pacman).
  local have; have=$("$HOME/.local/bin/rg" --version 2>/dev/null | head -1 | awk '{print $2}' || true)
  if [ "$have" = "$RIPGREP_VERSION" ]; then
    echo "ripgrep $RIPGREP_VERSION already installed"; return
  fi
  echo "installing ripgrep $RIPGREP_VERSION ($ARCH)..."
  local dir="ripgrep-${RIPGREP_VERSION}-${ARCH}-apple-darwin"
  local tmp; tmp=$(mktemp -d)
  curl -fL "${CURL_RETRY[@]}" "https://github.com/BurntSushi/ripgrep/releases/download/${RIPGREP_VERSION}/${dir}.tar.gz" \
    -o "$tmp/rg.tar.gz"
  tar -xf "$tmp/rg.tar.gz" -C "$tmp" "$dir/rg"
  mkdir -p "$HOME/.local/bin"
  install -m755 "$tmp/$dir/rg" "$HOME/.local/bin/rg"
  rm -rf "$tmp"
  echo "installed $("$HOME/.local/bin/rg" --version | head -1)"
}

install_fd() {
  # Intel macOS only (Linux uses apt/pacman).
  local have; have=$("$HOME/.local/bin/fd" --version 2>/dev/null | awk '{print $2}' || true)
  if [ "$have" = "$FD_VERSION" ]; then
    echo "fd $FD_VERSION already installed"; return
  fi
  echo "installing fd $FD_VERSION ($ARCH)..."
  local dir="fd-v${FD_VERSION}-${ARCH}-apple-darwin"
  local tmp; tmp=$(mktemp -d)
  curl -fL "${CURL_RETRY[@]}" "https://github.com/sharkdp/fd/releases/download/v${FD_VERSION}/${dir}.tar.gz" \
    -o "$tmp/fd.tar.gz"
  tar -xf "$tmp/fd.tar.gz" -C "$tmp" "$dir/fd"
  mkdir -p "$HOME/.local/bin"
  install -m755 "$tmp/$dir/fd" "$HOME/.local/bin/fd"
  rm -rf "$tmp"
  echo "installed $("$HOME/.local/bin/fd" --version)"
}

install_nvim() {
  local have; have=$(nvim --version 2>/dev/null | head -1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true)
  if [ "$have" = "$NVIM_VERSION" ]; then
    echo "neovim $NVIM_VERSION already installed"; return
  fi
  local dir
  case "$OS/$ARCH" in
    Linux/x86_64)  dir="nvim-linux-x86_64" ;;
    Linux/aarch64) dir="nvim-linux-arm64"  ;;
    Darwin/x86_64) dir="nvim-macos-x86_64" ;;
    *) echo "error: unsupported platform $OS/$ARCH for nvim install" >&2; exit 1 ;;
  esac
  echo "installing neovim $NVIM_VERSION ($ARCH)..."
  local tmp; tmp=$(mktemp -d)
  curl -fsL "${CURL_RETRY[@]}" "https://github.com/neovim/neovim/releases/download/v${NVIM_VERSION}/${dir}.tar.gz" \
    | tar xz -C "$tmp"
  if [ "$OS" = Darwin ]; then
    # User-scoped on macOS: no sudo, and /usr/local belongs to Homebrew on Intel.
    rm -rf "$HOME/.local/nvim"
    mkdir -p "$HOME/.local/bin"
    mv "$tmp/$dir" "$HOME/.local/nvim"
    ln -sfn "$HOME/.local/nvim/bin/nvim" "$HOME/.local/bin/nvim"
  else
    maybe_sudo rm -rf /opt/nvim
    maybe_sudo mv "$tmp/$dir" /opt/nvim
    maybe_sudo ln -sfn /opt/nvim/bin/nvim /usr/local/bin/nvim
  fi
  rm -rf "$tmp"
}

install_rust() {
  # Rust is managed by rustup, not pinned here — run `rustup update` to bump.
  if command -v rustc &>/dev/null || [ -x "$HOME/.cargo/bin/rustc" ]; then
    echo "rust already installed: $(~/.cargo/bin/rustc --version 2>/dev/null || rustc --version)"; return
  fi
  echo "installing rust via rustup..."
  curl --proto '=https' --tlsv1.2 -sSf "${CURL_RETRY[@]}" https://sh.rustup.rs | sh -s -- -y --no-modify-path
  "$HOME/.cargo/bin/rustup" component add rust-analyzer
}

install_go() {
  local gobin="$HOME/.local/go/bin/go"
  local have; have=$("$gobin" version 2>/dev/null | grep -oE 'go[0-9]+\.[0-9]+(\.[0-9]+)?' | head -1 | sed 's/^go//' || true)
  if [ "$have" = "$GO_VERSION" ]; then
    echo "go $GO_VERSION already installed"; return
  fi
  echo "installing go $GO_VERSION ($ARCH)..."
  local go_plat
  case "$OS/$ARCH" in
    Linux/x86_64)  go_plat="linux-amd64" ;;
    Linux/aarch64) go_plat="linux-arm64" ;;
    Darwin/x86_64) go_plat="darwin-amd64" ;;
    *) echo "error: unsupported platform $OS/$ARCH for go install" >&2; exit 1 ;;
  esac
  local tmp; tmp=$(mktemp -d)
  curl -fL "${CURL_RETRY[@]}" "https://go.dev/dl/go${GO_VERSION}.${go_plat}.tar.gz" -o "$tmp/go.tar.gz"
  rm -rf "$HOME/.local/go"
  mkdir -p "$HOME/.local"
  tar -xf "$tmp/go.tar.gz" -C "$HOME/.local/"
  rm -rf "$tmp"
  echo "installed $("$gobin" version)"
}

install_gh() {
  # GitHub CLI — used for auth + SSH key setup. User-scoped, no sudo.
  local have; have=$("$HOME/.local/bin/gh" --version 2>/dev/null | head -1 | awk '{print $3}' || true)
  if [ "$have" = "$GH_VERSION" ]; then
    echo "gh $GH_VERSION already installed"; return
  fi
  echo "installing gh $GH_VERSION ($ARCH)..."
  local gh_plat ext
  case "$OS/$ARCH" in
    Linux/x86_64)  gh_plat="linux_amd64"; ext="tar.gz" ;;
    Linux/aarch64) gh_plat="linux_arm64"; ext="tar.gz" ;;
    Darwin/x86_64) gh_plat="macOS_amd64"; ext="zip" ;;   # macOS ships only .zip
    *) echo "error: unsupported platform $OS/$ARCH for gh install" >&2; exit 1 ;;
  esac
  local tmp; tmp=$(mktemp -d)
  curl -fL "${CURL_RETRY[@]}" "https://github.com/cli/cli/releases/download/v${GH_VERSION}/gh_${GH_VERSION}_${gh_plat}.${ext}" \
    -o "$tmp/gh.$ext"
  if [ "$ext" = zip ]; then unzip -q "$tmp/gh.$ext" -d "$tmp"; else tar -xf "$tmp/gh.$ext" -C "$tmp"; fi
  mkdir -p "$HOME/.local/bin"
  install -m755 "$tmp/gh_${GH_VERSION}_${gh_plat}/bin/gh" "$HOME/.local/bin/gh"
  rm -rf "$tmp"
  echo "installed $("$HOME/.local/bin/gh" --version | head -1)"
}

install_lazygit() {
  # LazyVim's git UI (<leader>gg). Single static binary, no sudo.
  local have; have=$(lazygit --version 2>/dev/null | grep -oE 'version=[0-9.]+' | head -1 | cut -d= -f2 || true)
  if [ "$have" = "$LAZYGIT_VERSION" ]; then
    echo "lazygit $LAZYGIT_VERSION already installed"; return
  fi
  echo "installing lazygit $LAZYGIT_VERSION ($ARCH)..."
  local lg_plat
  case "$OS/$ARCH" in
    Linux/x86_64)  lg_plat="linux_x86_64" ;;
    Linux/aarch64) lg_plat="linux_arm64" ;;
    Darwin/x86_64) lg_plat="darwin_x86_64" ;;
    *) echo "error: unsupported platform $OS/$ARCH for lazygit install" >&2; exit 1 ;;
  esac
  local tmp; tmp=$(mktemp -d)
  curl -fL "${CURL_RETRY[@]}" "https://github.com/jesseduffield/lazygit/releases/download/v${LAZYGIT_VERSION}/lazygit_${LAZYGIT_VERSION}_${lg_plat}.tar.gz" \
    -o "$tmp/lazygit.tar.gz"
  tar -xf "$tmp/lazygit.tar.gz" -C "$tmp" lazygit
  mkdir -p "$HOME/.local/bin"
  install -m755 "$tmp/lazygit" "$HOME/.local/bin/lazygit"
  rm -rf "$tmp"
  echo "installed $("$HOME/.local/bin/lazygit" --version | head -1)"
}

install_treesitter() {
  # tree-sitter CLI — lets nvim-treesitter build/install missing parsers.
  local have; have=$(tree-sitter --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true)
  if [ "$have" = "$TREE_SITTER_VERSION" ]; then
    echo "tree-sitter $TREE_SITTER_VERSION already installed"; return
  fi
  echo "installing tree-sitter CLI $TREE_SITTER_VERSION ($ARCH)..."
  local ts_plat
  case "$OS/$ARCH" in
    Linux/x86_64)  ts_plat="linux-x64" ;;
    Linux/aarch64) ts_plat="linux-arm64" ;;
    Darwin/x86_64) ts_plat="macos-x64" ;;
    *) echo "error: unsupported platform $OS/$ARCH for tree-sitter install" >&2; exit 1 ;;
  esac
  local tmp; tmp=$(mktemp -d)
  curl -fL "${CURL_RETRY[@]}" "https://github.com/tree-sitter/tree-sitter/releases/download/v${TREE_SITTER_VERSION}/tree-sitter-${ts_plat}.gz" \
    -o "$tmp/tree-sitter.gz"
  gunzip "$tmp/tree-sitter.gz"
  mkdir -p "$HOME/.local/bin"
  install -m755 "$tmp/tree-sitter" "$HOME/.local/bin/tree-sitter"
  rm -rf "$tmp"
  # The release binary is dynamically linked against a recent glibc. On older
  # systems (e.g. Debian Bookworm, glibc 2.36) it installs but can't run, so
  # verify it executes and drop it with a clear warning rather than leaving a
  # broken binary that silently "succeeds".
  if "$HOME/.local/bin/tree-sitter" --version &>/dev/null; then
    echo "installed tree-sitter $("$HOME/.local/bin/tree-sitter" --version)"
  else
    rm -f "$HOME/.local/bin/tree-sitter"
    echo "WARNING: tree-sitter $TREE_SITTER_VERSION won't run on this system (likely glibc too old);" >&2
    echo "         skipping it. nvim-treesitter falls back to its prebuilt parsers." >&2
  fi
}

install_node() {
  # Node LTS — required for mason to install JS-based LSPs/formatters
  # (e.g. markdownlint-cli2). Extracted under ~/.local/node, no sudo.
  local have; have=$("$HOME/.local/node/bin/node" --version 2>/dev/null | sed 's/^v//' || true)
  if [ "$have" = "$NODE_VERSION" ]; then
    echo "node $NODE_VERSION already installed"; return
  fi
  echo "installing node $NODE_VERSION ($ARCH)..."
  local node_plat
  case "$OS/$ARCH" in
    Linux/x86_64)  node_plat="linux-x64" ;;
    Linux/aarch64) node_plat="linux-arm64" ;;
    Darwin/x86_64) node_plat="darwin-x64" ;;
    *) echo "error: unsupported platform $OS/$ARCH for node install" >&2; exit 1 ;;
  esac
  local tmp; tmp=$(mktemp -d)
  curl -fL "${CURL_RETRY[@]}" "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-${node_plat}.tar.gz" -o "$tmp/node.tar.gz"
  rm -rf "$HOME/.local/node"
  mkdir -p "$HOME/.local/node"
  tar -xf "$tmp/node.tar.gz" -C "$HOME/.local/node" --strip-components=1
  mkdir -p "$HOME/.local/bin"
  local b
  for b in node npm npx; do ln -sfn "$HOME/.local/node/bin/$b" "$HOME/.local/bin/$b"; done
  rm -rf "$tmp"
  echo "installed node $("$HOME/.local/node/bin/node" --version)"
}

install_fzf() {
  # Fuzzy finder used by Snacks/Telescope pickers. Single static binary.
  local have; have=$(fzf --version 2>/dev/null | grep -oE '^[0-9]+\.[0-9]+\.[0-9]+' || true)
  if [ "$have" = "$FZF_VERSION" ]; then
    echo "fzf $FZF_VERSION already installed"; return
  fi
  echo "installing fzf $FZF_VERSION ($ARCH)..."
  local fzf_plat
  case "$OS/$ARCH" in
    Linux/x86_64)  fzf_plat="linux_amd64" ;;
    Linux/aarch64) fzf_plat="linux_arm64" ;;
    Darwin/x86_64) fzf_plat="darwin_amd64" ;;
    *) echo "error: unsupported platform $OS/$ARCH for fzf install" >&2; exit 1 ;;
  esac
  local tmp; tmp=$(mktemp -d)
  curl -fL "${CURL_RETRY[@]}" "https://github.com/junegunn/fzf/releases/download/v${FZF_VERSION}/fzf-${FZF_VERSION}-${fzf_plat}.tar.gz" \
    -o "$tmp/fzf.tar.gz"
  tar -xf "$tmp/fzf.tar.gz" -C "$tmp" fzf
  mkdir -p "$HOME/.local/bin"
  install -m755 "$tmp/fzf" "$HOME/.local/bin/fzf"
  rm -rf "$tmp"
  echo "installed fzf $("$HOME/.local/bin/fzf" --version)"
}

install_nerdfont() {
  # Monospaced Nerd Font install lives in a standalone, cross-platform script.
  # Pass the pinned version through; the script is version-aware via a marker.
  NERD_FONT_VERSION="$NERD_FONT_VERSION" "$DOTFILES/install-font.sh"
}

install_ghostty() {
  # GNOME Terminal (Mint's default) can't render Nerd Fonts without huge
  # inter-glyph gaps, so we install ghostty — its config is linked below.
  if [ "$OS" = Darwin ]; then
    if [ -d /Applications/Ghostty.app ] || [ -d "$HOME/Applications/Ghostty.app" ]; then
      echo "ghostty already installed"; return
    fi
    load_brew
    if ! command -v brew &>/dev/null; then   # Intel Macs don't need Homebrew otherwise
      echo "ghostty not installed (no Homebrew); download it from https://ghostty.org/download"
      return
    fi
    echo "installing ghostty..."
    # Non-fatal, like the Linux path: a managed Mac may block app installs.
    brew install --cask ghostty \
      || echo "WARNING: ghostty install failed; install manually: https://ghostty.org/download" >&2
    return
  fi
  # Arch: pacman (best-effort, like the macOS path). Arch tracks its own
  # ghostty version, so no pin — just a presence check.
  if [ "$DISTRO" = "arch" ]; then
    if ghostty --version &>/dev/null; then
      echo "ghostty already installed"; return
    fi
    echo "installing ghostty..."
    maybe_sudo pacman -S --noconfirm --needed ghostty \
      || echo "WARNING: ghostty install failed; install manually: https://ghostty.org/download" >&2
    return
  fi
  local want="${GHOSTTY_DEB_RELEASE%%-*}"   # upstream ghostty version, e.g. 1.3.1
  local have; have=$(ghostty --version 2>/dev/null | head -1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true)
  if [ "$have" = "$want" ]; then
    echo "ghostty $want already installed"; return
  fi
  if ! command -v apt-get &>/dev/null; then
    echo "ghostty auto-install is apt-only; install manually: https://ghostty.org/download"
    return
  fi
  echo "installing ghostty $want..."
  # shellcheck disable=SC1091
  . /etc/os-release
  # Mint & other derivatives report their own VERSION_ID, so map the Ubuntu
  # base codename to the version the community .debs are built against.
  local ubu
  case "${UBUNTU_CODENAME:-}" in
    noble)    ubu=24.04 ;;
    oracular) ubu=24.10 ;;
    plucky)   ubu=25.04 ;;
    questing) ubu=25.10 ;;
    *)        ubu="${VERSION_ID:-}" ;;   # real Ubuntu already uses 24.04-style
  esac
  if [ -z "$ubu" ]; then
    echo "couldn't determine Ubuntu base; install ghostty manually: https://ghostty.org/download"
    return
  fi
  local deb_arch; deb_arch=$(dpkg --print-architecture)
  # Release tag 1.3.1-0-ppa2 -> asset infix 1.3.1-0.ppa2
  local asset_ver="${GHOSTTY_DEB_RELEASE%-*}.${GHOSTTY_DEB_RELEASE##*-}"
  local url="https://github.com/mkasberg/ghostty-ubuntu/releases/download/${GHOSTTY_DEB_RELEASE}/ghostty_${asset_ver}_${deb_arch}_${ubu}.deb"
  if ! curl -fsSL "${CURL_RETRY[@]}" -o /dev/null -I "$url"; then
    echo "no ghostty .deb for ${deb_arch}/${ubu} at $GHOSTTY_DEB_RELEASE; install manually: https://ghostty.org/download"
    return
  fi
  local tmp; tmp=$(mktemp -d)
  curl -fL "${CURL_RETRY[@]}" "$url" -o "$tmp/ghostty.deb"
  maybe_sudo apt-get install -y "$tmp/ghostty.deb"
  rm -rf "$tmp"
  echo "installed $(ghostty --version | head -1)"
}

link_packages() {
  local pkg src dst
  for pkg in nvim tmux ghostty shell pi; do
    echo "linking $pkg..."
    while IFS= read -r src; do
      dst="$HOME/${src#"$DOTFILES/$pkg/"}"
      mkdir -p "$(dirname "$dst")"
      # A real file here is a machine's own config — keep a copy, don't clobber it.
      if [ -e "$dst" ] && [ ! -L "$dst" ]; then
        mv "$dst" "$dst.bak.$(date +%Y%m%d%H%M%S)"
        echo "  backed up existing $dst"
      fi
      ln -sfn "$src" "$dst"
    done < <(find "$DOTFILES/$pkg" -type f)
  done
  # tmux reads ~/.tmux.conf before ~/.config/tmux/tmux.conf, so a leftover one
  # silently shadows the linked config.
  if [ -e "$HOME/.tmux.conf" ] || [ -L "$HOME/.tmux.conf" ]; then
    mv "$HOME/.tmux.conf" "$HOME/.tmux.conf.bak.$(date +%Y%m%d%H%M%S)"
    echo "  moved aside ~/.tmux.conf (it would shadow ~/.config/tmux/tmux.conf)"
  fi
}

install_tmux_plugins() {
  # Clone TPM and every `@plugin` in tmux.conf (resurrect, continuum) into TPM's
  # plugin dir. Plain git rather than TPM's installer, which needs a tmux server.
  # Later: prefix + U updates them, prefix + I picks up newly added ones.
  local dir="$HOME/.config/tmux/plugins" plugin name
  mkdir -p "$dir"
  for plugin in $(sed -n "s/^set -g @plugin '\([^']*\)'.*/\1/p" "$DOTFILES/tmux/.config/tmux/tmux.conf"); do
    name="${plugin##*/}"
    if [ -d "$dir/$name" ]; then
      echo "tmux plugin $name already installed"
    else
      echo "installing tmux plugin $name..."
      git clone --quiet "https://github.com/$plugin" "$dir/$name"
    fi
  done
}

wire_shell() {
  local bashrc="$HOME/.bashrc"
  if [ -f "$bashrc" ] && ! grep -q "bashrc_extra" "$bashrc"; then
    echo '[ -f ~/.bashrc_extra ] && source ~/.bashrc_extra' >> "$bashrc"
  fi
  local zshrc="$HOME/.zshrc"
  # zsh is macOS's default shell, but a fresh Mac has no ~/.zshrc to hook into.
  if [ "$OS" = Darwin ] && [ ! -e "$zshrc" ]; then
    case "${SHELL:-}" in */zsh) touch "$zshrc" ;; esac
  fi
  if [ -f "$zshrc" ] && ! grep -q "zshrc_extra" "$zshrc"; then
    echo '[ -f ~/.zshrc_extra ] && source ~/.zshrc_extra' >> "$zshrc"
  fi
}

if [ "$TOOLS_FROM" = brew ]; then
  install_brew_packages   # nvim, tmux, rg, fd, go, gh, lazygit, tree-sitter, node, fzf, font
else
  if [ "$OS" = Darwin ]; then
    install_mac_base
    install_tmux
    install_ripgrep
    install_fd
  else
    install_packages
  fi
  install_nvim
  install_go
  install_gh
  install_lazygit
  install_treesitter
  install_node
  install_fzf
  install_nerdfont
fi
install_rust
install_ghostty
link_packages
install_tmux_plugins
wire_shell

echo ""
echo "done. launch the terminal with: ghostty   (or pick Ghostty from the app menu)"
echo "then, in a new shell, run: tmux new -A -s dev"
echo "first nvim launch will install plugins automatically."
