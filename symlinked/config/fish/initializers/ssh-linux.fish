# Linux: use GNOME's SSH agent, which keeps key passphrases in the login keyring
# (unlocked by the sddm password). Enabled by juliet-bootstrap's
# setup-desktop-services. An agent forwarded over SSH wins.
if not set -q SSH_AUTH_SOCK; and test -S "$XDG_RUNTIME_DIR/gcr/ssh"
    set -gx SSH_AUTH_SOCK "$XDG_RUNTIME_DIR/gcr/ssh"
end
