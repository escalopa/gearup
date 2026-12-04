#!/usr/bin/env bash
# 40-tools.sh — dev tools installed through Go, Cargo, and packages.
# One line per tool; contributors add tools here. Every install honors the
# GEARUP_ONLY allow-list (via gearup_selected), so the TUI can pick a subset.
# Whole tiers are grouped under headers so one can be deleted in a single edit.

# _go_install <bin> <module@version> [build-tags]  (_need lives in lib/utils.sh)
# Soft: a failed `go install` (bad/renamed module, transient network) warns and
# is skipped rather than aborting the whole install run.
_go_install() {
  local bin=$1 mod=$2 tags=${3:-}
  _need "$bin" || return 0
  log "go install $mod"
  if [[ -n "$tags" ]]; then
    if run go install -tags "$tags" "$mod"; then ok "installed $bin"; record_result installed "$bin"; else warn "$bin: go install failed — skipping"; record_result failed "$bin"; fi
  else
    if run go install "$mod"; then ok "installed $bin"; record_result installed "$bin"; else warn "$bin: go install failed — skipping"; record_result failed "$bin"; fi
  fi
}

# _cargo_build_deps <cmd> — system libraries a crate links against, as this
# platform's package names (empty: none needed). Without them `cargo install`
# fails on minimal distros, e.g. openssl-sys can't find OpenSSL, or the linker
# can't find -lxcb.
_cargo_build_deps() {
  [[ "$GEARUP_PKG" == "brew" ]] && return 0  # Homebrew/macOS: SDK + system libs suffice
  case "$1" in
    websocat) pkg_name_for "pkg-config libssl-dev" "pkgconf-pkg-config openssl-devel" "pkgconf openssl" ;;
    jless)    pkg_name_for "libxcb1-dev libxcb-render0-dev libxcb-shape0-dev libxcb-xfixes0-dev" \
                           "libxcb-devel" "libxcb" ;;
  esac
}

# _pkg_or_cargo <cmd> <pkg-name> <crate-name>
# Prefer a system package (fast, on macOS this is the common path); fall back to
# building from source with cargo when the package manager doesn't have it,
# installing the crate's system build deps (_cargo_build_deps) first.
_pkg_or_cargo() {
  local cmd=$1 pkg=$2 crate=$3
  _need "$cmd" || return 0
  if [[ "${DRY_RUN:-0}" == "1" ]]; then
    log "would install $cmd (system pkg '$pkg', else cargo '$crate')"
    return 0
  fi
  if pkg_install "$pkg" >/dev/null 2>&1 && has_cmd "$cmd"; then
    ok "installed $cmd ($pkg)"; record_result installed "$cmd"
  elif has_cmd cargo; then
    local deps
    deps=$(_cargo_build_deps "$cmd")
    if [[ -n "$deps" ]]; then
      log "installing build deps for $cmd: $deps"
      # shellcheck disable=SC2086  # deps is a word list of package names
      pkg_install $deps >/dev/null 2>&1 || warn "$cmd: some build deps failed to install ($deps)"
    fi
    log "cargo install $crate (building from source, may take a minute)"
    if run cargo install --locked "$crate"; then
      ok "installed $cmd (cargo)"; record_result installed "$cmd"
    else
      warn "$cmd: cargo build failed — skipping"; record_result failed "$cmd"
    fi
  else
    warn "$cmd: no system package and cargo missing — skipping"; record_result failed "$cmd"
  fi
}

# _pkg_soft <cmd> <apt-name> [dnf-name] [pacman-name] [brew-name]
# Install via the package manager (names as in ensure_pkg: omitted ones default
# to the apt name), but only warn (never abort) when it isn't available here.
# If a function _upstream_<cmd> exists, it is tried next on Linux: it installs
# the upstream release binary for tools some distros don't package.
_pkg_soft() {
  local cmd=$1 pkg
  pkg=$(pkg_name_for "${@:2}")
  local upstream="_upstream_${cmd//-/_}"
  _need "$cmd" || return 0
  if [[ "${DRY_RUN:-0}" == "1" ]]; then
    log "would install $cmd (system pkg '$pkg'$(declare -F "$upstream" >/dev/null && echo ', else the upstream release'))"
    return 0
  fi
  if pkg_install "$pkg" >/dev/null 2>&1 && has_cmd "$cmd"; then
    ok "installed $cmd ($pkg)"; record_result installed "$cmd"
  elif [[ "$GEARUP_OS" == "linux" ]] && declare -F "$upstream" >/dev/null \
      && "$upstream" && has_cmd "$cmd"; then
    ok "installed $cmd (upstream release)"; record_result installed "$cmd"
  else
    warn "$cmd: no packaged install for this platform — install it manually"; record_result failed "$cmd"
  fi
}

