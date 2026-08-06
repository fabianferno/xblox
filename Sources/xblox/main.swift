import AppKit
import Foundation

// CoreHaptics communicates through macOS app services. This remains UI-less,
// but registering as an accessory application gives those services a host.
let application = NSApplication.shared
application.setActivationPolicy(.accessory)

let store = EventStore()
let haptics = ControllerHaptics()
let controller = ControllerManager(store: store, haptics: haptics)
let server = LocalServer(store: store, haptics: haptics)

server.setControllerManager(controller)
controller.start()
// Bind the rumble device up front so /health reports the truth before the
// first event rather than after it.
haptics.rumble.connect()
try server.start()

// The listener prints its own "listening" line once the port is actually
// bound, so nothing here should claim success before that happens.
RunLoop.main.run()
