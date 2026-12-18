#!/bin/bash
# Installs FocusLock. Run: sudo ./scripts/install.sh
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Run with sudo"; exit 1; }

REPO="$(cd "$(dirname "$0")/.." && pwd)"
DEST="/Library/Application Support/FocusLock"
EXT_ID="$(cat "$REPO/scripts/extension-id.txt")"
NMH_DIR="/Library/Google/Chrome/NativeMessagingHosts"
PLIST="/Library/LaunchDaemons/com.focuslock.daemon.plist"
AGENT="/Library/LaunchAgents/com.focuslock.safari.plist"
GUI_UID="$(id -u "${SUDO_USER:-root}")"

echo "Building…"
sudo -u "${SUDO_USER:-root}" mkdir -p "$REPO/build"  # build/ is git-ignored, so a fresh clone has none
sudo -u "${SUDO_USER:-root}" swiftc -O "$REPO/native/main.swift" -o "$REPO/build/focuslock"
sudo -u "${SUDO_USER:-root}" "$REPO/scripts/build-safari-helper.sh"

mkdir -p "$DEST"
install -m 755 "$REPO/build/focuslock" "$DEST/focuslock"
install -m 755 "$REPO/build/focuslock" "$DEST/focuslock-host"
# Replace the Safari helper only when it changed: macOS ties its Automation permission to the binary.
cmp -s "$REPO/build/focuslock-safari" "$DEST/focuslock-safari" || install -m 755 "$REPO/build/focuslock-safari" "$DEST/focuslock-safari"
rm -rf "$DEST/extension"
cp -R "$REPO/extension" "$DEST/extension"
if [[ ! -f "$DEST/config.json" ]]; then
  install -m 644 "$REPO/config.json" "$DEST/config.json"
else
  echo "Keeping existing $DEST/config.json"
fi
chown -R root:wheel "$DEST"
chmod -R go-w "$DEST"

mkdir -p "$NMH_DIR"
cat > "$NMH_DIR/com.focuslock.host.json" <<EOF
{
  "name": "com.focuslock.host",
  "description": "FocusLock guard",
  "path": "$DEST/focuslock-host",
  "type": "stdio",
  "allowed_origins": ["chrome-extension://$EXT_ID/"]
}
EOF
chmod 644 "$NMH_DIR/com.focuslock.host.json"

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>com.focuslock.daemon</string>
  <key>ProgramArguments</key><array><string>$DEST/focuslock</string><string>daemon</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardErrorPath</key><string>/var/log/focuslock.log</string>
</dict></plist>
EOF
chmod 644 "$PLIST"
# bootout returns before the old job is fully gone, so retry bootstrap briefly.
load_job() { # domain plist
  launchctl bootout "$1" "$2" 2>/dev/null || true
  for _ in 1 2 3 4 5; do launchctl bootstrap "$1" "$2" 2>/dev/null && return 0; sleep 1; done
  launchctl bootstrap "$1" "$2"
}

cat > "$AGENT" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>com.focuslock.safari</string>
  <key>ProgramArguments</key><array><string>$DEST/focuslock-safari</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
  <key>ProcessType</key><string>Interactive</string>
  <key>StandardErrorPath</key><string>/tmp/focuslock-safari.log</string>
</dict></plist>
EOF
chmod 644 "$AGENT"

load_job system "$PLIST"
if [[ "$GUI_UID" -ne 0 ]]; then load_job "gui/$GUI_UID" "$AGENT"; else echo "Log out and in to start the Safari helper."; fi

cat <<EOF

FocusLock installed. Daemon is running but NOT enforcing until it first sees the extension.

Next:
  1. Chrome → chrome://extensions → enable Developer mode → Load unpacked →
       $DEST/extension
     (extension ID should be $EXT_ID)
  2. Restart Chrome so Incognito/Guest policies apply (check chrome://policy).
  3. Click the FocusLock toolbar icon: it should say "Guard connected".
  4. Open Safari. When macOS asks whether focuslock-safari may control Safari, click Allow.
     Without it, Safari is quit after about a minute. Change it later in
     System Settings > Privacy & Security > Automation. Log: /tmp/focuslock-safari.log

From then on, disabling/removing the extension (or turning off Developer mode)
blocks the sites system-wide and quits Chrome. Re-enable it and the block lifts
after ~60s. Log: /var/log/focuslock.log
EOF
