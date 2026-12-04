#!/usr/bin/env bash
# 10-packages.sh — system packages via the detected package manager.
# Sourced by install.sh; utils already loaded.

# Homebrew itself (macOS only)
if [[ "$GEARUP_OS" == "macos" ]] && ! has_cmd brew; then
  log "installing Homebrew"
  run /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
fi

pkg_update_index

# ensure_pkg <command> <apt> [dnf] [pacman] [brew]  (omitted = same as apt)
ensure_pkg git      git
ensure_pkg curl     curl
ensure_pkg tmux     tmux
ensure_pkg nvim     neovim
ensure_pkg rg       ripgrep
ensure_pkg fzf      fzf
ensure_pkg jq       jq
ensure_pkg htop     htop
ensure_pkg tree     tree
ensure_pkg make     make make base-devel make
ensure_pkg gcc      build-essential gcc gcc gcc      # cgo + treesitter builds
ensure_pkg unzip    unzip
ensure_pkg fd       fd-find fd-find fd fd
ensure_pkg bat      bat bat bat bat
ensure_pkg zoxide   zoxide
# delta: `git-delta` is only in apt on Debian 12+ / Ubuntu 22.10+. On older
# releases (e.g. Ubuntu 22.04, Debian 11) fall back to the upstream .deb.
if [[ "$GEARUP_PKG" == "apt" ]] && ! apt-cache show git-delta >/dev/null 2>&1; then
  if gearup_selected delta; then
    if has_cmd delta; then
      skip delta; record_result present delta
    elif [[ "${DRY_RUN:-0}" == "1" ]]; then
      log "would install delta from the upstream GitHub .deb (not in apt here)"
    else
      delta_arch=$(dpkg --print-architecture)
      delta_ver=$(curl -fsSLI -o /dev/null -w '%{url_effective}' \
        https://github.com/dandavison/delta/releases/latest 2>/dev/null | sed -n 's#.*/tag/##p' || true)
      delta_deb=$(mktemp --suffix=.deb)
      if [[ -n "$delta_ver" ]] && curl -fsSL -o "$delta_deb" \
          "https://github.com/dandavison/delta/releases/download/${delta_ver}/git-delta_${delta_ver}_${delta_arch}.deb" \
          && maybe_sudo apt-get install -y "$delta_deb"; then
        ok "installed delta ($delta_ver .deb)"; record_result installed delta
      else
        warn "delta: no apt package and the GitHub .deb failed — skipping"; record_result failed delta
      fi
      rm -f "$delta_deb"
    fi
  fi
else
  ensure_pkg delta  git-delta git-delta git-delta git-delta
fi
ensure_pkg shellcheck shellcheck ShellCheck shellcheck shellcheck
ensure_pkg dig      dnsutils bind-utils bind dnsutils

# Debian/Ubuntu quirk: binaries are fdfind/batcat; expose canonical names.
if [[ "$GEARUP_PKG" == "apt" ]]; then
  run mkdir -p "$HOME/.local/bin"
  if has_cmd fdfind && ! has_cmd fd; then
    run ln -sf "$(command -v fdfind)" "$HOME/.local/bin/fd"
    ok "aliased fdfind -> fd"
  fi
  if has_cmd batcat && ! has_cmd bat; then
    run ln -sf "$(command -v batcat)" "$HOME/.local/bin/bat"
    ok "aliased batcat -> bat"
  fi
fi
