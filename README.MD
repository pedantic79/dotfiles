# dotfiles

Config files and scripts for my macOS and Linux machines. Clone to `~/.dotfiles`, then link what each machine needs by hand:

```sh
git clone https://github.com/pedantic79/dotfiles.git ~/.dotfiles
ln -s ~/.dotfiles/zsh/.zshrc ~/.zshrc
```

| Link | Target in this repo | Machines |
| --- | --- | --- |
| `~/.zshrc` | `zsh/.zshrc` | all |
| `~/.zshrc.local` | `zsh/.zshrc.macos` | macOS |
| `~/.gitconfig` | `git/.gitconfig` | all |
| `~/.gitconfig.local` | `git/.gitconfig.local.linux` | Linux |
| `~/.gitignore_global` | `git/.gitignore_global` | all |
| `~/.tmux.conf` | `tmux/.tmux.conf` | all |
| `~/.config/nvim` | `lazyvim/` | all |
| `~/.config/ghostty` | `ghostty/` | macOS |
| `~/.config/starship.toml` | `starship/starship.toml` | where Starship is used |
| `~/bin/<name>` | `bin/<name>` | as needed |

## Not linked

- **Oh My Zsh**: `.zshrc` expects it in `~/.oh-my-zsh`, with my plugins and themes from [omz_custom](https://github.com/pedantic79/omz_custom) cloned to `~/.omz_custom`.
- **iTerm2**: in Settings > General > Settings, load settings from the custom folder `~/.dotfiles/iterm2`.
- **`~/.gitconfig.local` on macOS**: a plain file for settings that belong to one machine.
- **`git/macOS.gitignore`**: a fuller macOS ignore list, kept for reference.

## Updating

`update-packages.sh` pulls this repo and `omz_custom`, then updates system packages and language tools. `update-go.sh` installs or updates Go on Linux.

Run `tests/git-up.sh` after changing `bin/git-up`.
