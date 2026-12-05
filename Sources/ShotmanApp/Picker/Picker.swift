import AppKit

@MainActor
enum Picker {
    static func pickArea(singleDisplay: Bool = false) async -> CGRect? {
        let session = OverlaySession(mode: .area, singleDisplay: singleDisplay)
        let result = await withCheckedContinuation { continuation in
            session.run(continuation)
        }
        switch result {
        case .area(let rect): return rect
        default: return nil
        }
    }

    static func pickWindow() async -> UInt32? {
        let session = OverlaySession(mode: .window)
        let result = await withCheckedContinuation { continuation in
            session.run(continuation)
        }
        switch result {
        case .window(let id): return id
        default: return nil
        }
    }
}
