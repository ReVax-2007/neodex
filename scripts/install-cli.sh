#!/bin/sh
# Link the `neodex` and `neo` commands into ~/.local/bin and install zsh completion.
set -e
REPO="$(cd "$(dirname "$0")/.." && pwd)"

mkdir -p "$HOME/.local/bin"
ln -sf "$REPO/bin/neodex" "$HOME/.local/bin/neodex"
ln -sf "$REPO/bin/neodex" "$HOME/.local/bin/neo"
echo "installed ~/.local/bin/neodex and ~/.local/bin/neo"
case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) echo "note: add ~/.local/bin to your PATH" ;; esac

# zsh completion: the first folder that zsh already searches and we can write to.
OMZ_CUSTOM="${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}"
if [ -d "$OMZ_CUSTOM" ]; then
  DEST="$OMZ_CUSTOM/completions"
elif command -v brew >/dev/null && [ -w "$(brew --prefix)/share/zsh/site-functions" ]; then
  DEST="$(brew --prefix)/share/zsh/site-functions"
else
  DEST="$HOME/.zfunc"
  echo "note: add this to ~/.zshrc before compinit:  fpath=(~/.zfunc \$fpath)"
fi
mkdir -p "$DEST"
ln -sf "$REPO/bin/_neodex" "$DEST/_neodex"
echo "installed zsh completion in $DEST (open a new shell, or run: exec zsh)"
