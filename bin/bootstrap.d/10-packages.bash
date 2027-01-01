# shellcheck shell=bash disable=SC2034  # globals are shared across modules
# Sourced by bin/juliet-bootstrap (never run directly).
# packages: Homebrew (macOS), and Portage + overlays and Flatpak (Gentoo).

category packages rlog "📦 Installing system packages..." \
  "Install system packages from the Brewfile / Portagefile / Flatpakfile?" \
  setup-brew setup-portage setup-polkit-wheel setup-flatpak

# Install Homebrew and wire it into PATH if it isn't already available.
ensure-brew() {
  if command -v brew &> /dev/null; then
    return
  fi

  rlog "Installing Homebrew..."
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/master/install.sh)"

  echo 'eval "$(/opt/homebrew/bin/brew shellenv)"' >> "$HOME/.zprofile"
  eval "$(/opt/homebrew/bin/brew shellenv)"
}

# trust-brewfile-entries covers the taps the Brewfile still asks for, but a tap
# that was dropped from the Brewfile (or tapped by hand once) stays cloned
# forever, and Homebrew 7 warns about every such untrusted tap on *every* brew
# command. Trusting them would be wrong — nothing here wants them — so prune
# them instead, which is also what keeps the machine's tap list matching the
# Brewfile rather than accumulating whatever was ever tried.
prune-undeclared-taps() {
  local brewfile="$JULIET_BREWFILE"
  [[ -f "$brewfile" ]] || return 0

  local declared installed installed_names
  declared=$(sed -nE 's/^[[:space:]]*tap[[:space:]]+"([^"]+)".*/\1/p' "$brewfile")
  # `brew list --full-name` names casks with their tap too (basecamp/tap/hey,
  # sanyam-g/switch/switch) — a cask from homebrew/cask is bare (cmux) — so
  # ownership checks work the same for both package kinds.
  installed_names=$(brew list --full-name 2> /dev/null)

  for installed in $(brew tap); do
    # Official taps are trusted implicitly and get tapped as a side effect of
    # other brew commands — never prune those.
    [[ "$installed" == homebrew/* ]] && continue
    printf '%s\n' "$declared" | grep -qxF "$installed" && continue

    # Untapping a tap that owns an installed formula or cask orphans it, so
    # leave those be and say so.
    if printf '%s\n' "$installed_names" | grep -q "^$installed/"; then
      warn "Tap $installed isn't in the Brewfile but still owns installed packages — left alone."
      continue
    fi

    # A package that MOVED taps is the one case `brew untap` can't classify:
    # the cask cmux migrated from manaflow-ai/cmux to homebrew/cask, and the
    # formula firectl from fw-ai/firectl to fw-ai-external/firectl, so no
    # installed full name matches the old tap's name anymore — but untap still
    # matches the installed package by bare name, loads the tap's stale copy to
    # check whether it's installed (which the trust gate refuses, even with
    # --force; jq is in the Brewfile too), and, even trusted,
    # would refuse non-interactively or uninstall the installed package with
    # --force because it believes the tap owns it. Nothing of the tap's is
    # actually installed, so delete the directory untap would have deleted
    # instead. No keg links, manpages, or completions need cleaning up: the
    # ownership check above already ruled out the tap's installed formulae, and
    # no installed full name matches a tap token.
    local token name phantom=""
    if command -v jq &> /dev/null; then
      while IFS= read -r token; do
        [[ -n "$token" ]] || continue
        name="${token##*/}"
        printf '%s\n' "$installed_names" | grep -qE "(^|/)$name\$" || continue
        printf '%s\n' "$installed_names" | grep -qxF "$token" && continue
        phantom=1
      done < <(brew tap-info --json=v1 "$installed" 2> /dev/null \
        | jq -r '.[0] | .formula_names[]?, .cask_tokens[]?')
    fi

    if [[ -n "$phantom" ]]; then
      local tap_path
      tap_path=$(brew --repository "$installed" 2> /dev/null || true)
      spin "Removing the obsolete $installed tap (its packages live in another tap)..." \
        rm -rf "$tap_path" \
        || bootstrap_error "Failed to remove the obsolete $installed tap." \
          "Remove its directory by hand: $tap_path"
      rmdir "$(dirname "$tap_path")" 2> /dev/null || true
      if brew tap | grep -qxF "$installed"; then
        bootstrap_error "The obsolete $installed tap is still installed." \
          "Remove its directory by hand: $tap_path"
      fi
      continue
    fi

    spin "Untapping unused $installed..." brew untap "$installed" \
      || bootstrap_error "Failed to untap $installed." \
        "Run: brew untap $installed"
  done
}

# Homebrew 6.0 refuses to load formulae and casks from third-party taps until
# they're explicitly trusted, so `brew bundle` hard-fails on any tap-qualified
# Brewfile entry ("Refusing to load formula ... from untrusted tap"). Grant
# that trust up front, deriving the list from the Brewfile itself so a newly
# added entry can't reintroduce the failure, and scoping each grant to the one
# formula the Brewfile actually asks for rather than to the whole tap — the
# error message suggests either, but whole-tap trust also covers every future
# formula that tap ever publishes.
trust-brewfile-entries() {
  # Pre-6.0 Homebrew has no trust model and no such subcommand.
  local already
  already=$(brew trust --json v1 2> /dev/null) || return 0

  local brewfile="$JULIET_BREWFILE"
  [[ -f "$brewfile" ]] || return 0

  local kind name tap flag
  while read -r kind name; do
    [[ -z "$name" ]] && continue
    # The Brewfile keyword and the trust flag disagree: a `brew` line names a
    # formula, so it needs --formula, not --brew.
    case "$kind" in
      brew) flag="--formula" ;;
      cask) flag="--cask" ;;
      *) continue ;;
    esac
    # Skip anything already granted, either by name or by a broader whole-tap
    # grant, so repeat runs stay silent.
    tap="${name%/*}"
    grep -qF "\"$name\"" <<< "$already" && continue
    grep -qF "\"$tap\"" <<< "$already" && continue
    # A tap name can alias a repo under another owner (fw-ai/firectl once cloned
    # fw-ai-external/homebrew-firectl), and brew records trust under the
    # canonical form, so check the tap's real remote before granting again.
    local remote canon
    remote=$(git -C "$(brew --repo "$tap" 2> /dev/null)" remote get-url origin 2> /dev/null) || remote=""
    if [[ -n "$remote" ]]; then
      canon=$(sed -E 's#^.*github\.com[/:]##; s#\.git$##; s#/homebrew-#/#' <<< "$remote")
      grep -qF "\"$remote/${name##*/}\"" <<< "$already" && continue
      grep -qF "\"$canon/${name##*/}\"" <<< "$already" && continue
      grep -qF "\"$canon\"" <<< "$already" && continue
    fi
    substep "Trusting $name (third-party tap)..."
    brew trust "$flag" "$name" \
      || bootstrap_error "Failed to trust $name." \
        "Retry manually: brew trust $flag $name"
  done < <(sed -nE 's#^[[:space:]]*(brew|cask)[[:space:]]+"([^"/]+/[^"/]+/[^"]+)".*#\1 \2#p' "$brewfile")
}

