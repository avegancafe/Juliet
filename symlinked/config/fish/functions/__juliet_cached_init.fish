# Source a tool's shell-init script from a cache instead of running the tool on
# every shell start. `starship init`, `brew shellenv`, `mise activate` and friends
# print the same script every time, but forking them costs 10-150ms per shell, and
# far more when many shells start at once (restored tabs, agents spawning shells).
#
# Usage: __juliet_cached_init [--exclude REGEX] [--placeholder-path] NAME CMD [ARGS...]
#   --exclude REGEX     drop matching lines from the output before caching
#   --placeholder-path  generate with a placeholder PATH and write `$PATH` in its
#                       place, for tools (mise) that bake the current PATH in literally
#
# The cache regenerates when it is missing, when the command line changes, or when
# the tool's binary is newer than the cache (i.e. the tool was upgraded).
# Clear everything with: rm -r ~/.cache/fish/juliet-init
function __juliet_cached_init
    argparse --stop-nonopt 'exclude=' placeholder-path -- $argv; or return 2
    set -l name $argv[1]
    set -l cmd $argv[2..]
    set -l bin (command -s -- $cmd[1]); or return 1

    set -l dir ~/.cache/fish/juliet-init
    set -q XDG_CACHE_HOME[1]; and set dir $XDG_CACHE_HOME/fish/juliet-init
    set -l cache $dir/$name.fish
    # Header records how the cache was generated, so edits to the call regenerate it.
    set -l header "# juliet-cached-init: $cmd exclude=$_flag_exclude placeholder=$_flag_placeholder_path"

    set -l first
    test -r $cache; and read -l first <$cache
    if test "$first" != "$header"; or test (path mtime -- (path resolve -- $bin)) -gt (path mtime -- $cache)
        set -l out
        if set -q _flag_placeholder_path
            set out (env -u MISE_SHELL -u __MISE_ORIG_PATH -u __MISE_DIFF -u __MISE_SESSION \
                PATH=/__JULIET_PATH__ $bin $cmd[2..])
            or return 1
            set out (string replace -a -- /__JULIET_PATH__ '$PATH' $out)
        else
            set out ($bin $cmd[2..]); or return 1
        end
        set -q _flag_exclude; and set out (string match -rv -- $_flag_exclude $out)
        command mkdir -p $dir
        # Write to a per-shell temp file and rename, so concurrent shells never
        # source a half-written cache.
        printf '%s\n' $header $out >$cache.$fish_pid; and command mv -f $cache.$fish_pid $cache
    end
    source $cache
end
