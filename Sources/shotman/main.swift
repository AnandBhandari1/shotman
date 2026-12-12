import CoreGraphics
import Darwin
import Foundation
import ShotmanCore

_ = CGMainDisplayID()

func emit(_ obj: [String: Any]) {
    let data = (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data("{}".utf8)
    print(String(decoding: data, as: UTF8.self))
}

func fail(_ code: String, _ msg: String, _ exitCode: Int32) -> Never {
    emit(["ok": false, "code": code, "error": msg])
    exit(exitCode)
}

func bad(_ msg: String) -> Never { fail("bad_argument", msg, 64) }

let targetUsage = "[--area x,y,w,h | --window <id> | --display <id>]"
let usages: [String: String] = [
    "shot": "shotman shot \(targetUsage) [--delay s] [--out file.png] [--overwrite]",
    "record": "shotman record \(targetUsage) [--duration s] [--fps 30|60] [--delay s] [--mic] [--system-audio] [--no-cursor] [--out file.mp4] [--overwrite]",
    "list-windows": "shotman list-windows",
    "list-displays": "shotman list-displays",
    "version": "shotman version",
    "help": "shotman help",
]
let commandOrder = ["shot", "record", "list-windows", "list-displays", "version", "help"]
let fullUsage = "shotman \(Output.version)\n" + commandOrder.map { "  " + usages[$0]! }.joined(separator: "\n")

let valueFlags: [String: Set<String>] = [
    "shot": ["area", "window", "display", "delay", "out"],
    "record": ["area", "window", "display", "delay", "out", "duration", "fps"],
]
let boolFlags: [String: Set<String>] = [
    "shot": ["overwrite"],
    "record": ["overwrite", "mic", "system-audio", "no-cursor"],
]

var args = Array(CommandLine.arguments.dropFirst())
guard let first = args.first else { print(fullUsage); exit(0) }
args.removeFirst()
let command: String = {
    switch first {
    case "--version": return "version"
    case "--help", "-h": return "help"
    default: return first
    }
}()
guard usages[command] != nil else { fail("unknown_command", "unknown command: \(first)", 64) }

if args.contains("--help") || args.contains("-h") {
    emit(["ok": true, "usage": command == "help" ? fullUsage : usages[command]!])
    exit(0)
}

var opts: [String: String] = [:]
var flags: Set<String> = []
var i = 0
while i < args.count {
    let a = args[i]
    guard a.hasPrefix("--") else { bad("unexpected argument: \(a)") }
    let key = String(a.dropFirst(2))
    if boolFlags[command, default: []].contains(key) {
        flags.insert(key)
        i += 1
    } else if valueFlags[command, default: []].contains(key) {
        guard i + 1 < args.count else { bad("missing value for --\(key)") }
        guard opts[key] == nil else { bad("--\(key) given more than once") }
        opts[key] = args[i + 1]
        i += 2
    } else {
        bad("unknown flag for \(command): \(a)")
    }
}

func number(_ key: String, _ s: String) -> Double {
    guard let v = Double(s.trimmingCharacters(in: .whitespaces)), v.isFinite else { bad("--\(key) needs a finite number") }
    return v
}

func parseTarget() -> CaptureTarget {
    let given = ["area", "window", "display"].filter { opts[$0] != nil }
    guard given.count <= 1 else { bad("use only one of --area, --window, --display") }
    if let s = opts["area"] {
        let parts = s.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4 else { bad("--area needs x,y,w,h") }
        let p = parts.map { number("area", $0) }
        guard p[2] >= 1, p[3] >= 1 else { bad("--area width and height must be at least 1") }
        return .area(CGRect(x: p[0], y: p[1], width: p[2], height: p[3]))
    }
    if let s = opts["window"] {
        guard let id = UInt32(s) else { bad("--window needs a window id") }
        return .window(id: id)
    }
    if let s = opts["display"] {
        guard let id = UInt32(s) else { bad("--display needs a display id") }
        return .fullScreen(displayID: id)
    }
    return .fullScreen()
}

func parseDelay() -> Double {
    guard let s = opts["delay"] else { return 0 }
    let d = number("delay", s)
    guard d >= 0, d <= 60 else { bad("--delay must be between 0 and 60") }
    return d
}

func parseOut() -> URL? {
    guard let s = opts["out"] else { return nil }
    guard !s.isEmpty else { bad("--out needs a file path") }
    let url = URL(fileURLWithPath: (s as NSString).expandingTildeInPath).standardizedFileURL
    var info = stat()
    if url.withUnsafeFileSystemRepresentation({ $0.map { lstat($0, &info) == 0 } ?? false }) {
        let kind = info.st_mode & S_IFMT
        if kind == S_IFDIR || kind == S_IFLNK {
            bad("--out cannot be a directory or symlink: \(url.path)")
        }
        if !flags.contains("overwrite") {
            fail("file_exists", "file already exists: \(url.path) (use --overwrite)", 64)
        }
    }
    return url
}

func stagingURL(_ url: URL?) -> URL? {
    guard let url, flags.contains("overwrite") else { return url }
    let name = "\(url.deletingPathExtension().lastPathComponent)-new-\(UUID().uuidString.prefix(8)).mp4"
    return url.deletingLastPathComponent().appendingPathComponent(name)
}

func replaceOut(_ url: URL, with staged: URL) throws {
    guard url != staged else { return }
    let renamed = staged.withUnsafeFileSystemRepresentation { src in
        url.withUnsafeFileSystemRepresentation { dst in
            guard let src, let dst else { return false }
            return Darwin.rename(src, dst) == 0
        }
    }
    guard renamed else { throw ShotmanError.writeFailed("new recording is saved at \(staged.path)") }
}

func denied() -> Never {
    fail("screen_permission_denied",
         "Allow your terminal in System Settings > Privacy & Security > Screen & System Audio Recording", 2)
}

func handle(_ error: Error) -> Never {
    if let e = error as? ShotmanError { fail(e.code, e.description, e.exitCode) }
    if Permission.isScreenDenied(error) { denied() }
    fail("internal", "\(error)", 1)
}

func sleepSeconds(_ s: Double) async {
    guard s > 0 else { return }
    try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000))
}

