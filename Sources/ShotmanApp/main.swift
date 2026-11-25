import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let controller = MainActor.assumeIsolated { AppController() }
MainActor.assumeIsolated { controller.start() }
app.run()
