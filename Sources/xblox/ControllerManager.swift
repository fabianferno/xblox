import CoreHaptics
import Foundation
import GameController

final class ControllerHaptics {
    private var engines: [ObjectIdentifier: CHHapticEngine] = [:]
    private var activePlayers: [CHHapticPatternPlayer] = []
    let rumble = RumbleDevice()
    let sound = AlertSound()

    /// Which channel the user will actually be alerted through right now.
    var alertChannel: String {
        if rumble.isAvailable { return "rumble" }
        return sound.isEnabled ? "sound" : "none"
    }
    private var approvalTimer: Timer?
    private var repeatingApprovalID: String?
    private var status = "Not attempted"
    private let lock = NSLock()

    var lastStatus: String {
        lock.lock(); defer { lock.unlock() }
        return status
    }

    func play(_ type: EventType, on controller: GCController?) {
        playOnce(type, on: controller)
    }

    /// A deliberately long, full-strength, low-sharpness buzz. Rumble motors
    /// need time to spin up, so this is the pattern to trust when checking
    /// whether a controller can produce a felt haptic at all.
    func playDiagnosticBuzz(on controller: GCController?, locality requested: GCHapticsLocality? = nil) {
        if requested == nil, rumble.isAvailable || rumble.connect() {
            rumble.rumble(intensity: 1.0, triggerIntensity: 1.0, duration: 2.0)
            setStatus("Playing diagnostic buzz via HID rumble")
            return
        }
        playPulse(intensity: 1.0, sharpness: 0.0, duration: 2.0, count: 1, label: "diagnostic buzz", on: controller, requestedLocality: requested)
    }

    func startRepeatingApproval(id: String, on controller: GCController?) {
        stopRepeatingApproval()
        repeatingApprovalID = id
        playOnce(.approvalRequired, on: controller)
        approvalTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self, weak controller] _ in
            self?.playOnce(.approvalRequired, on: controller)
        }
        print("Approval haptics repeating every 3 seconds for \(id)")
    }

    func stopRepeatingApproval(id: String? = nil) {
        guard id == nil || id == repeatingApprovalID else { return }
        approvalTimer?.invalidate()
        approvalTimer = nil
        repeatingApprovalID = nil
        // Cut the motors immediately rather than letting the last pulse run on.
        rumble.stop()
    }

    private func playOnce(_ type: EventType, on controller: GCController?) {
        // Rumble motors need spin-up time, so every pattern uses durations long
        // enough to be felt.
        let pulse: (intensity: Float, sharpness: Float, duration: TimeInterval, gap: TimeInterval, count: Int)
        switch type {
        case .approvalRequired: pulse = (1.0, 0.2, 0.35, 0.15, 2)
        case .agentStarted: pulse = (0.5, 0.3, 0.25, 0.10, 1)
        case .agentCompleted: pulse = (0.7, 0.3, 0.22, 0.12, 3)
        case .agentFailed: pulse = (1.0, 0.0, 0.90, 0.10, 1)
        }

        // Direct HID rumble is the only path that moves an Xbox pad's motors,
        // and it exists only over Bluetooth.
        if rumble.isAvailable || rumble.connect() {
            rumble.pulse(intensity: pulse.intensity, duration: pulse.duration, gap: pulse.gap, count: pulse.count)
            setStatus("Playing \(type.rawValue) via HID rumble")
            return
        }

        // No rumble path. CoreHaptics still works for controllers it supports
        // (DualSense, DualShock 4), so try it, but it silently does nothing on
        // an Xbox pad — so also alert audibly rather than leave the user with
        // no signal at all.
        playPulse(intensity: pulse.intensity, sharpness: pulse.sharpness, duration: pulse.duration, count: pulse.count, label: type.rawValue, on: controller)
        sound.play(type)
    }

    private func playPulse(intensity: Float, sharpness: Float, duration: TimeInterval, count: Int, label: String, on controller: GCController?, requestedLocality: GCHapticsLocality? = nil) {
        guard let controller else {
            setStatus("No controller connected")
            return
        }
        guard let deviceHaptics = controller.haptics else {
            setStatus("Controller does not expose haptics to macOS")
            return
        }
        let locality: GCHapticsLocality = requestedLocality
            ?? (deviceHaptics.supportedLocalities.contains(.all) ? .all : .default)
        guard let engine = engine(for: controller, haptics: deviceHaptics, locality: locality) else { return }

        let pulse = (intensity: intensity, sharpness: sharpness, duration: duration, count: count)

        do {
            let events = (0..<pulse.count).map { index in
                CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: pulse.intensity),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: pulse.sharpness)
                    ],
                    relativeTime: TimeInterval(index) * (pulse.duration + 0.10),
                    duration: pulse.duration
                )
            }
            let pattern = try CHHapticPattern(events: events, parameters: [])
            // Controller haptic engines reject makeAdvancedPlayer over XPC
            // (NSXPCConnectionInvalid). The plain player is the supported path.
            let player = try engine.makePlayer(with: pattern)
            try player.start(atTime: CHHapticTimeImmediate)
            // Hold the player until the pattern has finished so it is not
            // torn down mid-playback.
            let span = Double(pulse.count) * (pulse.duration + 0.10) + 0.25
            lock.lock()
            activePlayers.append(player)
            lock.unlock()
            DispatchQueue.main.asyncAfter(deadline: .now() + span) { [weak self] in
                guard let self else { return }
                self.lock.lock()
                self.activePlayers.removeAll { $0 === player }
                self.lock.unlock()
            }
            setStatus("Playing \(label) at \(locality.rawValue)")
        } catch {
            discardEngine(for: controller)
            setStatus("Haptic playback failed: \(describe(error))")
        }
    }

    /// Reuses one started engine per controller. Creating an engine per pulse
    /// churns the XPC service and drops pulses under repeat.
    private func engine(for controller: GCController, haptics deviceHaptics: GCDeviceHaptics, locality: GCHapticsLocality) -> CHHapticEngine? {
        let key = ObjectIdentifier(controller)
        lock.lock()
        let cached = engines[key]
        lock.unlock()
        if let cached { return cached }

        guard let engine = deviceHaptics.createEngine(withLocality: locality) else {
            setStatus("Unable to create a controller haptic engine")
            return nil
        }
        engine.playsHapticsOnly = true
        engine.isAutoShutdownEnabled = false
        // If the engine stops or resets, drop it so the next pulse rebuilds one.
        engine.stoppedHandler = { [weak self, weak controller] reason in
            guard let self, let controller else { return }
            self.setStatus("Haptic engine stopped (reason \(reason.rawValue))")
            self.discardEngine(for: controller)
        }
        engine.resetHandler = { [weak self, weak controller] in
            guard let self, let controller else { return }
            self.setStatus("Haptic engine reset")
            self.discardEngine(for: controller)
        }
        do {
            try engine.start()
        } catch {
            setStatus("Haptic engine failed to start: \(describe(error))")
            return nil
        }
        lock.lock()
        engines[key] = engine
        lock.unlock()
        return engine
    }

    private func discardEngine(for controller: GCController) {
        lock.lock()
        engines.removeValue(forKey: ObjectIdentifier(controller))
        lock.unlock()
    }

    private func describe(_ error: Error) -> String {
        let nsError = error as NSError
        return "\(nsError.domain) code=\(nsError.code) \(nsError.localizedDescription)"
    }

    private func setStatus(_ value: String) {
        lock.lock()
        status = value
        lock.unlock()
        fputs("xblox haptics: \(value)\n", stderr)
    }
}

