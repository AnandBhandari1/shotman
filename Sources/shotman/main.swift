import Foundation
import ShotmanCore

func emit(_ obj: [String: Any]) {
    let data = (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data("{}".utf8)
    print(String(decoding: data, as: UTF8.self))
}

func fail(_ msg: String) -> Never {
    emit(["ok": false, "error": msg])
    exit(1)
}

let usage = """
shotman \(Output.version)
  shotman shot [--area x,y,w,h | --window <id> | --display <id>] [--out file.png]
  shotman record [--area x,y,w,h | --window <id> | --display <id>] [--duration s] [--fps 30|60] [--mic] [--system-audio] [--out file.mp4]
  shotman list-windows
  shotman version
"""

var args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else { print(usage); exit(0) }
args.removeFirst()

var opts: [String: String] = [:]
var flags: Set<String> = []
var i = 0
while i < args.count {
    let a = args[i]
    guard a.hasPrefix("--") else { fail("unexpected argument: \(a)") }
    let key = String(a.dropFirst(2))
    if ["mic", "system-audio", "help"].contains(key) {
        flags.insert(key)
        i += 1
    } else {
        guard i + 1 < args.count else { fail("missing value for --\(key)") }
        opts[key] = args[i + 1]
        i += 2
    }
}

func target() -> CaptureTarget {
    if let s = opts["area"] {
        let p = s.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard p.count == 4 else { fail("--area needs x,y,w,h") }
        return .area(CGRect(x: p[0], y: p[1], width: p[2], height: p[3]))
    }
    if let s = opts["window"] {
        guard let id = UInt32(s) else { fail("--window needs a number") }
        return .window(id: id)
    }
    if let s = opts["display"] {
        guard let id = UInt32(s) else { fail("--display needs a number") }
        return .fullScreen(displayID: id)
    }
    return .fullScreen()
}

func outURL() -> URL? {
    opts["out"].map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
}

func denied() -> Never {
    emit(["ok": false, "code": "screen_permission_denied",
          "error": "Allow your terminal in System Settings > Privacy & Security > Screen & System Audio Recording"])
    exit(2)
}

if ["shot", "record", "list-windows"].contains(command), !Permission.hasScreenAccess {
    Permission.requestScreenAccess()
    denied()
}

do {
    switch command {
    case "version", "--version":
        emit(["ok": true, "version": Output.version])
    case "help", "--help", "-h":
        print(usage)
    case "list-windows":
        let windows = try await Capture.listWindows()
        let data = try JSONEncoder().encode(windows)
        let list = try JSONSerialization.jsonObject(with: data)
        emit(["ok": true, "windows": list])
    case "shot":
        let url = try await Capture.screenshot(target(), to: outURL())
        emit(["ok": true, "path": url.path])
    case "record":
        let fps = Int(opts["fps"] ?? "30") ?? 30
        guard fps == 30 || fps == 60 else { fail("--fps must be 30 or 60") }
        let duration = opts["duration"].map { Double($0) ?? -1 }
        if let d = duration, d <= 0 { fail("--duration must be a positive number") }
        let recorder = Recorder(options: RecordOptions(target: target(), fps: fps, mic: flags.contains("mic"),
                                                       systemAudio: flags.contains("system-audio"), output: outURL()))
        try await recorder.start()
        let started = Date()
        if let d = duration {
            try await Task.sleep(nanoseconds: UInt64(d * 1_000_000_000))
        } else {
            signal(SIGINT, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                src.setEventHandler { src.cancel(); c.resume() }
                src.resume()
            }
        }
        let url = try await recorder.stop()
        emit(["ok": true, "path": url.path, "duration": (Date().timeIntervalSince(started) * 10).rounded() / 10])
    default:
        fail("unknown command: \(command)")
    }
} catch {
    if Permission.isScreenDenied(error) { denied() }
    fail("\(error)")
}
