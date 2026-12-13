# Cached: see functions/__juliet_cached_init.fish
if test -f /opt/homebrew/bin/brew
    __juliet_cached_init brew /opt/homebrew/bin/brew shellenv fish
else if test -f /home/linuxbrew/.linuxbrew/bin/brew
    __juliet_cached_init brew /home/linuxbrew/.linuxbrew/bin/brew shellenv fish
end

set -gx DEBUG ''

set script_dir (dirname (status --current-filename))
source $script_dir/env.fish 2>/dev/null
source $script_dir/_util.fish

function sourcedir --description "Source all files in a directory"
    for file in $argv[1]/*
        if string match -r '\.fish$' $file 2>&1 > /dev/null
            debuglog "Sourcing $file..."
            source $file
        end
    end
end

sourcedir $script_dir/initializers
sourcedir $script_dir/functions/aliases


# Man pages installed under ~/.local
set -gx MANPATH "$HOME/.local/share/man" $MANPATH

# Local environment variables
if test -f ~/.config/local/.env
    envsource ~/.config/local/.env
end

# welcome, here is your fortune for this shell
# (after the .env load: FORTUNE is set there)
if command -v fortune 2&> /dev/null && test -n "$FORTUNE" && status --is-interactive
    fortune
end

# Claude Code Agent Teams
set -gx CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS 1

# The next line updates PATH for the Google Cloud SDK.
if test -f "$HOME/google-cloud-sdk/path.fish.inc"
    source "$HOME/google-cloud-sdk/path.fish.inc"
end

# opencode (its installer runs with --no-modify-path; see setup-opencode)
if test -d "$HOME/.opencode/bin"
    fish_add_path "$HOME/.opencode/bin"
end

# Claude Code Subagent Model
set -gx CLAUDE_CODE_SUBAGENT_MODEL opus

# J2 Initializers
for file in ~/workspace/dev-env/initializers/fish/*; source $file; end

# J2 Man Pages
set -gx MANPATH "$HOME/.local/share/man" $MANPATH
