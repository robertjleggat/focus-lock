// FocusLock native component. One binary, two roles:
//   focuslock daemon   — root LaunchDaemon. If Chrome has a window open but the extension's native
//                        host isn't running (extension disabled/removed), block the sites in /etc/hosts
//                        and quit Chrome once. Unblocks after the host has been back for a while.
//                        Chrome left running with no window is fine: it stops the extension itself.
//                        Also quits Safari if the focuslock-safari helper (safari.swift) is gone,
//                        and quits other known browsers, which have no FocusLock at all.
//   focuslock-host     — Chrome native-messaging host (same binary, selected by argv[0]).
//                        Sends config.json + daemon status to the extension. Its process
//                        existing IS the heartbeat: Chrome kills it when the extension stops.
import Foundation

let env = ProcessInfo.processInfo.environment
let rootDir = env["FOCUSLOCK_ROOT"] ?? "/Library/Application Support/FocusLock"
let configPath = rootDir + "/config.json"
let statePath = rootDir + "/state.json"
let hostsPath = env["FOCUSLOCK_HOSTS"] ?? "/etc/hosts"
let policyPath = env["FOCUSLOCK_POLICY"] ?? "/Library/Managed Preferences/com.google.Chrome.plist"
let dryRun = env["FOCUSLOCK_DRYRUN"] == "1"   // don't flush DNS / quit Chrome (for testing)
let tick: TimeInterval = Double(env["FOCUSLOCK_TICK"] ?? "") ?? 2
// Overrides for testing with another Chromium build and host copy, so a test can't touch real Chrome.
let chromeProcess = env["FOCUSLOCK_CHROME_PROC"] ?? "Google Chrome"
let hostProcess = env["FOCUSLOCK_HOST_PROC"] ?? "focuslock-host"
let chromeDataDir = env["FOCUSLOCK_CHROME_DATA"] ?? "/Library/Application Support/Google/Chrome" // matched as a path substring

func log(_ s: String) {
  let ts = ISO8601DateFormatter().string(from: Date())
  FileHandle.standardError.write("[\(ts)] \(s)\n".data(using: .utf8)!)
}

func readJSON(_ path: String) -> [String: Any]? {
  guard let d = FileManager.default.contents(atPath: path) else { return nil }
  return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
}

@discardableResult
func run(_ path: String, _ args: [String]) -> (Int32, String) {
  let p = Process()
  p.executableURL = URL(fileURLWithPath: path)
  p.arguments = args
  let out = Pipe()
  p.standardOutput = out
  p.standardError = FileHandle.nullDevice
  do { try p.run() } catch { return (-1, "") }
  let data = out.fileHandleForReading.readDataToEndOfFile()
  p.waitUntilExit()
  return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
}

func processRunning(_ name: String) -> Bool { run("/usr/bin/pgrep", ["-x", name]).0 == 0 }

// Whether Chrome has any profile loaded. When its last window closes, Chrome keeps running but
// unloads the profile, which stops the extension and closes the native host. That is not a
// violation. Chrome holds files open in a profile folder (History, Cookies, ...) only while that
// profile is loaded. Any profile counts, not just the extension's: a window in a profile without
// the extension should still trigger the block. Fails closed: if the files can't be read, returns true.
func chromeHasProfileOpen() -> Bool {
  let pids = run("/usr/bin/pgrep", ["-x", chromeProcess]).1.split(whereSeparator: \.isNewline).compactMap { Int32($0) }
  guard !pids.isEmpty else { return true }
  let marker = chromeDataDir + "/"
  for pid in pids {
    guard let paths = openFilePaths(pid), !paths.isEmpty else { return true }
    for path in paths {
      guard let r = path.range(of: marker) else { continue }
      let rest = path[r.upperBound...]
      guard let slash = rest.firstIndex(of: "/") else { continue } // a file at the top level, not in a profile
      let dir = rest[..<slash]
      if dir == "Default" || dir.hasPrefix("Profile ") || dir == "Guest Profile" { return true }
    }
  }
  return false
}

// Paths of the files a process has open, like lsof but without spawning it (lsof takes ~0.5s on Chrome).
func openFilePaths(_ pid: Int32) -> [String]? {
  let stride = MemoryLayout<proc_fdinfo>.stride
  let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
  guard needed > 0 else { return nil }
  var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 32) // room for fds opened meanwhile
  let got = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
  guard got > 0 else { return nil }
  var paths: [String] = []
  for fd in fds.prefix(Int(got) / stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
    var info = vnode_fdinfowithpath()
    let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
    guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, size) == size else { continue } // fd closed meanwhile
    paths.append(withUnsafeBytes(of: info.pvip.vip_path) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) })
  }
  return paths
}