# Clear the module conflicts that make `brew bundle` report install failures on
# an otherwise healthy machine — both are one-time leftovers of how a tool was
# installed before the Brewfile asked for it, and a bundle that runs into one
# marks the whole entry failed.
clear-npm-codex-shadow() {
  grep -qE '^[[:space:]]*cask[[:space:]]*"codex"' "$JULIET_BREWFILE" 2> /dev/null || return 0

  # Machines that predate the codex cask carry the CLI as an npm-global
  # @openai/codex, and the cask cannot link over a binary no formula owns ("It
  # seems there is already a Binary at '/opt/homebrew/bin/codex'"). The cask is
  # the source of truth now — it's what the Brewfile updates — so remove the
  # npm copy. Homebrew's own npm has to do it: nodenv's would uninstall from
  # its own prefix, not /opt/homebrew/lib where this copy actually lives.
  local bin
  bin=$(readlink "$(brew --prefix)/bin/codex" 2> /dev/null || true)
  [[ "$bin" == *"/node_modules/@openai/codex/"* ]] || return 0

  local npm
  npm="$(brew --prefix node)/bin/npm"
  if [[ ! -x "$npm" ]]; then
    bootstrap_error "npm-global codex is blocking the Brewfile's codex cask." \
      "Remove it, then re-run: npm uninstall -g @openai/codex"
    return
  fi

  spin "Removing the npm-global codex (the cask owns the CLI now)..." \
    "$npm" uninstall -g @openai/codex \
    || bootstrap_error "Failed to remove the npm-global codex." \
      "Run: npm uninstall -g @openai/codex"
}

