# Focus Lock — spec (from interview, 2026-11-18)

A Social Focus–style blocker for hiding distracting parts of sites, built so the protection is hard to switch off.

## Reference: what Social Focus does on Instagram
Seen on the live account, with Social Focus active:
- Home feed hidden (blank main column)
- Stories tray hidden
- "Suggested for you" accounts hidden
- Left nav cut down to Messages, Notifications, and Profile. Home, Search, Explore, Reels, and Create are hidden.
- Grayscale applied to the whole page

From Social Focus itself: 7 sites and 115+ options, plus Pro features: password protection and "Launch Tweaks" (a timeout before you can get in).
Its weakness: the extension can be disabled in chrome://extensions, and the password and timeout don't stop that.

## Decisions (revised: Mac app route)
| Area | Decision |
|---|---|
| Goal | An impediment, not perfect blocking. Some mechanism always stays in place. |
| Anti-disable | A root daemon plus a native-messaging heartbeat. If the extension is off, the sites are blocked in /etc/hosts and Chrome quits. |
| Escape hatches | The daemon keeps Chrome policy IncognitoModeAvailability=1 and BrowserGuestModeEnabled=false. Adding profiles stays allowed. |
| Rules | Root-owned config.json is the only place to weaken rules. |
| Unlocks | Always temporary: wait 2m, then shown for 15m, then hidden again. |
| Safari | A helper closes tabs on the blocked sites; the rest of Safari works. Other known browsers are quit. |
| Schedules | None |
| Sites | Instagram, YouTube, X, Reddit, LinkedIn, Facebook |

## Instagram: keep vs. hide
Keep: DMs, profiles you search for, posting, notifications.
Home is forced to the Following feed (it has no Stories tray). Hide: Stories, Reels (+ routes), Explore (+ routes), suggested accounts, grayscale.