// MARK: - Other browsers

struct AppProcess { let pid: Int32; let app: String }

// Main processes of apps in /Applications, /System or ~/Applications, by bundle name. Matching the
// install path (not just the name) leaves developer copies such as Playwright's Firefox alone.
// FOCUSLOCK_PS replaces the ps output with a file, for testing.
func runningApps(_ names: Set<String>) -> [AppProcess] {
  let listing: String
  if let f = env["FOCUSLOCK_PS"] { listing = (try? String(contentsOfFile: f, encoding: .utf8)) ?? "" }
  else { listing = run("/bin/ps", ["-axo", "pid=,comm="]).1 }
  var found: [AppProcess] = []
  for line in listing.split(separator: "\n") {
    let f = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
    guard f.count == 2, let pid = Int32(f[0]) else { continue }
    let path = f[1].trimmingCharacters(in: .whitespaces)
    let parts = path.components(separatedBy: "/Contents/MacOS/")
    guard parts.count == 2, parts[0].hasSuffix(".app") else { continue }
    let dir = (parts[0] as NSString).deletingLastPathComponent
    let app = ((parts[0] as NSString).lastPathComponent as NSString).deletingPathExtension
    let userApps = dir.hasPrefix("/Users/") && dir.hasSuffix("/Applications")
    if names.contains(app) && (dir == "/Applications" || userApps || dir.hasPrefix("/System/")) {
      found.append(AppProcess(pid: pid, app: app))
    }
  }
  return found
}

func quit(_ p: AppProcess, why: String) {
  log("\(dryRun ? "would quit" : "quitting") \(p.app): \(why)")
  if !dryRun { kill(p.pid, SIGTERM) }
}

// MARK: - Daemon

struct DaemonSettings {
  var graceSeconds: Double = 20
  var recoverySeconds: Double = 60
  var quitChrome = true
  var chromePolicy = true
  var safariGuard = true
  var quitBrowsers: Set<String> = [
    "Firefox", "Firefox Developer Edition", "Firefox Nightly", "Arc", "Dia", "Brave Browser",
    "Microsoft Edge", "Opera", "Opera GX", "Vivaldi", "Orion", "DuckDuckGo", "Zen", "Zen Browser",
    "Chromium", "Google Chrome Beta", "Google Chrome Dev", "Google Chrome Canary",
    "Safari Technology Preview", "Tor Browser", "LibreWolf", "Comet", "ChatGPT Atlas", "Helium",
  ]
  var domains: [String] = [
    "instagram.com", "www.instagram.com",
    "youtube.com", "www.youtube.com", "m.youtube.com",
    "x.com", "www.x.com", "twitter.com", "www.twitter.com", "mobile.twitter.com",
    "reddit.com", "www.reddit.com", "old.reddit.com", "new.reddit.com",
    "linkedin.com", "www.linkedin.com",
    "facebook.com", "www.facebook.com", "m.facebook.com", "web.facebook.com",
  ]

  static func load() -> DaemonSettings {
    var s = DaemonSettings()
    guard let d = readJSON(configPath)?["daemon"] as? [String: Any] else { return s }
    if let v = d["graceSeconds"] as? Double { s.graceSeconds = v }
    if let v = d["recoverySeconds"] as? Double { s.recoverySeconds = v }
    if let v = d["quitChromeOnViolation"] as? Bool { s.quitChrome = v }
    if let v = d["chromePolicy"] as? Bool { s.chromePolicy = v }
    if let v = d["safariGuard"] as? Bool { s.safariGuard = v }
    if let v = d["quitBrowsers"] as? [String] { s.quitBrowsers = Set(v) } // [] turns this off
    if let v = d["blockDomains"] as? [String], !v.isEmpty { s.domains = v }
    return s
  }
}

let beginMarker = "# >>> FocusLock block >>>"
let endMarker = "# <<< FocusLock block <<<"

