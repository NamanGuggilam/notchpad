#!/bin/bash
# Installs NotchPad on a Mac: fetches the source, builds it and puts NotchPad.app in ~/Applications.
#   curl -fsSL https://raw.githubusercontent.com/NamanGuggilam/notchpad/main/install.sh | bash
# Needs an Apple silicon Mac and the Xcode Command Line Tools (free; no Xcode, no developer account).
set -euo pipefail
if ! xcode-select -p >/dev/null 2>&1; then
  echo "NotchPad is built on your Mac, which needs Apple's free Command Line Tools."
  echo "A window will ask to install them. When it has finished, run this command again."
  xcode-select --install || true
  exit 1
fi
SRC="${NOTCHPAD_SRC:-$HOME/.local/share/notchpad-src}"
if [ -d "$SRC/.git" ]; then
  git -C "$SRC" pull --ff-only
else
  mkdir -p "$(dirname "$SRC")"
  git clone --depth 1 https://github.com/NamanGuggilam/notchpad.git "$SRC"
fi
echo "Building NotchPad (a few minutes the first time)..."
"$SRC/build.sh"
open -a "$HOME/Applications/NotchPad.app"
echo "NotchPad is installed in ~/Applications and running. To update later, run this command again."
