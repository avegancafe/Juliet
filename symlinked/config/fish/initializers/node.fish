# On Linux nodenv is git-cloned to ~/.nodenv (no package), so its bin dir
# isn't on PATH like the brew install on macOS.
if test -d $HOME/.nodenv/bin
    set -gx PATH $HOME/.nodenv/bin $PATH
end

if status --is-interactive; and command -q nodenv
    # Cached `nodenv init` (see __juliet_cached_init). Two things are left out to keep
    # them off the startup path:
    # - its completions `source` line, which runs `nodenv commands`. completions/nodenv.fish
    #   autoloads them on first <Tab> instead.
    # - the rehash (--no-rehash). It runs in the background below, so shims for newly
    #   installed global npm packages still appear without blocking the prompt.
    __juliet_cached_init --exclude '^source .*completions/nodenv\.fish' \
        nodenv nodenv init - --no-rehash fish
    command nodenv rehash >/dev/null 2>&1 &
    disown 2>/dev/null
end

if status --is-login
    set -gx PATH $HOME/.nodenv/shims $PATH
end