# ---- upstream release installers (Linux fallbacks for _pkg_soft) ------------
# Each verifies a SHA-256 (published by the project, or pinned here) and
# installs into ~/.local/bin via install_release_bin (lib/utils.sh).

# hadolint: not in apt/pacman. Release assets are single static binaries.
# Current releases (v2.15+) name them hadolint-linux-<arch> with one combined
# checksums.sha256; older ones used hadolint-Linux-<arch> plus <asset>.sha256.
_upstream_hadolint() {
  local tag arch asset base sum
  case "$(uname -m)" in x86_64|amd64) arch=x86_64 ;; aarch64|arm64) arch=arm64 ;; *) return 1 ;; esac
  tag=$(gh_latest_tag hadolint/hadolint); [[ -n "$tag" ]] || return 1
  base="https://github.com/hadolint/hadolint/releases/download/$tag"
  for asset in "hadolint-linux-$arch" "hadolint-Linux-$arch"; do
    sum=$(fetch_sha256 "$base/checksums.sha256" "$asset")
    [[ -n "$sum" ]] || sum=$(fetch_sha256 "$base/$asset.sha256")
    [[ -n "$sum" ]] || continue
    install_release_bin hadolint "$base/$asset" "$sum" && return 0
  done
  warn "hadolint: no release binary with a published checksum found for $tag"
  return 1
}

# trivy: not in Ubuntu/Debian's repos (Fedora and Arch package it).
# Pinned, with the archive digests in this file (cross-checked against GitHub's
# asset digests and the release's checksums.txt), rather than "latest": trivy's
# own releases were compromised in March 2026 (GHSA-69fq-xp46-6x23, v0.69.4).
# To bump: pick a release that has been out a while, update all three values.
TRIVY_VERSION=0.76.2
TRIVY_SHA256_64BIT=bc0fc726e017b8927a62b2d3531d7a84ee01769daf5c99ed866dced54089fdbf
TRIVY_SHA256_ARM64=ab9d51f86e6a5fb936f605faff6b593ac51bc378fff4d3e8b9d58358b9c367c3
_upstream_trivy() {
  local arch sum asset
  case "$(uname -m)" in
    x86_64|amd64)  arch=64bit sum=$TRIVY_SHA256_64BIT ;;
    aarch64|arm64) arch=ARM64 sum=$TRIVY_SHA256_ARM64 ;;
    *) return 1 ;;
  esac
  asset="trivy_${TRIVY_VERSION}_Linux-${arch}.tar.gz"
  install_release_bin trivy \
    "https://github.com/aquasecurity/trivy/releases/download/v${TRIVY_VERSION}/$asset" "$sum" trivy
}

# ============================================================ Go tools ======
if ! has_cmd go; then
  warn "go not on PATH — skipping go tools (rerun after opening a new shell)"
