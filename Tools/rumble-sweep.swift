import Foundation
import IOKit
import IOKit.hid

// Probe the Xbox controller's HID output channels for one that drives a motor.
//
// The device accepts exactly two output reports:
//   id=1, 12 payload bytes
//   id=5,  4 payload bytes
// IOKit validates length but not content, so every correctly sized write
// returns SUCCESS. Only a human can tell which payload actually vibrates.
//
// Usage: rumble-sweep [report5|report1|off] [seize]
//
// "seize" opens the device exclusively, taking it from the system driver. If
// macOS's own driver is swallowing our output reports, that is what changes it.

let mode = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "report5"
let shouldSeize = CommandLine.arguments.contains("seize")

let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
IOHIDManagerSetDeviceMatching(manager, nil)
IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
guard let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>,
      let device = devices.first(where: { (IOHIDDeviceGetProperty($0, kIOHIDVendorIDKey as CFString) as? Int) == 0x045E })
else { print("No Xbox controller found on HID. Is it plugged in?"); exit(1) }
let openOptions = IOOptionBits(shouldSeize ? kIOHIDOptionsTypeSeizeDevice : kIOHIDOptionsTypeNone)
let openResult = IOHIDDeviceOpen(device, openOptions)
guard openResult == kIOReturnSuccess else {
    print(String(format: "Could not open the controller (seize=%@): 0x%08X", shouldSeize ? "yes" : "no", openResult))
    exit(1)
}
print("opened\(shouldSeize ? " (seized)" : "")")

@discardableResult
func send(reportID: Int, payload: [UInt8]) -> IOReturn {
    var bytes: [UInt8] = [UInt8(reportID)] + payload
    return IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(reportID), &bytes, bytes.count)
}

func silence() {
    send(reportID: 3, payload: [0x0F, 0, 0, 0, 0, 0, 0, 0])
    send(reportID: 5, payload: [0, 0, 0, 0])
    send(reportID: 1, payload: [UInt8](repeating: 0, count: 12))
}

/// Fire one candidate for a few seconds, re-sending so a short internal
/// duration still registers, then stop the motors before the next one.
func trial(_ label: String, reportID: Int, payload: [UInt8], index: Int) {
    print(">>> VARIANT \(index) — \(label)")
    print("    id=\(reportID) payload=\(payload.map { String(format: "%02X", $0) }.joined(separator: " "))")
    fflush(stdout)
    var last: IOReturn = 0
    for _ in 0..<10 {
        last = send(reportID: reportID, payload: payload)
        Thread.sleep(forTimeInterval: 0.2)
    }
    if last != kIOReturnSuccess {
        print(String(format: "    write FAILED 0x%08X", last))
    }
    silence()
    Thread.sleep(forTimeInterval: 1.5)
}

switch mode {
case "off":
    silence()
    print("motors silenced")

case "bt":
    // Bluetooth PID rumble report 3:
    // [mask, leftTrigger, rightTrigger, leftMotor, rightMotor, duration, startDelay, loopCount]
    // mask bits: 0x01 LT, 0x02 RT, 0x04 left handle, 0x08 right handle.
    // Magnitudes are 0-100. Duration and delay are in 10ms units.
    print("Bluetooth rumble (report 3). Hold the controller.\n")
    let candidates: [(String, [UInt8])] = [
        ("both handles",  [0x04 | 0x08, 0, 0, 100, 100, 60, 0, 0]),
        ("left handle",   [0x04, 0, 0, 100, 0, 60, 0, 0]),
        ("right handle",  [0x08, 0, 0, 0, 100, 60, 0, 0]),
        ("triggers",      [0x01 | 0x02, 100, 100, 0, 0, 60, 0, 0]),
        ("everything",    [0x0F, 100, 100, 100, 100, 60, 0, 0]),
    ]
    for (index, candidate) in candidates.enumerated() {
        trial(candidate.0, reportID: 3, payload: candidate.1, index: index + 1)
    }

case "bt2":
    // Enable every actuator (0x0F is known to work) and drive one magnitude
    // byte at a time, so each byte's motor identifies itself.
    print("Bluetooth rumble: which magnitude byte drives which motor.\n")
    for byteIndex in 0..<4 {
        var payload: [UInt8] = [0x0F, 0, 0, 0, 0, 60, 0, 0]
        payload[1 + byteIndex] = 100
        trial("magnitude byte \(byteIndex)", reportID: 3, payload: payload, index: byteIndex + 1)
    }

case "report5":
    // 4 bytes. Drive each byte to max alone to expose the layout.
    print("Report 5 (4 bytes). Hold the controller.\n")
    let candidates: [(String, [UInt8])] = [
        ("byte0 only", [0xFF, 0x00, 0x00, 0x00]),
        ("byte1 only", [0x00, 0xFF, 0x00, 0x00]),
        ("byte2 only", [0x00, 0x00, 0xFF, 0x00]),
        ("byte3 only", [0x00, 0x00, 0x00, 0xFF]),
        ("all max",    [0xFF, 0xFF, 0xFF, 0xFF]),
        ("mask+mags",  [0x0F, 0x64, 0x64, 0xFF]),
    ]
    for (index, candidate) in candidates.enumerated() {
        trial(candidate.0, reportID: 5, payload: candidate.1, index: index + 1)
    }

case "report1":
    // 12 bytes. Drive each byte to max alone to expose the layout.
    print("Report 1 (12 bytes). Hold the controller.\n")
    for byteIndex in 0..<12 {
        var payload = [UInt8](repeating: 0, count: 12)
        payload[byteIndex] = 0xFF
        trial("byte\(byteIndex) only", reportID: 1, payload: payload, index: byteIndex + 1)
    }

default:
    print("Usage: rumble-sweep [report5|report1|off]")
    exit(1)
}

print("\ndone — which VARIANT number did you feel, if any?")
