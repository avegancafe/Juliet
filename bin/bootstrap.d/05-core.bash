# shellcheck shell=bash disable=SC2034  # globals are shared across modules
# Sourced by bin/juliet-bootstrap (never run directly).
# Core phases that always run, before any category: dependency check,
# self-update, machine-local git config, and stowing dotfiles.

setup-git() {
  substep "Setting up git..."
  mkdir -p ~/.config/local
  if [[ -f ~/.config/local/gitconfig ]]; then
    unchanged "already configured"
  else
    # Seeded here: the .gitconfig__local template is no longer tracked (80c2dd0).
    # Identity ([user] name/email) comes from the extension's gitconfig.
    cat > ~/.config/local/gitconfig << 'GITCONFIG'
# Machine-local git overrides, included last by ~/.gitconfig so they win.
# Keep only settings specific to this machine.
GITCONFIG
  fi
}

# One hash over everything bootstrap loads at startup: the entry script, its
# bin/bootstrap.d modules and _util.bash. update-juliet compares it across the
# pull to decide whether the code in memory is stale.
bootstrap-code-hash() {
  cat "$1/bin/juliet-bootstrap" "$1"/bin/bootstrap.d/*.bash "$1/_util.bash" 2> /dev/null \
    | sha256sum | cut -d' ' -f1
}

update-juliet() {
  substep "Updating Juliet repository..."
  WORKDIR="$HOME/.config/Juliet"
  if [ -d "$WORKDIR" ]; then
    cd "$WORKDIR"

    if ! git diff --quiet; then
      skip "unstaged changes in ~/.config/Juliet"
      cd - > /dev/null
      return
    fi


    DEFAULT_BRANCH=$(git remote show origin | grep 'HEAD branch' | cut -d' ' -f5)

    CURRENT_BRANCH=$(git rev-parse --abbrev-ref HEAD)
    if [ "$CURRENT_BRANCH" = "$DEFAULT_BRANCH" ]; then
      local self="$WORKDIR/bin/juliet-bootstrap"
      local old_hash=""
      [[ -f "$self" ]] && old_hash=$(bootstrap-code-hash "$WORKDIR")

      local before pull_out
      before=$(git rev-parse HEAD)
      if ! pull_out=$(git pull 2>&1); then
        _step_close
        printf '%s\n' "$pull_out" | sed 's/^/      /' >&2
        bootstrap_error "git pull failed in $WORKDIR"
      elif [[ "$(git rev-parse HEAD)" == "$before" ]]; then
        unchanged "already up to date"
      else
        step_done "pulled $(git rev-list --count "$before..HEAD") commit(s)"
      fi

      # If the pull changed this script, a bootstrap.d module or _util.bash,
      # the rest of this run would execute against the stale, already-loaded
      # copy in memory. Re-exec the
      # freshly pulled version with the exact original arguments instead, so
      # any new steps/fixes take effect immediately rather than on the next
      # invocation. Guarded by JULIET_BOOTSTRAP_REEXEC so a re-exec loop can't
      # happen even if the script kept changing underneath itself.
      if [[ -n "$old_hash" && -z "${JULIET_BOOTSTRAP_REEXEC:-}" ]]; then
        local new_hash
        new_hash=$(bootstrap-code-hash "$WORKDIR")
        if [[ "$new_hash" != "$old_hash" ]]; then
          substep "juliet-bootstrap was updated by the pull — re-executing the new version..."
          _step_close
          cd - > /dev/null
          JULIET_BOOTSTRAP_REEXEC=1 exec "$self" "${ORIGINAL_ARGS[@]}"
        fi
      fi
    else
      warn "Warning: ~/.config/Juliet is not on the default branch. Current branch: $CURRENT_BRANCH"
      return
    fi

    cd - > /dev/null
  else
    error "Juliet directory not found at $WORKDIR"
  fi
}

# Install the tools bootstrap itself relies on before it uses them: stow (for
# symlinking dotfiles in core setup) and gum (for the confirmation prompts).
# The full package steps run later and are idempotent, so this early install is
# just to satisfy the ordering dependency.
ensure-bootstrap-deps() {
  substep "Checking stow and gum..."
  if is-macos; then
    ensure-brew
    for tool in stow gum; do
      command -v "$tool" &> /dev/null && continue
      rlog "Installing $tool via brew..."
      brew install "$tool"
    done
  elif is-fedora; then
    for tool in stow gum; do
      command -v "$tool" &> /dev/null && continue
      rlog "Installing $tool via dnf..."
      sudo dnf install -y "$tool"
    done
  elif is-gentoo; then
    # A stage3 has no sudo, and every system step needs it.
    if ! command -v sudo &> /dev/null; then
      fatal "sudo isn't installed. As root: emerge app-admin/sudo, allow %wheel with visudo, usermod -aG wheel $(id -un), then re-run."
    fi
    # git too: a stage3 has none, and the overlays setup-portage enables sync
    # over git. curl fetches gum, which has no ebuild (ensure-gum).
    local atoms=()
    command -v stow &> /dev/null || atoms+=(app-admin/stow)
    command -v git &> /dev/null || atoms+=(dev-vcs/git)
    command -v curl &> /dev/null || atoms+=(net-misc/curl)
    if (( ${#atoms[@]} > 0 )); then
      rlog "Installing ${atoms[*]} via emerge..."
      juliet-emerge --noreplace "${atoms[@]}"
    fi
    ensure-gum
  fi
  unchanged "already installed"
}

# Files Juliet stows that other apps rewrite in place. An app that writes to a
# stow symlink normally lands on the tracked file (visible as a git diff), but
# some replace the symlink with a real file instead — Firefox's "make me your
# default browser" does exactly that to mimeapps.list. That single real file
# makes stow abort the *entire* config tree, so nothing new gets linked and the
# failure looks unrelated to whatever config went missing. The repo copy is the
# source of truth here, so take it back; the displaced file is kept alongside as
# a .pre-stow.bak rather than deleted outright.
STOW_RECLAIMABLE=(
  "$HOME/.config/mimeapps.list"
)

reclaim-stow-casualties() {
  local target
  for target in "${STOW_RECLAIMABLE[@]}"; do
    # Only a *real* file is a conflict; a symlink (ours) or a missing file is fine.
    if [[ -f "$target" && ! -L "$target" ]]; then
      substep "Reclaiming $(basename "$target") (an app replaced the Juliet symlink with a real file)..."
      mv -f "$target" "$target.pre-stow.bak" \
        || bootstrap_error "Could not move $target aside" \
          "Remove it by hand, then re-run: juliet-bootstrap"
      notice "Previous $(basename "$target") saved as $target.pre-stow.bak"
    fi
  done
}

# OS litter that lands in symlinked/ when a folder is opened in Finder. It's
# gitignored, but stow doesn't know that: a stray .DS_Store in symlinked/home
# collides with the real ~/.DS_Store and aborts stowing the entire home tree.
STOW_IGNORES=(--ignore='\.DS_Store')
# Files an extension overrides, as absolute target paths (set by
# prepare-extension-overrides). stow must skip each one, or it sees the
# extension's link as a foreign file and aborts the whole package.
EXTENSION_OVERRIDE_TARGETS=()

# Print one stow --ignore per override target under the target root $1,
# relative to it: stow matches `^rel$` against the path from the package top.
stow-override-ignores() {
  local root="$1" target
  for target in ${EXTENSION_OVERRIDE_TARGETS[@]+"${EXTENSION_OVERRIDE_TARGETS[@]}"}; do
    [[ "$target" == "$root/"* ]] || continue
    printf -- '--ignore=^%s$\n' "$(printf '%s' "${target#"$root/"}" | sed 's/[][\.*^$+?(){}|]/\\&/g')"
  done
}

# Older installs stowed ~/.claude before it existed, so stow folded it into one
# link to symlinked/home/.claude — and every byte Claude Code writes (history,
# sessions, caches, the generated settings.json) then landed in the repo. Turn
# that link back into a real directory: move everything but the tracked mods/
# out of the repo by rename (same filesystem, nothing copied or deleted), then
# let the mods unfold below and stow link only what Juliet tracks.
unfold-claude-dir() {
  local repo_claude="$HOME/.config/Juliet/symlinked/home/.claude"
  [[ -L ~/.claude && "$(readlink -f ~/.claude)" == "$(readlink -f "$repo_claude")" ]] || return 0
  substep "Moving ~/.claude out of the Juliet repo (it was one stow link into symlinked/)..."
  local running
  running="$(pgrep -lx 'claude|Claude' || true)"
  if [[ -n "$running" ]]; then
    bootstrap_error "Claude is running, and it writes into ~/.claude — left ~/.claude as it was." \
      "Quit every Claude session and the Claude app, then re-run: juliet-bootstrap" \
      "Still running: $(tr '\n' ' ' <<<"$running")"
    return 1
  fi
  local staging="$HOME/.claude.migrating" entry
  if [[ -e "$staging" ]]; then
    bootstrap_error "$staging already exists (an earlier move stopped partway)." \
      "Compare it with $repo_claude, move it aside, then re-run: juliet-bootstrap"
    return 1
  fi
  mkdir "$staging" || { bootstrap_error "Could not create $staging"; return 1; }
  while IFS= read -r -d '' entry; do
    [[ "$(basename "$entry")" == mods ]] && continue
    if ! mv "$entry" "$staging/"; then
      bootstrap_error "Could not move $entry into $staging — stopped; nothing was deleted." \
        "Move the rest of $repo_claude (except mods/) into $staging by hand, then:" \
        "unlink ~/.claude && mv $staging ~/.claude"
      return 1
    fi
  done < <(find "$repo_claude" -mindepth 1 -maxdepth 1 -print0)
  if ! { unlink ~/.claude && mv "$staging" ~/.claude; }; then
    bootstrap_error "Could not swap $staging in for the ~/.claude link" \
      "Finish by hand: unlink ~/.claude && mv $staging ~/.claude"
    return 1
  fi
  # shellcheck disable=SC2088  # a literal ~ is what the message means
  notice "~/.claude is now a real directory; the repo keeps only the tracked mods"
}

# Directories other programs write into at runtime. If nothing else is in one,
# stow "folds" it: the whole directory becomes one symlink into symlinked/, and
# every file an app or installer adds there lands in the repo as untracked
# junk. Examples: Epiphany web apps and Zen's launcher in applications/,
# autostart entries, completions from installers such as bun and docker,
# GTK file-chooser bookmarks, noctalia's plugin installs. Keep each one a real
# directory, so stow links only Juliet's tracked files inside it. Format:
# "<stow package> <path relative to that package's target>".
JULIET_REAL_DIRS=(
  "home .local/share/applications"
  "home .local/share/noctalia/plugins"
  "config autostart"
  "config gtk-3.0"
  "config gtk-4.0"
  "config fish/conf.d"
  "config fish/completions"
  "config fish/functions"
)

# Make $1 (a target directory) real if stow folded it into a link to $2, its
# source in the repo. Then move out of the repo whatever in $2 git doesn't
# track (what apps wrote through the link), so stow doesn't link it back.
# Tracked entries stay for stow to link. Moves are renames: nothing is deleted.
real-dir-from-fold() {
  local dir="$1" src="$2" entry name moved=0
  if [[ -L "$dir" ]]; then
    # Leave any link Juliet didn't make alone.
    [[ "$(readlink -f "$dir")" == "$(cd "$src" && pwd -P)" ]] || return 0
    rm "$dir" || return 1
    notice "Unfolded ~/${dir#"$HOME/"}: it was one link into Juliet, so apps wrote into the repo"
  fi
  mkdir -p "$dir" || return 1
  while IFS= read -r -d '' entry; do
    name=$(basename "$entry")
    [[ "$name" == .DS_Store ]] && continue
    [[ -n "$(git -C "$JULIET_DIR" ls-files -- "$entry" | head -1)" ]] && continue
    if [[ -e "$dir/$name" || -L "$dir/$name" ]]; then
      warn "Both $entry (untracked, in Juliet) and ~/${dir#"$HOME/"}/$name exist. Keep one and delete the other."
      continue
    fi
    mv "$entry" "$dir/" && moved=$(( moved + 1 ))
  done < <(find "$src" -mindepth 1 -maxdepth 1 -print0)
  (( moved == 0 )) || notice "Moved $moved untracked file(s) out of Juliet into ~/${dir#"$HOME/"}"
}

# Run real-dir-from-fold for each JULIET_REAL_DIRS entry and for every
# ancestor between it and its target root, outermost first (a folded parent
# would otherwise hold the child inside the repo).
keep-real-dirs() {
  local spec pkg rel root path part
  for spec in "${JULIET_REAL_DIRS[@]}"; do
    pkg=${spec%% *} rel=${spec#* }
    [[ "$pkg" == home ]] && root="$HOME" || root="$HOME/.config"
    [[ -d "$JULIET_DIR/symlinked/$pkg/$rel" ]] || continue
    path=""
    for part in ${rel//\// }; do
      path="${path:+$path/}$part"
      real-dir-from-fold "$root/$path" "$JULIET_DIR/symlinked/$pkg/$path"
    done
  done
}

symlink-dotfiles() {
  substep "Symlinking dotfiles..."
  unfold-claude-dir
  mkdir ~/.claude 2>/dev/null || true
  # Keep ~/.config/opencode a real dir so stow file-links only our tracked
  # content (commands/, plugins/) into it; opencode writes node_modules/
  # package.json (its own bun-managed plugin deps) at that root, which must
  # stay out of the repo. opencode.json and tui.json are deliberately NOT
  # stowed — opencode (and tools managing its global file) write config files, and a write through a
  # symlink would dirty this repo (see setup-opencode for the layering).
  mkdir -p ~/.config/opencode 2>/dev/null || true
  # Same for ~/.claude/mods: Claude Code writes type scaffolding for every
  # mod it runs (marketplace ones too, e.g. task-graph) under
  # ~/.claude/mods/<name>/. A folded stow link would put that in the repo, so
  # unfold an old link and let stow link only the mods Juliet tracks.
  if [[ -L ~/.claude/mods && "$(readlink -f ~/.claude/mods)" == "$HOME/.config/Juliet/symlinked/"* ]]; then
    rm ~/.claude/mods
  fi
  mkdir -p ~/.claude/mods 2>/dev/null || true
  keep-real-dirs
  reclaim-stow-casualties
  prepare-extension-overrides
  local links=0
  stow-package home "$HOME" \
    || bootstrap_error "stow home failed — conflicts with existing real files (see above)." \
      "Resolve the conflicts, then re-run: juliet-bootstrap"
  stow-package config "$HOME/.config" \
    || bootstrap_error "stow config failed — conflicts with existing real files (see above)." \
      "Resolve the conflicts, then re-run: juliet-bootstrap"
  # local-state only exists when something needs ~/.local/state files
  if [[ -d $HOME/.config/Juliet/symlinked/local-state ]]; then
    mkdir -p "$HOME/.local/state"
    stow-package local-state "$HOME/.local/state"
  fi
  link-extension-overrides
  (( links > 0 )) || unchanged "already linked"
}

# A real file where Juliet wants a link makes stow abort the *whole* package,
# so one stock file leaves every other config unlinked. A fresh account has a
# few: fish writes ~/.config/fish/config.fish on its first launch, distros seed
# others from /etc/skel. Ask stow (dry run) which files are in the way and move
# each aside to <file>.juliet-bak (or .juliet-bak.<timestamp> if that's taken),
# so nothing is lost and the stow goes through. Only plain files are moved;
# a conflicting directory or anything else still fails the stow, loudly.
# Covers stow 2.4's "cannot stow X over existing target Y since neither a link
# nor a directory" and 2.3's "existing target is neither a link nor a
# directory: Y".
move-stow-conflicts() {
  local pkg="$1" target="$2" rel file bak
  shift 2
  while IFS= read -r rel; do
    [[ -n "$rel" ]] || continue
    file="$target/$rel"
    [[ -f "$file" && ! -L "$file" ]] || continue
    bak="$file.juliet-bak"
    [[ -e "$bak" ]] && bak="$file.juliet-bak.$(date +%Y%m%d%H%M%S)"
    if mv "$file" "$bak"; then
      # shellcheck disable=SC2088  # a literal ~ is what the message means
      [[ "$file" == "$HOME/"* ]] && file="~/${file#"$HOME"/}"
      notice "Moved $file aside to $(basename "$bak") so Juliet's copy can be linked"
    else
      bootstrap_error "Could not move $file out of stow's way" \
        "Move or delete it, then re-run: juliet-bootstrap"
    fi
  done < <(stow -n -v "$@" --target="$target" --dir="$HOME/.config/Juliet/symlinked" "$pkg" 2>&1 \
    | sed -nE \
      -e 's/^[[:space:]]*\* cannot stow .* over existing target (.*) since neither a link nor a directory.*/\1/p' \
      -e 's/^[[:space:]]*\* existing target is neither a link nor a directory: (.*)$/\1/p')
}

# stow one package verbosely, adding the links it made to the caller's
# `links` count. Output stays hidden unless stow fails (conflict details).
stow-package() {
  local out rc=0 ignore
  local -a ignores=("${STOW_IGNORES[@]}")
  while IFS= read -r ignore; do
    [[ -n "$ignore" ]] && ignores+=("$ignore")
  done < <(stow-override-ignores "$2")
  move-stow-conflicts "$1" "$2" "${ignores[@]}"
  out=$(stow -v "${ignores[@]}" --target="$2" --dir="$HOME/.config/Juliet/symlinked" "$1" 2>&1) || rc=$?
  links=$(( links + $(grep -c '^LINK:' <<< "$out") ))
  if (( rc != 0 )); then
    _step_close
    printf '%s\n' "$out" | sed 's/^/      /' >&2
  fi
  return $rc
}