# `thrift` (Apache Thrift, a library dependency of apache-arrow/gdal) and
# `fbthrift` (declared in the Brewfile; watchman -> edencommon pulls it in) both
# install a `bin/thrift`. Homebrew only links one, so installing fbthrift
# aborts its link step on the symlink thrift already owns ("Could not symlink
# bin/thrift ... belonging to thrift") and `brew bundle` reports the whole
# entry as failed even though the keg itself is fine. The Brewfile is the
# source of truth for what this machine runs, so fbthrift keeps the name:
# unlink the dependency's copy — its libraries stay installed, which is all
# apache-arrow/gdal link against — before bundle links fbthrift.
resolve-thrift-link-conflict() {
  brew list --formula thrift &> /dev/null || return 0
  grep -qE '^[[:space:]]*brew[[:space:]]*"fbthrift"' "$JULIET_BREWFILE" 2> /dev/null || return 0

  local target
  target=$(readlink "$(brew --prefix)/bin/thrift" 2> /dev/null || true)
  [[ "$target" == *"/Cellar/thrift/"* ]] || return 0

  spin "Unlinking thrift so the Brewfile's fbthrift can own bin/thrift..." brew unlink thrift \
    || bootstrap_error "Failed to unlink thrift." \
      "Run: brew unlink thrift"

  # fbthrift may not be installed yet; bundle installs and links it right
  # after, which is exactly what the unlink above makes possible.
  if brew list --formula fbthrift &> /dev/null; then
    spin "Linking fbthrift..." brew link fbthrift \
      || bootstrap_error "Failed to link fbthrift." \
        "Run: brew link --overwrite fbthrift"
  fi
}

setup-brew() {
  ensure-brew

  if ! command -v gum &> /dev/null; then
    brew install gum
  fi

  # ~3s of brew queries that usually find nothing to fix — keep a spinner up.
  substep "Checking Homebrew taps and links..."
  trust-brewfile-entries
  prune-undeclared-taps
  clear-npm-codex-shadow
  resolve-thrift-link-conflict
  unchanged "nothing to fix"

  run-brew-bundle
}

# Touch ID for sudo, via /etc/pam.d/sudo_local — the macOS-sanctioned hook that
# survives OS updates (/etc/pam.d/sudo itself is reset by them). Lets the one
# sudo prompt before brew bundle be a fingerprint instead of a password.
setup-touchid-sudo() {
  is-macos || return
  local conf=/etc/pam.d/sudo_local
  substep "Enabling Touch ID for sudo..."
  if grep -qE '^[[:space:]]*auth[[:space:]]+sufficient[[:space:]]+pam_tid\.so' "$conf" 2> /dev/null; then
    unchanged "already enabled"
    return
  fi
  printf '%s\n' \
    "# sudo_local: managed by juliet-bootstrap (setup-touchid-sudo)" \
    "auth       sufficient     pam_tid.so" \
    | sudo tee "$conf" > /dev/null \
    || bootstrap_error "Failed to enable Touch ID for sudo" \
      "Add 'auth sufficient pam_tid.so' to $conf manually"
}

# Set while brew bundle runs, so on-interrupt can point at the log.
BREW_BUNDLE_LOG=""

