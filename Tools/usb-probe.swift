import Foundation
import IOKit
import IOKit.usb
import IOUSBHost

// Diagnostic: can a user-space process take the Xbox controller's USB interface 0 from
// Apple's XboxGamepad dext? Interface 0 carries the GIP endpoints, so rumble
// (GIP command 0x09) is only reachable through it.

func findService(_ className: String, idProduct: Int) -> io_service_t {
    var iterator: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className), &iterator) == KERN_SUCCESS else {
        return 0
    }
    defer { IOObjectRelease(iterator) }
    while case let service = IOIteratorNext(iterator), service != 0 {
        let product = IORegistryEntryCreateCFProperty(service, "idProduct" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Int
        let vendor = IORegistryEntryCreateCFProperty(service, "idVendor" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Int
        if product == idProduct && vendor == 0x045E {
            return service
        }
        IOObjectRelease(service)
    }
    return 0
}

let queue = DispatchQueue(label: "usbprobe")

print("=== IOUSBHostDevice ===")
let deviceService = findService("IOUSBHostDevice", idProduct: 2834)
if deviceService == 0 {
    print("  device not found")
} else {
    for (label, options) in [("none", IOUSBHostObjectInitOptions()),
                             ("deviceCapture", IOUSBHostObjectInitOptions.deviceCapture),
                             ("deviceSeize", IOUSBHostObjectInitOptions.deviceSeize)] {
        do {
            let device = try IOUSBHostDevice(__ioService: deviceService, options: options, queue: queue,
                                             interestHandler: nil)
            print("  open(\(label)): SUCCESS \(device)")
            device.destroy()
        } catch {
            let nsError = error as NSError
            print("  open(\(label)): FAILED \(nsError.domain) code=\(nsError.code) \(nsError.localizedDescription)")
        }
    }
}

print("=== IOUSBHostInterface (interface 0 carries the GIP endpoints) ===")
var iterator: io_iterator_t = 0
IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostInterface"), &iterator)
while case let service = IOIteratorNext(iterator), service != 0 {
    defer { IOObjectRelease(service) }
    let product = IORegistryEntryCreateCFProperty(service, "idProduct" as CFString, kCFAllocatorDefault, 0)?
        .takeRetainedValue() as? Int
    guard product == 2834 else { continue }
    let number = IORegistryEntryCreateCFProperty(service, "bInterfaceNumber" as CFString, kCFAllocatorDefault, 0)?
        .takeRetainedValue() as? Int ?? -1
    let owner = IORegistryEntryCreateCFProperty(service, "UsbExclusiveOwner" as CFString, kCFAllocatorDefault, 0)?
        .takeRetainedValue() as? String ?? "(unowned)"
    print("  interface \(number) — current owner: \(owner)")
    for (label, options) in [("none", IOUSBHostObjectInitOptions()),
                             ("deviceCapture", IOUSBHostObjectInitOptions.deviceCapture),
                             ("deviceSeize", IOUSBHostObjectInitOptions.deviceSeize)] {
        do {
            let interface = try IOUSBHostInterface(__ioService: service, options: options, queue: queue,
                                                   interestHandler: nil)
            print("    open(\(label)): SUCCESS")
            interface.destroy()
        } catch {
            let nsError = error as NSError
            print("    open(\(label)): FAILED code=\(nsError.code) \(nsError.localizedDescription)")
        }
    }
}
IOObjectRelease(iterator)
