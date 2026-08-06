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
    private static let vendorMicrosoft = 0x045E
    private static let rumbleReportID = 3
    private static let payloadLength = 8
    private static let maxMagnitude: Float = 100

    private let queue = DispatchQueue(label: "com.fabianferno.xblox.rumble")
    private let manager: IOHIDManager
    private var device: IOHIDDevice?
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

        for candidate in candidates {
            guard IOHIDDeviceOpen(candidate, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else { continue }
            guard write(silence, to: candidate) == kIOReturnSuccess else { continue }
            lock.lock()
            device = candidate
            lock.unlock()
            let transport = IOHIDDeviceGetProperty(candidate, kIOHIDTransportKey as CFString) as? String ?? "unknown"
            setStatus("Rumble ready over \(transport)")
            return true
        }

        lock.lock()
        device = nil
        lock.unlock()
        // Every Microsoft pad we can see refused the rumble report. On USB this
        // is expected; the pad has to be on Bluetooth.
        let transports = candidates.compactMap { IOHIDDeviceGetProperty($0, kIOHIDTransportKey as CFString) as? String }
        setStatus("Controller found on \(transports.joined(separator: ", ")) but it has no rumble report — connect it over Bluetooth")
        return false
    }

    private var silence: [UInt8] { [0x0F, 0, 0, 0, 0, 0, 0, 0] }

    private func write(_ payload: [UInt8], to target: IOHIDDevice) -> IOReturn {
        var bytes: [UInt8] = [UInt8(Self.rumbleReportID)] + payload
        precondition(bytes.count == Self.payloadLength + 1)
        return IOHIDDeviceSetReport(target, kIOHIDReportTypeOutput, CFIndex(Self.rumbleReportID), &bytes, bytes.count)
    }

    /// Runs the motors at `intensity` (0...1) for `duration` seconds.
    /// `triggerIntensity` drives the trigger actuators, which are much subtler.
    func rumble(intensity: Float, triggerIntensity: Float = 0, duration: TimeInterval) {
        queue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            var target = self.device
            self.lock.unlock()

            if target == nil {
                guard self.connect() else { return }
                self.lock.lock()
                target = self.device
                self.lock.unlock()
            }
            guard let target else { return }

            let handle = UInt8(max(0, min(1, intensity)) * Self.maxMagnitude)
            let trigger = UInt8(max(0, min(1, triggerIntensity)) * Self.maxMagnitude)
            // Duration is in 10ms units. Setting it alongside an explicit stop
            // means the motors cut out even if our stop never lands.
            let ticks = UInt8(min(255, max(1, duration * 100)))
            let payload: [UInt8] = [0x0F, handle, handle, trigger, trigger, ticks, 0, 0]

            let result = self.write(payload, to: target)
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
                _ = self.write(self.silence, to: target)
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
            self.lock.unlock()
            if let target { _ = self.write(self.silence, to: target) }
        }
    }

    private func setStatus(_ value: String) {
        lock.lock()
        status = value
        lock.unlock()
        fputs("xblox rumble: \(value)\n", stderr)
    }
}
