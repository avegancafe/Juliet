# PATH mutations
# GOPATH is set here rather than with the other language configs below because
# the PATH line for $GOPATH/bin needs it. Set later, it expanded to empty on a
# fresh machine's first shell — $GOPATH/bin became "/bin" and go-installed
# binaries (e.g. claude-statusline) stayed off PATH until a later shell
# inherited the exported var.
set -gx GOPATH "$HOME/go"

set -gx PATH /usr/local/bin $PATH
set -gx PATH "$HOME/.local/bin" $PATH
set -gx PATH "$GOPATH/bin" $PATH
set -gx PATH "$HOME/.cargo/bin" $PATH
set -gx PATH $PATH "$HOME/.foundry/bin"
set -gx PATH $PATH "$HOME/.fly/bin"
set -gx PATH "/opt/homebrew/opt/go@1.20/bin" $PATH
# Keep Homebrew's bin ahead of the /usr/local/bin prepended above (Docker Desktop,
# python.org and GPG Suite put older copies there). A `(npm config get prefix)/bin`
# line used to do this as a side effect, forking node on every shell (~140ms, ~580ms
# when many shells start at once). Global npm bins come from ~/.nodenv/shims.
set -q HOMEBREW_PREFIX; and set -gx PATH $HOMEBREW_PREFIX/bin $PATH
set -gx PATH "$HOME/.config/Juliet/bin" $PATH
set -gx PATH "$HOME/.config/Juliet/bin/git-hoard/bin" $PATH
set -gx PATH /usr/local/games/bin $PATH
set -gx BUN_INSTALL "$HOME/.bun"
set -gx PATH $BUN_INSTALL/bin $PATH

# General system configs
set -gx EDITOR nvim
set fish_color_command 69f0ad
set -gx XDG_CONFIG_HOME $HOME/.config
set -gx TERM xterm-256color
# Literal escapes: what `tput sgr0` / `tput setaf N` print for the xterm-256color
# TERM set above, without forking tput six times per shell.
set -l RESET_CODE \e\(B\e\[m
set -gx LESS_TERMCAP_md \e\[32m
set -gx LESS_TERMCAP_me $RESET_CODE
set -gx LESS_TERMCAP_us \e\[34m
set -gx LESS_TERMCAP_ue $RESET_CODE
set -gx LESS_TERMCAP_so \e\[31m
set -gx LESS_TERMCAP_se $RESET_CODE
set -gx MANPAGER 'nvim +Man!'

# Language-specific configs
# Global, not universal: -U rewrote fish_variables on every shell start, and
# prepending to the universal fish_user_paths grew it without bound.
set -gx PYENV_ROOT $HOME/.pyenv
# --move keeps the old order: user paths (pyenv, ~/.opencode/bin, dev-env/bin, ...) ahead
# of the PATH entries prepended above.
fish_add_path --global --move --path $PYENV_ROOT/bin $fish_user_paths
# node-gyp picks the default `python3` (broken Homebrew python@3.14 — pyexpat fails
# to load), so point native-addon builds at a working interpreter instead.
set -gx PYTHON /opt/homebrew/bin/python3.11
# GOPATH is set in the PATH block above (it's a dependency of that block).
set -gx PIPENV_SHELL_FANCY 1


# Application-specific configs
set -gx GPG_TTY (tty)
set -g FZF_LEGACY_KEYBINDINGS 0
set -gx PG_CONSOLE_COMMAND "pgcli -p 5432 -U $USER -h localhost"
set -gx RIPGREP_CONFIG_PATH "$HOME/.config/ripgrep/rc"
set -gx FOUNDRY_FMT_LINE_LENGTH 100
set -gx FOUNDRY_FMT_TAB_WIDTH 2
set -gx FOUNDRY_FMT_BRACKET_SPACING true
set -gx FOUNDRY_FMT_QUOTE_STYLE single
set -gx NEOVIDE_TITLE_HIDDEN 1
set -gx NEOVIDE_FRAME buttonless

# Juliet-local opencode overrides, layered by opencode BETWEEN the global
# ~/.config/opencode/opencode.json (yours, or laid down by a work tool or
# extension, e.g. an org config with pinned plugins, MCP servers and LSPs)
# and per-project configs. Two rules for Juliet's file:
#   1. Only Juliet-owned opencode.json keys — do NOT add plugin/mcp/lsp keys,
#      that would fork whatever owns the global config.
#   2. NEVER add the deprecated theme/tui/keybinds keys — opencode rewrites
#      any config file containing them in place (verified on 1.18.0), which
#      would dirty this repo. Theme lives in the seeded tui.json instead
#      (see setup-opencode in bin/bootstrap.d/80-opencode.bash).
# Fallback semantics: opencode has ONE OPENCODE_CONFIG slot, so a machine may
# claim it earlier (e.g. conf.d/00-*.fish pointing at a personal local.json
# with `model`/`shell`); Juliet's layer applies where unclaimed.
set -q OPENCODE_CONFIG; or set -gx OPENCODE_CONFIG "$HOME/.config/Juliet/opencode/config.json"
