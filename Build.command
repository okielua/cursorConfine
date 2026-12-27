#!/bin/bash
# Double-click in Finder to test and build this checkout without installing it.
set -euo pipefail
cd "$(dirname "$0")"

if ! xcrun --find actool >/dev/null 2>&1 || ! xcrun --find swift >/dev/null 2>&1; then
    echo "Select a full Xcode installation in Xcode > Settings > Locations > Command Line Tools."
    exit 1
fi

echo "Running the CursorConfine tests…"
swift test
bash release.sh
codesign --verify --deep --strict build/CursorConfine.app
echo "Build complete. Quit the old CursorConfine, then drag the new app into Applications."
open -R "$PWD/build/CursorConfine.app"
