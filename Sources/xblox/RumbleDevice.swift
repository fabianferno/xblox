import Foundation
import IOKit
import IOKit.hid

/// Drives an Xbox controller's rumble motors by writing HID output reports
/// directly, bypassing CoreHaptics.
///
/// CoreHaptics accepts patterns for an Xbox pad and reports success without
/// moving any motor, so this is the only working haptic path on this hardware.
/// It requires the controller to be connected over **Bluetooth**: on USB macOS
/// exposes a vendor-wrapped GIP interface whose only output reports (1 and 5)
/// drive nothing, while over Bluetooth the pad presents a standard PID
/// interface with a real rumble report.
///
/// Report 3 payload, confirmed against hardware:
///
///     [mask, leftHandle, rightHandle, leftTrigger, rightTrigger,
///      duration, startDelay, loopCount]
///
/// Magnitudes are 0...100. `mask` is a 4-bit actuator-enable field; we always
/// enable everything (0x0F) and select motors by magnitude instead, which is
/// simpler and was verified to work selectively.
final class RumbleDevice {
    /// How a controller accepts rumble. Which one is available depends on the
    /// transport, and on whether the XbloxGamepad driver is installed.
    private enum RumbleProtocol {
        /// Bluetooth: standard PID report 3, 8 payload bytes.
        /// [mask, leftHandle, rightHandle, leftTrigger, rightTrigger,
        ///  duration, startDelay, loopCount]
        case bluetoothPID
        /// USB via the XbloxGamepad driver: GIP rumble frame as report 9,
        /// 12 payload bytes. Apple's own driver does not expose this.
        case gipUSB

        var reportID: Int { self == .bluetoothPID ? 3 : 9 }
        var payloadLength: Int { self == .bluetoothPID ? 8 : 12 }

        var silence: [UInt8] {
            switch self {
            case .bluetoothPID: return [0x0F, 0, 0, 0, 0, 0, 0, 0]
            case .gipUSB: return [0x00, 0x00, 0x09, 0x00, 0x0F, 0, 0, 0, 0, 0, 0, 0]
            }
        }

        func payload(handle: UInt8, trigger: UInt8, ticks: UInt8) -> [UInt8] {
            switch self {
            case .bluetoothPID:
                return [0x0F, handle, handle, trigger, trigger, ticks, 0, 0]
            case .gipUSB:
                // GIP frame minus its leading command byte, which is the report ID.
                return [0x00, 0x00, 0x09, 0x00, 0x0F, trigger, trigger, handle, handle, ticks, 0, 0]
            }
        }
    }

    private static let vendorMicrosoft = 0x045E
    private static let maxMagnitude: Float = 100

    private let queue = DispatchQueue(label: "com.fabianferno.xblox.rumble")
    private let manager: IOHIDManager
    private var device: IOHIDDevice?
    private var proto: RumbleProtocol = .bluetoothPID
    private var stopWorkItem: DispatchWorkItem?

    private let lock = NSLock()
    private var status = "Not attempted"

    var lastStatus: String {
        lock.lock(); defer { lock.unlock() }
        return status
    }

    var isAvailable: Bool {
        lock.lock(); defer { lock.unlock() }
        return device != nil
    }

