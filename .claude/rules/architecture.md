# Repository Architecture

## Directory Structure

```
Juliet/
├── symlinked/
│   ├── config/      # Files → ~/.config/
│   └── home/        # Files → ~/
├── bin/             # Utility scripts
│   └── bootstrap.d/ # juliet-bootstrap's steps: one module per category
├── etc/             # Assets (fonts, themes, wallpapers)
├── Brewfile         # Homebrew packages (macOS)
├── Portagefile      # Portage packages (Gentoo)
└── _util.bash       # Shared bash utilities
```

## Stow Symlink Behavior

GNU Stow creates symlinks at different levels:

- **Folder symlinks**: If target folder doesn't exist, stow symlinks the entire folder
  - Example: `~/.config/fuzzel` → `Juliet/symlinked/config/fuzzel/`
- **File symlinks**: If target folder exists with other contents, stow creates file-level symlinks
- **Folders apps write into** (applications/, autostart/, fish completions, ...) must not be folder symlinks, or the app's files land in the repo. List them in `JULIET_REAL_DIRS` (`bin/bootstrap.d/05-core.bash`): bootstrap keeps each a real folder and moves untracked files out of the repo into it.

### Critical Rule

**Always edit files in `symlinked/`** - never delete files in `~/.config/` and recreate symlinks without checking if the parent folder is already a symlink. This can create circular symlinks and data loss.

## Stow Commands

```bash
# Symlink config files to ~/.config/
stow --target=$HOME/.config --dir=$HOME/.config/Juliet/symlinked config

# Symlink home files to ~/
stow --target=$HOME --dir=$HOME/.config/Juliet/symlinked home
```

## Key Configuration Systems

| System | Entry Point | Notes |
|--------|-------------|-------|
| Neovim | `symlinked/config/nvim/init.lua` | Config in Fennel (`fnl/Juliet/`) |
| Fish | `symlinked/config/fish/config.fish` | Aliases in `functions/aliases/` |
| Rex | `symlinked/config/rex/init.lua` | Primary terminal (multiplexer); stow links the file into a real `~/.config/rex` |
| Ghostty | `symlinked/config/ghostty/config` | Fallback terminal |
| Niri | `symlinked/config/niri/config.kdl` | Wayland compositor |
| Local overrides + secrets | `~/.config/local/` | Outside the repo, never committed — see `rules/local-config.md` |
