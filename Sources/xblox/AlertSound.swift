import AppKit
import Foundation

/// Audible fallback for when the controller cannot buzz.
///
/// Xbox controllers expose no rumble path over USB — not through HID, where
/// Apple's driver publishes only the acknowledge and power reports, and not
/// through USB, where its DriverKit extension holds the data interface
/// exclusively. Chrome's Gamepad API fails identically, so this is a platform
/// limit rather than something xblox can code around.
///
/// Rather than let a USB session go silently unalerted, each event type gets a
/// distinct macOS system sound. Set `XBLOX_SOUND=0` to disable.
final class AlertSound {
    private let enabled: Bool
    private let lock = NSLock()
    private var lastPlayed = "Not attempted"

    init() {
        let setting = ProcessInfo.processInfo.environment["XBLOX_SOUND"]?.lowercased()
        enabled = !(setting == "0" || setting == "false" || setting == "no")
    }

    var isEnabled: Bool { enabled }

    var lastStatus: String {
        lock.lock(); defer { lock.unlock() }
        return enabled ? lastPlayed : "Disabled by XBLOX_SOUND"
    }

    /// Distinct, deliberately recognisable sounds so an event can be
    /// identified without looking at the screen.
    private func soundName(for type: EventType) -> String {
        switch type {
        case .approvalRequired: return "Submarine"
        case .agentStarted: return "Pop"
        case .agentCompleted: return "Glass"
        case .agentFailed: return "Basso"
        }
    }

    func play(_ type: EventType) {
        guard enabled else { return }
        let name = soundName(for: type)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard let sound = NSSound(named: NSSound.Name(name)) else {
                self.setStatus("System sound '\(name)' unavailable")
                return
            }
            sound.stop()
            sound.play()
            self.setStatus("Played '\(name)' for \(type.rawValue)")
        }
    }

    private func setStatus(_ value: String) {
        lock.lock()
        lastPlayed = value
        lock.unlock()
        fputs("xblox sound: \(value)\n", stderr)
    }
}
