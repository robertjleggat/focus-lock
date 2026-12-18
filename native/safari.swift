// FocusLock Safari helper (focuslock-safari). Runs as a LaunchAgent in the user's session,
// because only a user process can be granted Automation access to Safari.
// Every second it asks Safari for its tab URLs and closes tabs on the blocked sites.
//
// If it can't read Safari's tabs for `patience` seconds (permission denied, prompt ignored,
// Safari not answering), it quits Safari. The root daemon quits Safari if this process is gone.
//
// Kept separate from main.swift on purpose: macOS ties the Automation permission to this exact
// binary, so daemon changes shouldn't make it ask again.
import AppKit

let env = ProcessInfo.processInfo.environment
let configPath = (env["FOCUSLOCK_ROOT"] ?? "/Library/Application Support/FocusLock") + "/config.json"
let dryRun = env["FOCUSLOCK_DRYRUN"] == "1"           // log instead of quitting Safari
let patience = Double(env["FOCUSLOCK_PATIENCE"] ?? "") ?? 60

// Same list as DaemonSettings.domains in main.swift. Exact hosts, so e.g. music.youtube.com is left alone.
let defaultDomains: Set<String> = [
  "instagram.com", "www.instagram.com",
  "youtube.com", "www.youtube.com", "m.youtube.com",
  "x.com", "www.x.com", "twitter.com", "www.twitter.com", "mobile.twitter.com",
  "reddit.com", "www.reddit.com", "old.reddit.com", "new.reddit.com",
  "linkedin.com", "www.linkedin.com",
  "facebook.com", "www.facebook.com", "m.facebook.com", "web.facebook.com",
]

func log(_ s: String) {
  FileHandle.standardError.write("[\(ISO8601DateFormatter().string(from: Date()))] safari: \(s)\n".data(using: .utf8)!)
}

func blockedDomains() -> Set<String> {
  guard let d = FileManager.default.contents(atPath: configPath),
        let c = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
        let list = (c["daemon"] as? [String: Any])?["blockDomains"] as? [String], !list.isEmpty
  else { return defaultDomains }
  return Set(list.map { $0.lowercased() })
}

func isBlocked(_ url: String, _ domains: Set<String>) -> Bool {
  guard var host = URLComponents(string: url)?.host?.lowercased() else { return false }
  while host.hasSuffix(".") { host.removeLast() }
  return domains.contains(host)
}

func safariPID() -> pid_t? {
  // Fresh lookup each time: this process has no run loop, so NSWorkspace's cached list would go stale.
  let pids = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari")
  return pids.first { !$0.isTerminated }?.processIdentifier
}

// Returns "windowId<TAB>tabIndex<TAB>url" lines, last tab first so closing doesn't shift indexes.
let listScript = NSAppleScript(source: """
  if application "Safari" is running then
    with timeout of 10 seconds
      tell application "Safari"
        set out to ""
        set sep to character id 9 -- "tab" would mean Safari's tab class here
        repeat with w in (every window)
          try
            set wid to id of w
            repeat with i from (count of tabs of w) to 1 by -1
              set u to URL of tab i of w
              if u is not missing value then set out to out & wid & sep & i & sep & u & linefeed
            end repeat
          end try
        end repeat
        return out
      end tell
    end timeout
  end if
  return ""
  """)!

func closeTab(window: Int, index: Int, url: String) -> Bool {
  // Re-check the URL so a tab that moved or navigated in the meantime isn't closed by mistake.
  let quoted = url.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
  let s = NSAppleScript(source: """
    with timeout of 10 seconds
      tell application "Safari"
        set t to tab \(index) of window id \(window)
        if URL of t is "\(quoted)" then
          close t
          return "closed"
        end if
      end tell
    end timeout
    return "moved"
    """)!
  var err: NSDictionary?
  let r = s.executeAndReturnError(&err)
  return err == nil && r.stringValue == "closed"
}

// systemUptime doesn't advance during sleep, so waking the Mac never looks like a long failure.
func uptime() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

// Watchdog on its own thread: the permission prompt blocks the main thread until it's answered.
let lock = NSLock()
var lastOK = uptime()
func markOK() { lock.lock(); lastOK = uptime(); lock.unlock() }
Thread.detachNewThread {
  while true {
    Thread.sleep(forTimeInterval: 1)
    autoreleasepool {
      guard let pid = safariPID() else { markOK(); return }
      lock.lock(); let silent = uptime() - lastOK; lock.unlock()
      if silent > patience {
        log("can't read Safari's tabs for \(Int(silent))s; \(dryRun ? "would quit" : "quitting") Safari")
        if !dryRun { kill(pid, SIGTERM) }
        markOK()
      }
    }
  }
}

log("helper start")
var lastError = 0
while true {
  autoreleasepool {
    guard safariPID() != nil else { return }
    var err: NSDictionary?
    let result = listScript.executeAndReturnError(&err)
    if let err {
      let code = err[NSAppleScript.errorNumber] as? Int ?? -1
      if code != lastError {
        log("error \(code)\(code == -1743 ? " (not allowed: System Settings > Privacy & Security > Automation)" : "")")
        lastError = code
      }
      return
    }
    if lastError != 0 { log("reading tabs again"); lastError = 0 }
    markOK()
    let domains = blockedDomains()
    for line in (result.stringValue ?? "").split(separator: "\n") {
      let f = line.split(separator: "\t", maxSplits: 2).map(String.init)
      guard f.count == 3, let w = Int(f[0]), let i = Int(f[1]), isBlocked(f[2], domains) else { continue }
      // Log the host only, never the full address.
      if closeTab(window: w, index: i, url: f[2]) { log("closed a tab on \(URLComponents(string: f[2])?.host ?? "?")") }
    }
  }
  Thread.sleep(forTimeInterval: 1)
}