func setHostsBlock(_ on: Bool, domains: [String]) {
  let current = (try? String(contentsOfFile: hostsPath, encoding: .utf8)) ?? ""
  var lines: [String] = []
  var inBlock = false
  for line in current.components(separatedBy: "\n") {
    if line == beginMarker { inBlock = true; continue }
    if line == endMarker { inBlock = false; continue }
    if !inBlock { lines.append(line) }
  }
  while let last = lines.last, last.isEmpty { lines.removeLast() }
  var next = lines.joined(separator: "\n") + "\n"
  if on {
    next += beginMarker + "\n"
    for d in domains { next += "0.0.0.0 \(d)\n::1 \(d)\n" }
    next += endMarker + "\n"
  }
  guard next != current else { return }
  do {
    try next.write(toFile: hostsPath, atomically: true, encoding: .utf8)
    log("hosts block \(on ? "ON" : "OFF")")
    if !dryRun {
      run("/usr/bin/dscacheutil", ["-flushcache"])
      run("/usr/bin/killall", ["-HUP", "mDNSResponder"])
    }
  } catch {
    log("failed to write hosts: \(error)")
  }
}

// Disable Incognito and Guest mode (extensions don't run there). Re-asserted because
// macOS may clean /Library/Managed Preferences on unmanaged Macs.
func assertChromePolicy() {
  let url = URL(fileURLWithPath: policyPath)
  var dict: [String: Any] = [:]
  if let d = try? Data(contentsOf: url),
     let p = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any] { dict = p }
  let want: [String: Any] = ["IncognitoModeAvailability": 1, "BrowserGuestModeEnabled": false]
  var changed = false
  // Compare as NSObjects: a plist bool reads back as NSNumber, whose description is "0", not "false".
  for (k, v) in want where !((dict[k] as? NSObject)?.isEqual(v) ?? false) { dict[k] = v; changed = true }
  guard changed else { return }
  do {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)
    try data.write(to: url, options: .atomic)
    log("wrote Chrome policy \(policyPath)")
  } catch { log("failed to write Chrome policy: \(error)") }
}

struct DaemonState: Codable {
  var armed = false          // becomes true the first time the extension is seen; no enforcement before that
  var blocked = false
  var blockedSince: Double? = nil
  var lastViolation: Double? = nil
  var updatedAt: Double = 0
  // Optional so a state.json from before the Safari helper still decodes. Like `armed`: no
  // Safari enforcement until the helper has been seen once.
  var safariArmed: Bool? = nil
}

func loadState() -> DaemonState {
  guard let d = FileManager.default.contents(atPath: statePath),
        let s = try? JSONDecoder().decode(DaemonState.self, from: d) else { return DaemonState() }
  return s
}

func saveState(_ s: DaemonState) {
  var s = s
  s.updatedAt = Date().timeIntervalSince1970
  if let d = try? JSONEncoder().encode(s) {
    FileManager.default.createFile(atPath: statePath, contents: d, attributes: [.posixPermissions: 0o644])
  }
}