final class ControllerManager {
    private let store: EventStore
    private let haptics: ControllerHaptics
    private(set) var currentController: GCController?
    private var lastButton: [ObjectIdentifier: String] = [:]

    init(store: EventStore, haptics: ControllerHaptics) {
        self.store = store
        self.haptics = haptics
    }

    func start() {
        GCController.shouldMonitorBackgroundEvents = true
        NotificationCenter.default.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] notification in
            guard let self, let connected = notification.object as? GCController else { return }
            self.observeInput(on: connected)
            self.attach(self.preferredController())
        }
        NotificationCenter.default.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] notification in
            if let disconnected = notification.object as? GCController, disconnected == self?.currentController {
                self?.currentController = nil
                print("Controller disconnected")
            }
        }
        GCController.controllers().forEach(observeInput)
        attach(preferredController())
    }

    /// Several HID devices can present as controllers (including virtual pads
    /// with no motors). Prefer one that is a real extended gamepad reporting
    /// haptics over whatever happens to be first.
    private func preferredController() -> GCController? {
        let candidates = GCController.controllers()
        return candidates.first { $0.extendedGamepad != nil && $0.haptics != nil }
            ?? candidates.first { $0.extendedGamepad != nil }
            ?? GCController.current
            ?? candidates.first
    }

    /// Records button activity on every candidate so diagnostics can show which
    /// physical device the user's presses actually reach.
    private func observeInput(on controller: GCController) {
        controller.extendedGamepad?.valueChangedHandler = { [weak self, weak controller] _, element in
            guard let self, let controller else { return }
            let name = element.localizedName ?? element.aliases.first ?? "unknown"
            self.lastButton[ObjectIdentifier(controller)] = name
            fputs("xblox input: \(controller.vendorName ?? "Unknown") -> \(name)\n", stderr)
        }
    }

    /// Every controller GameController currently sees, so we can tell a real
    /// device from a virtual one and confirm which is bound.
    func diagnostics() -> [ControllerDiagnostic] {
        GCController.controllers().map { candidate in
            ControllerDiagnostic(
                vendorName: candidate.vendorName,
                productCategory: candidate.productCategory,
                isBound: candidate === currentController,
                isExtendedGamepad: candidate.extendedGamepad != nil,
                reportsHaptics: candidate.haptics != nil,
                localities: candidate.haptics?.supportedLocalities.map(\.rawValue).sorted() ?? [],
                batteryLevel: candidate.battery?.batteryLevel,
                lastButtonPressed: lastButton[ObjectIdentifier(candidate)]
            )
        }
    }

    func hapticsCapability() -> (reported: Bool, localities: [String]) {
        guard let haptics = currentController?.haptics else { return (false, []) }
        return (true, haptics.supportedLocalities.map(\.rawValue).sorted())
    }

    private func attach(_ controller: GCController?) {
        guard let controller else {
            print("No controller connected")
            return
        }
        currentController = controller
        print("Controller connected: \(controller.vendorName ?? "Unknown controller")")
        controller.extendedGamepad?.buttonA.pressedChangedHandler = { [weak self] _, _, pressed in
            if pressed { self?.record(.approved) }
        }
        controller.extendedGamepad?.buttonB.pressedChangedHandler = { [weak self] _, _, pressed in
            if pressed { self?.record(.rejected) }
        }
    }

    private func record(_ value: DecisionValue) {
        guard let id = store.newestPendingID() else {
            print("No pending approval")
            return
        }
        let decision = store.decide(id: id, value: value, source: "xbox-controller")
        haptics.stopRepeatingApproval(id: id)
        print("\(decision.id): \(decision.value.rawValue)")
    }
}
