# On Gentoo rbenv is git-cloned to ~/.rbenv (no ebuild), so its bin dir isn't
# on PATH like the brew/dnf installs.
if test -d $HOME/.rbenv/bin
    set -gx PATH $HOME/.rbenv/bin $PATH
end
