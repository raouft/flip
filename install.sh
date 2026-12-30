#!/bin/sh
# Installs the built app and starts it now and at every login.
# Usage: install.sh test (⌃⌥Tab) | live (⌘Tab and ⌥Tab) | remove
set -eu
cd "$(dirname "$0")"
label=local.flip
app=$HOME/Applications/Flip.app
agent=$HOME/Library/LaunchAgents/$label.plist
case ${1:-} in test | live | remove) ;; *) sed -n 2,3p "$0"; exit 2 ;; esac

# Quitting flip normally hands ⌘Tab back to macOS.
launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
while pgrep -f "$app/Contents/MacOS/flip" >/dev/null; do sleep 0.1; done
if [ "$1" = remove ]; then rm -rf "$agent" "$app"; echo "removed"; exit; fi

mkdir -p "$HOME/Applications" "$HOME/Library/LaunchAgents"
rm -rf "$app"
ditto build/Flip.app "$app"
cat > "$agent" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$label</string>
    <key>ProgramArguments</key><array><string>$app/Contents/MacOS/flip</string><string>run</string><string>$1</string></array>
    <key>AssociatedBundleIdentifiers</key><string>$label</string>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
    <key>ThrottleInterval</key><integer>1</integer>
    <key>ProcessType</key><string>Interactive</string>
    <key>StandardErrorPath</key><string>$HOME/Library/Logs/flip.log</string>
</dict>
</plist>
P
launchctl bootstrap "gui/$(id -u)" "$agent"
echo "installed in $1 mode"
