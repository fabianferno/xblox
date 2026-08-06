import Foundation
import IOKit
import IOKit.hid

// Dump the controller's HID report descriptor and every output channel it will
// accept. Run this on USB and again on Bluetooth — the two transports expose
// very different interfaces, and only one of them may carry rumble.

let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
IOHIDManagerSetDeviceMatching(manager, nil)
IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
guard let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else {
    print("no HID devices"); exit(1)
}

let controllers = devices.filter { (IOHIDDeviceGetProperty($0, kIOHIDVendorIDKey as CFString) as? Int) == 0x045E }
guard !controllers.isEmpty else {
    print("No Microsoft controller on HID. Is it connected?"); exit(1)
}

for device in controllers {
    func intProp(_ key: String) -> Int { IOHIDDeviceGetProperty(device, key as CFString) as? Int ?? -1 }
    func strProp(_ key: String) -> String { IOHIDDeviceGetProperty(device, key as CFString) as? String ?? "?" }

    print(String(format: "=== %@  vid=0x%04X pid=0x%04X ===", strProp(kIOHIDProductKey), intProp(kIOHIDVendorIDKey), intProp(kIOHIDProductIDKey)))
    print("  transport: \(strProp(kIOHIDTransportKey))")
    print("  maxInput=\(intProp(kIOHIDMaxInputReportSizeKey)) maxOutput=\(intProp(kIOHIDMaxOutputReportSizeKey)) maxFeature=\(intProp(kIOHIDMaxFeatureReportSizeKey))")

    if let descriptor = IOHIDDeviceGetProperty(device, kIOHIDReportDescriptorKey as CFString) as? Data {
        print("  descriptor (\(descriptor.count) bytes):")
        print("    " + [UInt8](descriptor).map { String(format: "%02X", $0) }.joined(separator: " "))
    }

    guard IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else {
        print("  (could not open to probe channels)")
        continue
    }
    print("  accepted OUTPUT channels (reportID, totalLength):")
    var found = false
    for reportID in 0...64 {
        for length in 1...24 {
            var bytes = [UInt8](repeating: 0, count: length)
            bytes[0] = UInt8(reportID)
            if IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(reportID), &bytes, bytes.count) == kIOReturnSuccess {
                print("    id=\(reportID) len=\(length)\(reportID == 3 ? "   <-- Bluetooth rumble report" : "")")
                found = true
            }
        }
    }
    if !found { print("    (none)") }
}