# brew bundle behind a spinner, its output captured to a temp log. sudo is
# authenticated once up front (Touch ID) and kept alive in the background: the
# pkg-installer casks (gpg-suite, karabiner-elements) sudo mid-run, and a
# prompt hidden under the spinner would just hang.
run-brew-bundle() {
  local brewfile="$JULIET_BREWFILE"
  # `brew bundle` upgrades what the Brewfile names by default, but only runs
  # when `brew bundle check` fails, and that check reads third-party taps from
  # their local clones, which nothing refreshes (core packages come from the
  # always-fresh JSON API). A new release in a tap (avegancafe/tap/claude-orb)
  # would never count as outdated, so refresh the taps first.
  spin "Updating Homebrew and taps..." brew update --quiet \
    || warn "brew update failed — packages from taps may not upgrade this run."
  substep "Checking Brewfile..."
  if brew bundle check --file "$brewfile" &> /dev/null; then
    unchanged "everything installed"
    return
  fi

  setup-touchid-sudo
  local keepalive=""
  # Touch ID asks through a macOS dialog, not the terminal — say so, or this
  # looks like a hang.
  command sudo -n true 2> /dev/null \
    || substep "Waiting for sudo (Touch ID or password) so casks can install"
  if sudo -v; then
    # Refresh the sudo timestamp until brew bundle is done.
    (while kill -0 $$ 2> /dev/null; do sudo -n true 2> /dev/null; sleep 30; done) &
    keepalive=$!
    disown "$keepalive" # no "Terminated" job notice when we kill it below
  else
    warn "sudo not authenticated — casks that need it may fail."
  fi

  BREW_BUNDLE_LOG="$(mktemp "${TMPDIR:-/tmp}/juliet-brew-bundle.XXXXXX")"
  local rc=0
  spin "Running brew bundle..." \
    bash -c 'exec brew bundle --file "$1" > "$2" 2>&1 < /dev/null' _ "$brewfile" "$BREW_BUNDLE_LOG" \
    || rc=$?
  [[ -n "$keepalive" ]] && kill "$keepalive" 2> /dev/null

  # Ctrl-C normally reaches on-interrupt (which prints the log path) via the
  # INT trap; 130 here covers the command exiting from SIGINT on its own.
  if [[ $rc -eq 130 ]]; then
    on-interrupt
  elif [[ $rc -eq 0 ]]; then
    rm -f "$BREW_BUNDLE_LOG"
  else
    tail -n 20 "$BREW_BUNDLE_LOG" | sed 's/^/      /' >&2
    bootstrap_error "brew bundle reported failures." \
      "Full output: $BREW_BUNDLE_LOG" \
      "Then re-run: juliet-bootstrap --enable=packages"
  fi
  BREW_BUNDLE_LOG=""
}

# System-wide Flatpak changes go through polkit, which only lets an active local
# session make them without a password. Bootstrap is often run over SSH, where
# polkit's text prompt would sit hidden under the spinner, so run them through
# sudo instead, as with emerge.
flatpak-system() {
  sudo -n flatpak "$@"
}

setup-flatpak() {
  substep "Setting up Flatpak packages..."
  # One sudo prompt up front; flatpak-system then runs with sudo -n.
  if ! sudo -v; then
    bootstrap_error "sudo not authenticated — Flatpak setup skipped" \
      "Re-run: juliet-bootstrap --enable=flatpak"
    return
  fi

  FLATPAKFILE="$JULIET_FLATPAKFILE"
  if [[ ! -f "$FLATPAKFILE" ]]; then
    warn "Flatpakfile not found at $FLATPAKFILE"
    return
  fi

  # Add remotes first
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -z "$line" || "$line" =~ ^[[:space:]]*# ]] && continue
    if [[ "$line" =~ ^remote[[:space:]]+ ]]; then
      read -r _ name url <<< "$line"
      flatpak remotes --columns=name 2> /dev/null | grep -qxF "$name" && continue
      substep "Adding Flatpak remote: $name"
      flatpak-system remote-add --if-not-exists "$name" "$url" \
        || bootstrap_error "Failed to add Flatpak remote $name" \
          "Run: sudo flatpak remote-add --if-not-exists $name $url"
    fi
  done < "$FLATPAKFILE"

  # Install apps. Close the step first so per-app lines nest under it.
  _step_close
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -z "$line" || "$line" =~ ^[[:space:]]*# || "$line" =~ ^remote[[:space:]]+ ]] && continue
    if flatpak info "$line" &> /dev/null; then
      skip "Flatpak $line (already installed)"
      continue
    fi
    spin "Installing Flatpak: $line..." flatpak-system install -y flathub "$line" \
      || bootstrap_error "Failed to install Flatpak $line" \
        "Retry manually: flatpak install flathub $line"
  done < "$FLATPAKFILE"

  # Flatpak bind-mounts host font *files* into every sandbox, but not the host's
  # user fontconfig *config*. Without this, symlinked/config/fontconfig/fonts.conf
  # is invisible inside the sandbox and generic families (sans-serif, monospace)
  # fall back to the runtime's DejaVu instead of Iosevka Nerd Font Mono. Applies
  # globally so future Flatpaks inherit it. User-level; no root needed.
  if flatpak override --user --show 2> /dev/null | grep -qF 'xdg-config/fontconfig:ro'; then
    skip "Flatpak fontconfig access (already granted)"
    return
  fi
  substep "Granting Flatpaks read access to user fontconfig..."
  flatpak override --user --filesystem=xdg-config/fontconfig:ro \
    || warn "Could not set Flatpak fontconfig override — Flatpak apps will use DejaVu for generic families."
}

