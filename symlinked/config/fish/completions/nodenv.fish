# Autoloaded on first <Tab> after `nodenv`, instead of on every shell start
# (`nodenv init` would otherwise source this at startup, see initializers/node.fish).
# nodenv ships its completions next to its bin dir: brew Cellar and git clone alike.
set -l __nodenv_bin (command -s nodenv); or exit
set -l __nodenv_comp (path dirname (path resolve -- $__nodenv_bin))/../completions/nodenv.fish
test -r $__nodenv_comp; and source $__nodenv_comp
