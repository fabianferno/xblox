import CoreHaptics
import Foundation
import GameController

final class ControllerHaptics {
    private var engines: [ObjectIdentifier: CHHapticEngine] = [:]
    private let lock = NSLock()

    func play(_ type: EventType, on controller: GCController?) {
        guard let controller, let deviceHaptics = controller.haptics else { return }
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics,
              let engine = deviceHaptics.createEngine(withLocality: .all) else { return }

        let pulse: (intensity: Float, sharpness: Float, duration: TimeInterval, count: Int)
        switch type {
        case .approvalRequired: pulse = (1.0, 0.9, 0.10, 2)
        case .agentStarted: pulse = (0.35, 0.25, 0.06, 1)
        case .agentCompleted: pulse = (0.55, 0.55, 0.07, 3)
        case .agentFailed: pulse = (0.9, 0.15, 0.70, 1)
        }

        do {
            try engine.start()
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
            let player = try engine.makeAdvancedPlayer(with: pattern)
            try player.start(atTime: CHHapticTimeImmediate)
            lock.lock()
            engines[ObjectIdentifier(controller)] = engine
            lock.unlock()
        } catch {
            print("Haptics unavailable: \(error.localizedDescription)")
        }
    }
}

final class ControllerManager {
    private let store: EventStore
    private let haptics: ControllerHaptics
    private(set) var currentController: GCController?

    init(store: EventStore, haptics: ControllerHaptics) {
        self.store = store
        self.haptics = haptics
    }

    func start() {
        GCController.shouldMonitorBackgroundEvents = true
        NotificationCenter.default.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] notification in
            self?.attach(notification.object as? GCController)
        }
        NotificationCenter.default.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] notification in
            if let disconnected = notification.object as? GCController, disconnected == self?.currentController {
                self?.currentController = nil
                print("Controller disconnected")
            }
        }
        attach(GCController.current ?? GCController.controllers().first)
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
        print("\(decision.id): \(decision.value.rawValue)")
    }
}