setup-brew-applicable() { is-macos; }

setup-flatpak-applicable() { is-linux; }

# =============================================================================
# Gentoo: Portage + overlays (Portagefile)
# =============================================================================

# gum has no ebuild in ::gentoo, ::guru or any maintained overlay, and bootstrap
# needs it for its prompts before any package step runs, so Gentoo gets
# charmbracelet's release binary, checksum-verified, in ~/.local/bin. Pinned like
# the Nerd Fonts release; bump GUM_VERSION to upgrade.
GUM_VERSION="2.0.2"

ensure-gum() {
  local bin_dir="$HOME/.local/bin"
  case ":$PATH:" in
    *":$bin_dir:"*) ;;
    *) export PATH="$bin_dir:$PATH" ;;
  esac
  command -v gum &> /dev/null && return 0

  local arch
  case "$(uname -m)" in
    x86_64) arch=x86_64 ;;
    aarch64) arch=arm64 ;;
    *)
      bootstrap_error "No gum release binary for $(uname -m)" \
        "Install gum by hand from https://github.com/charmbracelet/gum/releases"
      return 1
      ;;
  esac
  local name="gum_${GUM_VERSION}_Linux_${arch}.tar.gz"
  local base="https://github.com/charmbracelet/gum/releases/download/v${GUM_VERSION}"
  local tmp
  tmp=$(mktemp -d)
  rlog "Installing gum ${GUM_VERSION} (release binary)..."
  if ! curl -fsSL -o "$tmp/$name" "$base/$name" \
    || ! curl -fsSL -o "$tmp/checksums.txt" "$base/checksums.txt"; then
    rm -rf "$tmp"
    bootstrap_error "Failed to download gum ${GUM_VERSION}" "Fetch it from $base"
    return 1
  fi
  if ! (cd "$tmp" && grep " $name\$" checksums.txt | sha256sum -c --quiet -); then
    rm -rf "$tmp"
    bootstrap_error "gum ${GUM_VERSION} failed its checksum — not installed" "Fetch it from $base"
    return 1
  fi
  mkdir -p "$bin_dir"
  tar -xzf "$tmp/$name" -C "$tmp" \
    && install -m 755 "$(find "$tmp" -type f -name gum | head -1)" "$bin_dir/gum"
  local rc=$?
  rm -rf "$tmp"
  if (( rc != 0 )); then
    bootstrap_error "Failed to unpack gum ${GUM_VERSION}" "Fetch it from $base"
    return 1
  fi
}

# sudo emerge, from a scratch directory with stdin closed. Portage's fetcher
# (wget) writes a wget-log into its working directory when it loses its
# terminal, and bootstrap's cwd is usually ~/.config/Juliet: one run left 260
# wget-log.N files in the repo. The scratch dir catches any that still appear
# and goes away afterwards. emerge never needs stdin here (no --ask), and sudo
# reads its password from the terminal, not stdin.
juliet-emerge() {
  local dir rc
  dir=$(mktemp -d "${TMPDIR:-/tmp}/juliet-emerge.XXXXXX") || return 1
  (cd "$dir" && sudo emerge "$@" < /dev/null)
  rc=$?
  [[ -n "$dir" && -d "$dir" ]] && rm -rf "$dir"
  return $rc
}

# Is a cat/pkg atom installed? Reads the vdb directly, so this needs neither
# portage-utils nor portageq's ~0.3s python startup per package.
portage-installed() {
  local atom="${1%%::*}"
  compgen -G "/var/db/pkg/${atom}-[0-9]*" > /dev/null
}

