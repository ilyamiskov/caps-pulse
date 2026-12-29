#!/bin/zsh
# Builds Caps Pulse.app into build/. With --install, also replaces the copy in
# /Applications and opens it.
set -euo pipefail
cd "${0:A:h}"

# Built outside this folder: iCloud adds file attributes that codesign rejects.
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
app="$work/Caps Pulse.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"

swiftc -O -swift-version 5 -target arm64-apple-macosx26.0 \
    Sources/*.swift -o "$app/Contents/MacOS/CapsPulse"
cp Info.plist "$app/Contents/Info.plist"
xcrun actool Icon/AppIcon.icon --compile "$app/Contents/Resources" \
    --app-icon AppIcon --platform macosx --minimum-deployment-target 26.0 \
    --output-partial-info-plist "$work/icon.plist" >/dev/null
cp THIRD-PARTY.md "$app/Contents/Resources/"
# The pictures in the About window aren't in the repository. Take them from an
# earlier build or the installed app, if there is one.
for from in "build/Caps Pulse.app" "/Applications/Caps Pulse.app"; do
    for picture in "$from"/Contents/Resources/About*.png(N); do
        cp "$picture" "$app/Contents/Resources/"
    done
done
xattr -cr "$app"
codesign --force --sign - "$app"
codesign --verify --strict "$app"

mkdir -p build
rm -rf "build/Caps Pulse.app"
ditto "$app" "build/Caps Pulse.app"
echo "Built build/Caps Pulse.app"

if [[ "${1:-}" == "--install" ]]; then
    installed="/Applications/Caps Pulse.app"
    if pgrep -x CapsPulse >/dev/null; then
        osascript -e 'quit app id "local.caps-pulse"' || true
        for _ in {1..25}; do pgrep -x CapsPulse >/dev/null || break; sleep 0.2; done
        if pgrep -x CapsPulse >/dev/null; then
            echo "Caps Pulse is still running. Quit it and try again." >&2
            exit 1
        fi
    fi
    rm -rf "$installed"
    ditto "$app" "$installed"
    open "$installed"
    echo "Installed $installed"
fi
