#!/bin/bash
# Removes FocusLock completely. Run: sudo ./scripts/uninstall.sh
set -uo pipefail
[[ $EUID -eq 0 ]] || { echo "Run with sudo"; exit 1; }

read -r -p "Type 'remove focuslock' to uninstall: " ans
[[ "$ans" == "remove focuslock" ]] || { echo "Aborted."; exit 1; }

launchctl bootout system /Library/LaunchDaemons/com.focuslock.daemon.plist 2>/dev/null
rm -f /Library/LaunchDaemons/com.focuslock.daemon.plist
launchctl bootout "gui/$(id -u "${SUDO_USER:-root}")" /Library/LaunchAgents/com.focuslock.safari.plist 2>/dev/null
rm -f /Library/LaunchAgents/com.focuslock.safari.plist
rm -f /Library/Google/Chrome/NativeMessagingHosts/com.focuslock.host.json

# Strip the hosts block
sed -i '' '/^# >>> FocusLock block >>>$/,/^# <<< FocusLock block <<<$/d' /etc/hosts
dscacheutil -flushcache; killall -HUP mDNSResponder 2>/dev/null

# Remove only the policy keys FocusLock set
POL="/Library/Managed Preferences/com.google.Chrome.plist"
if [[ -f "$POL" ]]; then
  /usr/libexec/PlistBuddy -c "Delete :IncognitoModeAvailability" "$POL" 2>/dev/null
  /usr/libexec/PlistBuddy -c "Delete :BrowserGuestModeEnabled" "$POL" 2>/dev/null
fi

rm -rf "/Library/Application Support/FocusLock"
echo "Removed. Also remove the extension in chrome://extensions and restart Chrome."