# Overlays named by `repo` lines are the full list, as with taps:
# declared ones get enabled (and synced the first time), and an overlay that
# eselect-repository manages but no Portagefile line declares is disabled again,
# unless an installed package still came from it. Overlays added some other way
# (a hand-written repos.conf entry) aren't eselect's, so they're left alone.
sync-portage-repos() {
  local portagefile="$1" declared repo enabled from
  # Juliet and an extension may both declare the same overlay.
  declared=$(sed -nE 's/^repo[[:space:]]+([^[:space:]]+).*/\1/p' "$portagefile" | sort -u)

  if ! command -v eselect &> /dev/null || ! eselect repository list &> /dev/null; then
    # sudo -v first: spin hides output, so a password prompt under it would hang.
    { sudo -v && spin "Installing eselect-repository..." \
      juliet-emerge --noreplace --quiet app-eselect/eselect-repository dev-vcs/git; } \
      || { bootstrap_error "Failed to install eselect-repository" \
        "Run: sudo emerge --noreplace app-eselect/eselect-repository dev-vcs/git"; return 1; }
  fi

  # `eselect repository list -i` marks each enabled repo; the second column is
  # its name. ::gentoo itself is always enabled and never eselect's to remove.
  enabled=$(eselect repository list -i 2> /dev/null | awk 'NR > 1 && $1 ~ /^\[/ {print $2}')

  for repo in $declared; do
    printf '%s\n' "$enabled" | grep -qxF "$repo" && continue
    substep "Enabling overlay $repo..."
    if sudo eselect repository enable "$repo" > /dev/null; then
      spin "Syncing $repo..." sudo -n emaint sync -r "$repo" \
        || bootstrap_error "Failed to sync overlay $repo" "Run: sudo emaint sync -r $repo"
    else
      bootstrap_error "Failed to enable overlay $repo" "Run: sudo eselect repository enable $repo"
    fi
  done

  for repo in $(eselect repository list -i 2> /dev/null \
    | awk 'NR > 1 && $1 ~ /^\[/ && $2 != "gentoo" {print $2}'); do
    printf '%s\n' "$declared" | grep -qxF "$repo" && continue
    # Only repos eselect-repository wrote (its repos.conf/eselect-repo.conf).
    grep -qx "\[$repo\]" /etc/portage/repos.conf/eselect-repo.conf 2> /dev/null || continue
    from=$(grep -lx "$repo" /var/db/pkg/*/*/repository 2> /dev/null \
      | sed -E 's#^/var/db/pkg/##; s#/repository$##' | paste -sd ' ' -)
    if [[ -n "$from" ]]; then
      warn "Overlay $repo isn't in the Portagefile but these came from it: $from — left enabled."
      continue
    fi
    substep "Disabling overlay $repo (not declared in the Portagefile)..."
    sudo eselect repository disable "$repo" > /dev/null \
      || bootstrap_error "Failed to disable overlay $repo" "Run: sudo eselect repository disable $repo"
  done
}

