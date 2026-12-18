# FocusLock

Hides the distracting parts of Instagram, YouTube, X, Reddit, LinkedIn and Facebook in Chrome.
Unlocks are always temporary, and switching the extension off makes the sites unusable instead of unfiltered.

## How it fits together

```
Chrome extension ──connectNative──▶ focuslock-host  (alive only while the extension runs)
   │  hides elements via CSS               │ sends config.json + daemon status
   │  temporary unlocks (wait + typing)    │
   ▼                                       ▼
 popup                          focuslock daemon (root LaunchDaemon, every 2s)
                                 Chrome running && no focuslock-host for 20s?
                                   → /etc/hosts block for all six sites + quit Chrome once
                                 host back for 60s → lift block
                                 also keeps Incognito + Guest mode disabled (Chrome policy)
```

- **Golden path:** the extension is always on. When you want something, use "Unlock…" in the popup: wait 2 minutes, confirm, and it's shown for 15 minutes before hiding itself again.
- **Disabling or removing the extension, or turning off Developer mode:** the sites get blocked system-wide and Chrome quits. Re-enable the extension and the block lifts after about 60 seconds.
- **Closing every Chrome window** is fine. Chrome keeps running but unloads your profile, which stops the extension. The daemon sees that no profile has files open and doesn't count it as a violation. A window open only in another profile (one without the extension) still counts as one.
- **Instagram home:** while `forYou` is on, the regular home page never shows its posts. Normally it is sent to `/?variant=following` (followed accounts only, no Stories tray), where posts stay hidden until you unlock `feed`. While Stories are unlocked, the home page stays put and shows the Stories tray with its posts hidden. `feed` and `stories` have a 30-second wait by default (`unlock.delayOverrides`).
- **Safari:** a helper in your user session (`focuslock-safari`, `native/safari.swift`) closes tabs on the blocked sites within a second or two. It needs Automation permission for Safari. If it can't read Safari's tabs for 60 seconds, it quits Safari. If the helper itself is gone for 20 seconds, the daemon quits Safari. `daemon.safariGuard: false` turns off the daemon's check.
- **Other browsers:** the daemon quits known browsers (Firefox, Arc, Brave, Edge and others) when they run from an Applications folder. `daemon.quitBrowsers` replaces the list; `[]` turns it off.
- **Changing the rules:** edit `/Library/Application Support/FocusLock/config.json` with sudo. Options are `hide` (temporary unlock allowed), `lock` (never unlockable) or `show`. Wait time, typing and duration live under `unlock`. Changes apply within a few seconds.
- The daemon doesn't enforce anything until it has seen the extension once, so setup can't lock you out.

## Before you install

- It runs on macOS with Chrome. Building needs the Xcode Command Line Tools (`xcode-select --install`) for `swiftc`.
- It is built to be hard to switch off. The installer adds a root LaunchDaemon that edits `/etc/hosts`, sets Chrome policies and quits browsers. Read `scripts/install.sh` and `native/main.swift` before you run it with sudo.
- I wrote it for my own Mac. The site list and defaults in `config.json` are mine; change them to suit you.

## Install

```bash
sudo ./scripts/install.sh
```
Then go to chrome://extensions, turn on Developer mode, choose Load unpacked, and select `/Library/Application Support/FocusLock/extension`. Restart Chrome.
Check that `chrome://policy` shows IncognitoModeAvailability and BrowserGuestModeEnabled, and that the popup says "Guard connected".

Uninstall: `sudo ./scripts/uninstall.sh`. Logs: `/var/log/focuslock.log` and `/tmp/focuslock-safari.log` (hosts only, no full addresses).

## Develop

- After editing the extension, re-run `sudo ./scripts/install.sh` (it copies to the root-owned folder), then press reload on the extension. A reload takes well under the 20-second grace period.
- Test the daemon without root: set `FOCUSLOCK_ROOT`, `FOCUSLOCK_HOSTS`, `FOCUSLOCK_POLICY`, `FOCUSLOCK_DRYRUN=1` and `FOCUSLOCK_TICK=0.5`, then run `build/focuslock daemon`.
- The extension ID is pinned by the `key` in `manifest.json` (`ophfjhcipkogaokkfaofcakmaekhhnjk`), and the native host only accepts that ID.

## Known gaps (it's an impediment, not a prison)

- Another Chrome profile without the extension isn't caught while your main profile's extension is running.
- The Claude app's built-in browser, Safari web apps (Add to Dock) and browsers missing from the list aren't covered. Private Safari windows haven't been tested.
- Unlock state lives in `chrome.storage`, so editing it from DevTools would skip the wait.
- `sudo` undoes everything.
- Selectors break when sites change their markup. Reddit and logged-in Facebook selectors haven't been checked against live pages.

## Licence

MIT. See [LICENSE](LICENSE).