    init() {
        manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, nil)
        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    /// Locates a controller that actually accepts the rumble report. Probing
    /// with a silent write is more reliable than matching product IDs, since
    /// the same pad reports different IDs per transport.
    @discardableResult
    func connect() -> Bool {
        guard let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else {
            setStatus("No HID devices visible")
            return false
        }
        let candidates = devices.filter {
            (IOHIDDeviceGetProperty($0, kIOHIDVendorIDKey as CFString) as? Int) == Self.vendorMicrosoft
        }
        guard !candidates.isEmpty else {
            setStatus("No Microsoft controller on HID")
            return false
        }

        // Probe each protocol with a silent write; whichever the device
        // accepts is the one it speaks.
        for candidate in candidates {
            guard IOHIDDeviceOpen(candidate, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else { continue }
            for candidateProtocol in [RumbleProtocol.bluetoothPID, .gipUSB] {
                guard write(candidateProtocol.silence, to: candidate, using: candidateProtocol) == kIOReturnSuccess else { continue }
                lock.lock()
                device = candidate
                proto = candidateProtocol
                lock.unlock()
                let transport = IOHIDDeviceGetProperty(candidate, kIOHIDTransportKey as CFString) as? String ?? "unknown"
                let via = candidateProtocol == .bluetoothPID ? "PID report 3" : "GIP report 9"
                setStatus("Rumble ready over \(transport) via \(via)")
                return true
            }
        }

        lock.lock()
        device = nil
        lock.unlock()
        // Every Microsoft pad we can see refused the rumble report. On USB this
        // is expected; the pad has to be on Bluetooth.
        let transports = candidates.compactMap { IOHIDDeviceGetProperty($0, kIOHIDTransportKey as CFString) as? String }
        setStatus("Controller found on \(transports.joined(separator: ", ")) but it has no rumble report — connect it over Bluetooth, or install the XbloxGamepad driver for USB")
        return false
    }

    private func write(_ payload: [UInt8], to target: IOHIDDevice, using candidateProtocol: RumbleProtocol) -> IOReturn {
        guard payload.count == candidateProtocol.payloadLength else { return kIOReturnBadArgument }
        var bytes: [UInt8] = [UInt8(candidateProtocol.reportID)] + payload
        return IOHIDDeviceSetReport(target, kIOHIDReportTypeOutput, CFIndex(candidateProtocol.reportID), &bytes, bytes.count)
    }

    /// Runs the motors at `intensity` (0...1) for `duration` seconds.
    /// `triggerIntensity` drives the trigger actuators, which are much subtler.
    func rumble(intensity: Float, triggerIntensity: Float = 0, duration: TimeInterval) {
        queue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            var target = self.device
            var activeProtocol = self.proto
            self.lock.unlock()

            if target == nil {
                guard self.connect() else { return }
                self.lock.lock()
                target = self.device
                activeProtocol = self.proto
                self.lock.unlock()
            }
            guard let target else { return }

            let handle = UInt8(max(0, min(1, intensity)) * Self.maxMagnitude)
            let trigger = UInt8(max(0, min(1, triggerIntensity)) * Self.maxMagnitude)
            // Duration is in 10ms units. Setting it alongside an explicit stop
            // means the motors cut out even if our stop never lands.
            let ticks = UInt8(min(255, max(1, duration * 100)))
            let payload = activeProtocol.payload(handle: handle, trigger: trigger, ticks: ticks)

            let result = self.write(payload, to: target, using: activeProtocol)
            guard result == kIOReturnSuccess else {
                // The pad probably went away; drop it so the next call rescans.
                self.lock.lock()
                self.device = nil
                self.lock.unlock()
                self.setStatus(String(format: "Rumble write failed 0x%08X", result))
                return
            }

            self.stopWorkItem?.cancel()
            let stop = DispatchWorkItem { [weak self] in
                guard let self else { return }
                _ = self.write(activeProtocol.silence, to: target, using: activeProtocol)
            }
            self.stopWorkItem = stop
            self.queue.asyncAfter(deadline: .now() + duration, execute: stop)
        }
    }

    /// Plays `count` pulses of `duration` seconds separated by `gap` seconds.
    func pulse(intensity: Float, triggerIntensity: Float = 0, duration: TimeInterval, gap: TimeInterval, count: Int) {
        for index in 0..<max(1, count) {
            let delay = Double(index) * (duration + gap)
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.rumble(intensity: intensity, triggerIntensity: triggerIntensity, duration: duration)
            }
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.stopWorkItem?.cancel()
            self.lock.lock()
            let target = self.device
            let activeProtocol = self.proto
            self.lock.unlock()
            if let target { _ = self.write(activeProtocol.silence, to: target, using: activeProtocol) }
        }
    }

    private func setStatus(_ value: String) {
        lock.lock()
        status = value
        lock.unlock()
        fputs("xblox rumble: \(value)\n", stderr)
    }
}