# /etc/portage/package.accept_keywords/juliet, generated from every keyword the
# (combined) Portagefile names: `atom ~amd64` lines and `keywords` lines. Kept
# generated rather than tracked so an extension's packages carry their own
# keywords without editing Juliet.
portage-keywords-file() {
  awk '
    /^[[:space:]]*(#|$)/ || /^repo[[:space:]]/ { next }
    { sub(/#.*/, "") }
    /^keywords[[:space:]]/ { $1 = ""; sub(/^[[:space:]]+/, ""); if (NF > 1) print; next }
    NF > 1 { atom = $1; $1 = ""; sub(/^[[:space:]]+/, ""); print atom, $0 }
  ' "$1"
}

# Install /etc/portage/<kind>/<name> (default: juliet). A fresh stage3 can have
# package.use as a plain file rather than a directory, which `install -D` can't
# write into.
install-portage-file() {
  local src="$1" kind="$2" name="${3:-juliet}"
  if [[ -e "/etc/portage/$kind" && ! -d "/etc/portage/$kind" ]]; then
    bootstrap_error "/etc/portage/$kind is a file, not a directory — can't add $name to it" \
      "Turn it into a directory: sudo mv /etc/portage/$kind /tmp/$kind && sudo mkdir /etc/portage/$kind && sudo mv /tmp/$kind /etc/portage/$kind/default"
    return 2
  fi
  install-system-file "$src" "/etc/portage/$kind/$name"
}

setup-portage() {
  substep "Setting up Portage packages..."
  ensure-gum

  local portagefile="$JULIET_PORTAGEFILE"
  if [[ ! -f "$portagefile" ]]; then
    warn "Portagefile not found at $portagefile"
    return
  fi

  # Keywords and USE first: overlays' packages can't be resolved without them.
  local keywords
  keywords=$(mktemp "${TMPDIR:-/tmp}/juliet-keywords.XXXXXX")
  {
    printf '# Generated by juliet-bootstrap (setup-portage) from the Portagefile.\n'
    printf '# Edit the Portagefile (Juliet or an extension), not this file.\n'
    portage-keywords-file "$portagefile"
  } > "$keywords"
  install-portage-file "$keywords" package.accept_keywords
  local rc_kw=$?
  rm -f "$keywords"
  install-portage-file "$JULIET_DIR/etc/portage/package.use/juliet" package.use
  local rc_use=$?
  (( rc_kw == 2 || rc_use == 2 )) && return
  # Per-package build environments (e.g. neovide under clang): the env file
  # first, then the package.env line that names it.
  local conf
  for conf in "$JULIET_DIR"/etc/portage/env/*.conf; do
    [[ -f "$conf" ]] || continue
    install-system-file "$conf" "/etc/portage/env/$(basename "$conf")"
    (( $? == 2 )) && return
  done
  install-portage-file "$JULIET_DIR/etc/portage/package.env/juliet" package.env
  (( $? == 2 )) && return

  sync-portage-repos "$portagefile" || return

  local packages=() missing=() line atom
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%%#*}"
    [[ "$line" =~ ^[[:space:]]*$ || "$line" =~ ^(repo|keywords)[[:space:]] ]] && continue
    read -r atom _ <<< "$line"
    packages+=("$atom")
  done < "$portagefile"

  for atom in ${packages[@]+"${packages[@]}"}; do
    portage-installed "$atom" || missing+=("$atom")
  done
  if [[ ${#missing[@]} -eq 0 && $rc_use -eq 1 ]]; then
    unchanged "all ${#packages[@]} installed"
    return
  fi

  # In the foreground, not behind spin: a first run builds for an hour or
  # more, and emerge's own progress and errors are the only useful output.
  _step_close
  rlog "Emerging ${#missing[@]} Portage package(s)..."
  # --newuse implies --selective: installed packages are skipped unless their
  # USE changed. When package.use/juliet changed, hand emerge every package so
  # the ones it touches get rebuilt; otherwise only what's missing.
  local -a targets=(${missing[@]+"${missing[@]}"})
  (( rc_use == 0 )) && targets=(${packages[@]+"${packages[@]}"})
  # --keep-going: one package failing to build shouldn't stop the other
  # seventy. Resolution problems (USE, keywords) still stop it up front.
  if ! juliet-emerge --newuse --verbose --keep-going "${targets[@]}"; then
    bootstrap_error "emerge failed for the Portagefile packages" \
      "If emerge asked for USE or keyword changes, add them to Juliet's" \
      "etc/portage/package.use/juliet or the Portagefile (not by hand in /etc/portage)," \
      "then re-run: juliet-bootstrap --enable=portage"
  fi
}

setup-portage-applicable() { is-gentoo; }

# Make wheel polkit's admin group on Gentoo (etc/polkit/49-juliet-wheel.rules).
# Without it every polkit admin prompt asks for root's password, which a locked
# root can't give: the niri polkit agent's prompts (and any GUI action that
# needs an admin) can never succeed. polkitd watches rules.d and reloads on its
# own.
setup-polkit-wheel() {
  is-gentoo || return 0
  substep "Making wheel the polkit admin group..."
  if [[ ! -d /etc/polkit-1 ]]; then
    skip "polkit isn't installed"
    return
  fi
  # rules.d is polkitd's own 0700 directory, so even comparing needs root
  # (install-system-file's plain cmp would always see a difference).
  local src="$JULIET_DIR/etc/polkit/49-juliet-wheel.rules"
  local dest=/etc/polkit-1/rules.d/49-juliet-wheel.rules
  if sudo cmp -s "$src" "$dest"; then
    unchanged "already set"
  else
    sudo install -D -m 644 "$src" "$dest" \
      || bootstrap_error "Failed to install $dest" "Copy it manually: sudo install -D -m 644 $src $dest"
  fi
  if ! id -nG | tr ' ' '\n' | grep -qx wheel; then
    warn "$(id -un) isn't in wheel, so polkit (and sudo) won't accept their password."
  fi
}

setup-polkit-wheel-applicable() { is-gentoo; }