else
  # ---- core Go dev toolchain ------------------------------------------------
  _go_install gopls        golang.org/x/tools/gopls@latest
  _go_install golangci-lint github.com/golangci/golangci-lint/v2/cmd/golangci-lint@latest
  _go_install dlv          github.com/go-delve/delve/cmd/dlv@latest
  _go_install air          github.com/air-verse/air@latest
  _go_install goose        github.com/pressly/goose/v3/cmd/goose@latest
  _go_install mockgen      go.uber.org/mock/mockgen@latest
  _go_install goimports    golang.org/x/tools/cmd/goimports@latest
  _go_install gofumpt      mvdan.cc/gofumpt@latest

  # ---- backend / API / protobuf --------------------------------------------
  _go_install grpcurl      github.com/fullstorydev/grpcurl/cmd/grpcurl@latest
  _go_install grpcui       github.com/fullstorydev/grpcui/cmd/grpcui@latest
  _go_install evans        github.com/ktr0731/evans@latest
  _go_install buf          github.com/bufbuild/buf/cmd/buf@latest
  _go_install sqlc         github.com/sqlc-dev/sqlc/cmd/sqlc@latest
  _go_install protoc-gen-go      google.golang.org/protobuf/cmd/protoc-gen-go@latest
  _go_install protoc-gen-go-grpc google.golang.org/grpc/cmd/protoc-gen-go-grpc@latest
  _go_install hey          github.com/rakyll/hey@latest
  _go_install usql         github.com/xo/usql@latest
  # golang-migrate needs db drivers compiled in via build tags. Keep to the
  # pure-Go drivers (postgres, mysql) so it builds without cgo.
  _go_install migrate      github.com/golang-migrate/migrate/v4/cmd/migrate@latest 'postgres mysql'

  # ---- git / TUIs -----------------------------------------------------------
  _go_install lazygit      github.com/jesseduffield/lazygit@latest
  _go_install lazydocker   github.com/jesseduffield/lazydocker@latest
  _go_install lazysql      github.com/jorgerojas26/lazysql@latest
  _go_install yq           github.com/mikefarah/yq/v4@latest

  # ---- devops / cloud (Go-installable; heavier CLIs live in 70-cloud.sh) -----
  _go_install k9s          github.com/derailed/k9s@latest
  _go_install terraform-docs github.com/terraform-docs/terraform-docs@latest
  _go_install tflint       github.com/terraform-linters/tflint@latest             # Terraform linter
  _go_install dive         github.com/wagoodman/dive@latest
  _go_install cosign       github.com/sigstore/cosign/v2/cmd/cosign@latest
  _go_install age          filippo.io/age/cmd/age@latest           # modern file encryption
  _go_install age-keygen   filippo.io/age/cmd/age-keygen@latest    # age key generation

  # ---- sysadmin / networking / logs -----------------------------------------
  _go_install duf          github.com/muesli/duf@latest            # disk usage/free, nicer df
  _go_install doggo        github.com/mr-karan/doggo/cmd/doggo@latest # modern DNS client
  _go_install gron         github.com/tomnomnom/gron@latest        # greppable JSON
  _go_install stern        github.com/stern/stern@latest           # multi-pod Kubernetes log tail
  _go_install curlie       github.com/rs/curlie@latest             # curl + httpie ergonomics

  # ---- VCS / CI / workflow --------------------------------------------------
  _go_install glab         gitlab.com/gitlab-org/cli/cmd/glab@latest
  _go_install act          github.com/nektos/act@latest
  _go_install gitleaks     github.com/zricethezav/gitleaks/v8@latest
  _go_install shfmt        mvdan.cc/sh/v3/cmd/shfmt@latest

  # ---- Charm UX -------------------------------------------------------------
  _go_install glow         github.com/charmbracelet/glow@latest
  _go_install gum          github.com/charmbracelet/gum@latest
fi

# ================================== Modern CLI tools (rust/go awesome) ======
# Fast, ergonomic replacements for classic Unix tools. Prefer a system package,
# fall back to cargo. bat/eza/zoxide/fd/ripgrep already come from 10-packages.sh.
_pkg_or_cargo dust      dust      du-dust      # nicer `du`
_pkg_or_cargo procs     procs     procs        # nicer `ps`
_pkg_or_cargo sd        sd        sd           # nicer `sed` for simple subs
_pkg_or_cargo hyperfine hyperfine hyperfine    # command benchmarking
_pkg_or_cargo tokei     tokei     tokei        # count lines of code
_pkg_or_cargo btm       bottom    bottom       # nicer `top` (binary: btm)
_pkg_or_cargo gitui     gitui     gitui        # git TUI (rust)
_pkg_or_cargo eza       eza       eza          # modern `ls`
_pkg_or_cargo xh        xh        xh           # friendly HTTP client

# ================================== VCS / CI / dev-workflow packages ========
ensure_pkg direnv  direnv                       # per-project env (.envrc)
_pkg_soft   gh     gh gh github-cli             # GitHub CLI (pacman: github-cli)
_pkg_or_cargo just just just                     # command runner (Makefile-like)
_pkg_soft   mkcert mkcert                         # locally-trusted TLS certs

# ================================== Optional tier: DB clients ===============
ensure_pkg redis-cli redis-tools redis redis redis   # redis-cli
_pkg_soft   pgcli  pgcli                              # smart Postgres REPL
# usql, lazysql are Go-installable — see the Go tools section above.

# ================================== Optional tier: security scanners ========
_pkg_soft trivy    trivy                          # image / IaC / secret scanner (else pinned upstream)
_pkg_soft hadolint hadolint                        # Dockerfile linter (else upstream)
# cosign is Go-installable — see the Go tools section above.

# ================================== Optional tier: API / proto extras =======
_pkg_or_cargo websocat  websocat  websocat        # WebSocket cURL
_pkg_or_cargo tldr      tealdeer  tealdeer         # fast, community man pages
_pkg_or_cargo jless     jless     jless            # JSON/YAML pager
_pkg_or_cargo watchexec watchexec watchexec-cli    # run a command on file change

# ================================== Sysadmin / networking (packages) ========
ensure_pkg ncdu  ncdu                              # interactive disk usage TUI
ensure_pkg nmap  nmap                              # network/port scanner
ensure_pkg mtr   mtr-tiny mtr mtr mtr              # traceroute + ping (apt: mtr-tiny)
_pkg_soft  lnav  lnav                              # log file navigator
_pkg_or_cargo gping gping gping                    # ping, with a live graph