var shotTarget: CaptureTarget = .fullScreen()
var delay = 0.0
var out: URL?
var fps = 30
var duration: Double?

if command == "shot" || command == "record" {
    shotTarget = parseTarget()
    delay = parseDelay()
    if command == "record" {
        if let s = opts["fps"] {
            guard s == "30" || s == "60" else { bad("--fps must be 30 or 60") }
            fps = Int(s)!
        }
        if let s = opts["duration"] {
            let d = number("duration", s)
            guard d > 0, d <= 86400 else { bad("--duration must be more than 0 and at most 86400") }
            duration = d
        }
    }
    out = parseOut()
}

if ["shot", "record", "list-windows", "list-displays"].contains(command),
   !Permission.hasScreenAccess, !(await Permission.checkScreenCaptureKit()) {
    _ = Permission.requestScreenAccess()
    denied()
}

@MainActor func runRecord() async throws {
    signal(SIGINT, SIG_IGN)
    signal(SIGTERM, SIG_IGN)
    let (stream, cont) = AsyncStream<Void>.makeStream()
    let sources = [SIGINT, SIGTERM].map { sig -> DispatchSourceSignal in
        let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        src.setEventHandler { cont.yield() }
        src.resume()
        return src
    }
    await sleepSeconds(delay)
    let staged = stagingURL(out)
    let recorder = Recorder(options: RecordOptions(target: shotTarget, fps: fps, mic: flags.contains("mic"),
                                                   systemAudio: flags.contains("system-audio"),
                                                   showsCursor: !flags.contains("no-cursor"), output: staged))
    try await recorder.start()
    let started = Date()
    if let d = duration {
        Task {
            await sleepSeconds(d)
            cont.yield()
        }
    }
    for await _ in stream { break }
    sources.forEach { $0.cancel() }
    var url = try await recorder.stop()
    if let out, let staged {
        try replaceOut(out, with: staged)
        url = out
    }
    emit(["ok": true, "path": url.path, "duration": (Date().timeIntervalSince(started) * 10).rounded() / 10])
}

do {
    switch command {
    case "version":
        emit(["ok": true, "version": Output.version])
    case "help":
        print(fullUsage)
    case "list-windows":
        let data = try JSONEncoder().encode(try await Capture.listWindows())
        emit(["ok": true, "windows": try JSONSerialization.jsonObject(with: data)])
    case "list-displays":
        let data = try JSONEncoder().encode(try await Capture.listDisplays())
        emit(["ok": true, "displays": try JSONSerialization.jsonObject(with: data)])
    case "shot":
        await sleepSeconds(delay)
        let url = try await Capture.screenshot(shotTarget, to: out, overwrite: flags.contains("overwrite"))
        emit(["ok": true, "path": url.path])
    case "record":
        try await runRecord()
    default:
        fail("unknown_command", "unknown command: \(command)", 64)
    }
} catch {
    handle(error)
}
