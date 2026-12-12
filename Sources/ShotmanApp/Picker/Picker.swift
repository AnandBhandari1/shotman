import AppKit
import ShotmanCore

@MainActor
enum Picker {
    struct AreaPick {
        let rect: CGRect
        let frozenDisplays: [CGDirectDisplayID: Capture.FrozenDisplay]
    }

    static func pickArea(singleDisplay: Bool = false, freezeScreen: Bool = false) async -> AreaPick? {
        let frozen = freezeScreen ? await Capture.captureFrozenDisplays(showsCursor: false) : [:]
        let session = OverlaySession(mode: .area, singleDisplay: singleDisplay, frozenDisplays: frozen)
        let result = await withCheckedContinuation { continuation in
            session.run(continuation)
        }
        switch result {
        case .area(let rect):
            return AreaPick(rect: rect, frozenDisplays: frozen)
        default:
            return nil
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
