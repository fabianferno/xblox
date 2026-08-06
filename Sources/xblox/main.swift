import Foundation

let store = EventStore()
let haptics = ControllerHaptics()
let controller = ControllerManager(store: store, haptics: haptics)
let server = LocalServer(store: store, haptics: haptics)

server.setControllerManager(controller)
controller.start()
try server.start()

print("xblox is listening on http://127.0.0.1:8765")
print("Pair an Xbox controller. A approves and B rejects the newest pending request.")
RunLoop.main.run()
