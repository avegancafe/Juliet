# Shadows Homebrew's vendor_conf.d/mise-activate.fish (fish skips a vendor conf.d
# file when the user conf.d has one with the same name). Same behavior, except the
# `mise activate fish` script comes from a cache instead of forking mise on every
# shell start (~25ms, ~175ms when many shells start together). mise's per-prompt
# hook-env still runs, so tool versions and env stay live.
#
# conf.d runs before config.fish puts Homebrew on PATH, so look mise up by path too.
if test "$MISE_FISH_AUTO_ACTIVATE" != 0
    for __mise_bin in (command -s mise) /opt/homebrew/opt/mise/bin/mise /home/linuxbrew/.linuxbrew/opt/mise/bin/mise
        if test -x $__mise_bin
            __juliet_cached_init --placeholder-path mise $__mise_bin activate fish
            break
        end
    end
    set -e __mise_bin
end