func runDaemon() -> Never {
  var state = loadState()
  var chromeSince: Date? = nil
  var chromeIdle = false
  var hostSince: Date? = nil
  var hostGoneSince: Date? = nil
  var lastPolicy = Date.distantPast
  var safariSince: Date? = nil
  var helperGoneSince: Date? = nil
  log("daemon start root=\(rootDir) hosts=\(hostsPath) armed=\(state.armed) blocked=\(state.blocked) dryRun=\(dryRun)")

  while true {
    let cfg = DaemonSettings.load()
    let now = Date()
    let chromeRunning = processRunning(chromeProcess)
    let host = processRunning(hostProcess)
    // `chrome` means Chrome with a window (a loaded profile). Chrome left running with no window has
    // stopped the extension on purpose. lsof only runs when the host is missing, the only time it matters.
    let chrome = chromeRunning && (host || chromeHasProfileOpen())
    if chromeRunning && !chrome && !chromeIdle { chromeIdle = true; log("Chrome has no window open: extension stopped as expected, not enforcing") }
    else if chrome && chromeIdle { chromeIdle = false; log("Chrome window open again") }
    else if !chromeRunning { chromeIdle = false }
    chromeSince = chrome ? (chromeSince ?? now) : nil
    hostSince = host ? (hostSince ?? now) : nil
    hostGoneSince = host ? nil : (hostGoneSince ?? now)
    var dirty = false

    if host && !state.armed { state.armed = true; dirty = true; log("armed: extension seen") }

    // Grace counts from whichever is later: a Chrome window opening or the host disappearing
    // (covers Chrome launch, reopening a window, and extension reloads/updates).
    if state.armed && !state.blocked && chrome && !host,
       let cs = chromeSince, let gs = hostGoneSince, now.timeIntervalSince(max(cs, gs)) >= cfg.graceSeconds {
      state.blocked = true
      state.blockedSince = now.timeIntervalSince1970
      state.lastViolation = now.timeIntervalSince1970
      dirty = true
      log("VIOLATION: Chrome running without FocusLock extension for \(Int(now.timeIntervalSince(max(cs, gs))))s")
      setHostsBlock(true, domains: cfg.domains)
      if cfg.quitChrome && !dryRun {
        // Quit once so open connections/caches to blocked sites are dropped.
        run("/usr/bin/pkill", ["-TERM", "-x", chromeProcess])
        log("sent quit to Chrome")
      }
    } else if state.blocked, let hs = hostSince, now.timeIntervalSince(hs) >= cfg.recoverySeconds {
      state.blocked = false
      state.blockedSince = nil
      dirty = true
      log("recovered: extension back for \(Int(cfg.recoverySeconds))s")
    }

    let apps = runningApps(cfg.quitBrowsers.union(["Safari"]))
    if cfg.safariGuard {
      let helper = processRunning("focuslock-safari")
      let safari = apps.first { $0.app == "Safari" }
      safariSince = safari != nil ? (safariSince ?? now) : nil
      helperGoneSince = helper ? nil : (helperGoneSince ?? now)
      if helper && state.safariArmed != true { state.safariArmed = true; dirty = true; log("armed: Safari helper seen") }
      if state.safariArmed == true, let safari, let ss = safariSince, let gs = helperGoneSince,
         now.timeIntervalSince(max(ss, gs)) >= cfg.graceSeconds {
        quit(safari, why: "its FocusLock helper isn't running")
      }
    }
    for p in apps where p.app != "Safari" && cfg.quitBrowsers.contains(p.app) { quit(p, why: "browser without FocusLock") }

    setHostsBlock(state.blocked, domains: cfg.domains) // idempotent; re-asserts if edited by hand
    if cfg.chromePolicy && now.timeIntervalSince(lastPolicy) > 30 { assertChromePolicy(); lastPolicy = now }
    if dirty || now.timeIntervalSince1970 - state.updatedAt > 10 { saveState(state) }
    Thread.sleep(forTimeInterval: tick)
  }
}

// MARK: - Native messaging host

let outLock = NSLock()
func send(_ obj: [String: Any]) {
  guard let body = try? JSONSerialization.data(withJSONObject: obj) else { return }
  var len = UInt32(body.count)
  var data = Data(bytes: &len, count: 4)
  data.append(body)
  outLock.lock(); FileHandle.standardOutput.write(data); outLock.unlock()
}

func readExactly(_ n: Int) -> Data? {
  var buf = Data()
  while buf.count < n {
    let chunk = FileHandle.standardInput.readData(ofLength: n - buf.count)
    if chunk.isEmpty { return nil }
    buf.append(chunk)
  }
  return buf
}

func mtime(_ path: String) -> Date? {
  (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
}

func sendConfig() {
  var msg: [String: Any] = ["type": "config"]
  if let d = FileManager.default.contents(atPath: configPath) {
    if let c = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] { msg["config"] = c }
    else { msg["error"] = "config.json is not valid JSON" }
  } else { msg["error"] = "config.json not found" }
  if let s = readJSON(statePath) { msg["daemon"] = s }
  send(msg)
}

func runHost() -> Never {
  Thread.detachNewThread {
    while let lenData = readExactly(4) {
      let len = lenData.withUnsafeBytes { $0.load(as: UInt32.self) }
      guard len < 1_000_000, let body = readExactly(Int(len)) else { break }
      if let m = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any], m["type"] as? String == "ping" {
        sendConfig()
      }
    }
    exit(0) // Chrome closed the port (extension stopped)
  }
  sendConfig()
  var lastC = mtime(configPath), lastS = mtime(statePath)
  while true {
    Thread.sleep(forTimeInterval: 2)
    let c = mtime(configPath), s = mtime(statePath)
    if c != lastC || s != lastS { lastC = c; lastS = s; sendConfig() }
  }
}

// MARK: - Entry

let invoked = (CommandLine.arguments.first as NSString?)?.lastPathComponent ?? ""
let arg1 = CommandLine.arguments.dropFirst().first ?? ""
if invoked == "focuslock-host" || arg1 == "host" || arg1.hasPrefix("chrome-extension://") {
  runHost()
} else if arg1 == "daemon" {
  runDaemon()
} else {
  print("usage: focuslock daemon | focuslock host")
  exit(2)
}
