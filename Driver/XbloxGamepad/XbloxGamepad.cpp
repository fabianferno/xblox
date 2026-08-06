//
// XbloxGamepad — see XbloxGamepad.iig for why this driver exists.
//

#include <os/log.h>
#include <DriverKit/IOLib.h>
#include <DriverKit/IOBufferMemoryDescriptor.h>
#include <DriverKit/OSData.h>
#include <DriverKit/OSDictionary.h>
#include <DriverKit/OSNumber.h>
#include <DriverKit/OSString.h>
#include <DriverKit/IODispatchQueue.h>
#include <DriverKit/IOMemoryMap.h>
#include <USBDriverKit/IOUSBHostInterface.h>
#include <USBDriverKit/IOUSBHostPipe.h>
#include <USBDriverKit/AppleUSBDescriptorParsing.h>
#include <HIDDriverKit/IOHIDDeviceKeys.h>
#include <HIDDriverKit/IOHIDDeviceTypes.h>

#include "XbloxGamepad.h"

#define Log(fmt, ...) os_log(OS_LOG_DEFAULT, "XbloxGamepad: " fmt, ##__VA_ARGS__)

// GIP command IDs, which double as HID report IDs in this translation.
#define kGIPCommandRumble    0x09
#define kGIPCommandInput     0x20

// A GIP rumble frame is 13 bytes: the command byte plus 12 payload bytes.
#define kRumbleFrameLength   13

// The controller's input frames are at most 19 bytes (Series X input report).
#define kInputBufferLength   64

struct XbloxGamepad_IVars
{
    IOUSBHostInterface      * interface;
    IOUSBHostPipe           * inPipe;
    IOUSBHostPipe           * outPipe;
    IOBufferMemoryDescriptor * inBuffer;
    IOBufferMemoryDescriptor * outBuffer;
    OSAction                 * readAction;
    IODispatchQueue          * queue;
    uint8_t                    sequence;
};

bool XbloxGamepad::init()
{
    if (!super::init()) {
        return false;
    }
    ivars = IONewZero(XbloxGamepad_IVars, 1);
    return ivars != nullptr;
}

void XbloxGamepad::free()
{
    if (ivars) {
        OSSafeReleaseNULL(ivars->inPipe);
        OSSafeReleaseNULL(ivars->outPipe);
        OSSafeReleaseNULL(ivars->inBuffer);
        OSSafeReleaseNULL(ivars->outBuffer);
        OSSafeReleaseNULL(ivars->readAction);
        OSSafeReleaseNULL(ivars->queue);
        OSSafeReleaseNULL(ivars->interface);
    }
    IOSafeDeleteNULL(ivars, XbloxGamepad_IVars, 1);
    super::free();
}

kern_return_t IMPL(XbloxGamepad, Start)
{
    kern_return_t ret = Start(provider, SUPERDISPATCH);
    if (ret != kIOReturnSuccess) {
        Log("super Start failed 0x%x", ret);
        return ret;
    }

    ret = RegisterService();
    if (ret != kIOReturnSuccess) {
        Log("RegisterService failed 0x%x", ret);
        return ret;
    }
    return kIOReturnSuccess;
}

bool XbloxGamepad::handleStart(IOService * provider)
{
    if (!super::handleStart(provider)) {
        return false;
    }

    ivars->interface = OSDynamicCast(IOUSBHostInterface, provider);
    if (!ivars->interface) {
        Log("provider is not an IOUSBHostInterface");
        return false;
    }
    ivars->interface->retain();

    kern_return_t ret = ivars->interface->Open(this, 0, nullptr);
    if (ret != kIOReturnSuccess) {
        Log("could not open interface 0x%x", ret);
        return false;
    }

    // Walk the interface's endpoints and keep the interrupt IN and OUT pipes.
    const IOUSBConfigurationDescriptor * configuration = nullptr;
    const IOUSBInterfaceDescriptor * interfaceDescriptor = nullptr;
    const IOUSBEndpointDescriptor * endpoint = nullptr;

    configuration = ivars->interface->CopyConfigurationDescriptor();
    if (!configuration) {
        Log("no configuration descriptor");
        return false;
    }
    interfaceDescriptor = ivars->interface->GetInterfaceDescriptor(configuration);
    if (!interfaceDescriptor) {
        Log("no interface descriptor");
        return false;
    }

    while ((endpoint = IOUSBGetNextEndpointDescriptor(configuration, interfaceDescriptor,
                                                      (const IOUSBDescriptorHeader *)endpoint))) {
        const bool isIn = (endpoint->bEndpointAddress & 0x80) != 0;
        IOUSBHostPipe * pipe = nullptr;
        ret = ivars->interface->CopyPipe(endpoint->bEndpointAddress, &pipe);
        if (ret != kIOReturnSuccess || !pipe) {
            continue;
        }
        if (isIn && !ivars->inPipe) {
            ivars->inPipe = pipe;
        } else if (!isIn && !ivars->outPipe) {
            ivars->outPipe = pipe;
        } else {
            OSSafeReleaseNULL(pipe);
        }
    }

    if (!ivars->inPipe || !ivars->outPipe) {
        Log("missing pipes (in=%p out=%p)", ivars->inPipe, ivars->outPipe);
        return false;
    }

    ret = IOBufferMemoryDescriptor::Create(kIOMemoryDirectionIn, kInputBufferLength, 0, &ivars->inBuffer);
    if (ret != kIOReturnSuccess) {
        Log("input buffer allocation failed 0x%x", ret);
        return false;
    }
    ret = IOBufferMemoryDescriptor::Create(kIOMemoryDirectionOut, kRumbleFrameLength, 0, &ivars->outBuffer);
    if (ret != kIOReturnSuccess) {
        Log("output buffer allocation failed 0x%x", ret);
        return false;
    }

    ret = CreateActionReadComplete(0, &ivars->readAction);
    if (ret != kIOReturnSuccess) {
        Log("CreateActionReadComplete failed 0x%x", ret);
        return false;
    }

    if (scheduleRead() != kIOReturnSuccess) {
        Log("initial read could not be scheduled");
        return false;
    }

    Log("started; rumble report %d is available", kGIPCommandRumble);
    return true;
}

kern_return_t IMPL(XbloxGamepad, Stop)
{
    if (ivars && ivars->interface) {
        ivars->interface->Close(this, 0);
    }
    return Stop(provider, SUPERDISPATCH);
}

kern_return_t XbloxGamepad::scheduleRead()
{
    if (!ivars->inPipe || !ivars->inBuffer || !ivars->readAction) {
        return kIOReturnNotReady;
    }
    return ivars->inPipe->AsyncIO(ivars->inBuffer, kInputBufferLength, ivars->readAction, 0);
}

void IMPL(XbloxGamepad, ReadComplete)
{
    if (status != kIOReturnSuccess) {
        // Aborted on stop, or the device went away.
        if (status != kIOReturnAborted) {
            Log("read failed 0x%x", status);
        }
        return;
    }

    if (actualByteCount > 0) {
        // A GIP frame is already a valid HID report: its first byte is the
        // command ID, which is exactly what the report descriptor declares as
        // the report ID. Pass it straight up, as Apple's driver does.
        handleReport(completionTimestamp, ivars->inBuffer, actualByteCount, kIOHIDReportTypeInput, 0);
    }

    scheduleRead();
}

kern_return_t XbloxGamepad::setReport(IOMemoryDescriptor * report,
                                      IOHIDReportType      reportType,
                                      IOOptionBits         options,
                                      uint32_t             completionTimeout,
                                      OSAction           * action)
{
    if (reportType != kIOHIDReportTypeOutput || !report) {
        return kIOReturnUnsupported;
    }

    IOMemoryMap * map = nullptr;
    kern_return_t ret = report->CreateMapping(0, 0, 0, 0, 0, &map);
    if (ret != kIOReturnSuccess || !map) {
        return ret == kIOReturnSuccess ? kIOReturnNoMemory : ret;
    }

    uint8_t frame[kRumbleFrameLength] = {};
    const uint64_t length = map->GetLength();
    const uint64_t copyLength = length < kRumbleFrameLength ? length : kRumbleFrameLength;
    memcpy(frame, (const void *)map->GetAddress(), copyLength);
    OSSafeReleaseNULL(map);

    if (copyLength == 0 || frame[0] != kGIPCommandRumble) {
        // Anything else is a report Apple's driver already handles; we have no
        // reason to forward it.
        return kIOReturnUnsupported;
    }

    // Stamp the GIP sequence number so the controller accepts consecutive
    // frames rather than treating them as duplicates.
    frame[2] = ivars->sequence++;

    IOAddressSegment outSegment = {};
    ret = ivars->outBuffer->GetAddressRange(&outSegment);
    if (ret != kIOReturnSuccess) {
        return ret;
    }
    memcpy((void *)outSegment.address, frame, kRumbleFrameLength);

    uint32_t transferred = 0;
    ret = ivars->outPipe->IO(ivars->outBuffer, kRumbleFrameLength, &transferred, 0);
    if (ret != kIOReturnSuccess) {
        Log("rumble write failed 0x%x", ret);
    }
    return ret;
}

OSDictionary * XbloxGamepad::newDeviceDescription(void)
{
    OSDictionary * description = OSDictionary::withCapacity(6);
    if (!description) {
        return nullptr;
    }

    OSNumber * vendorID = OSNumber::withNumber(0x045Eu, 32);
    OSNumber * productID = OSNumber::withNumber(0x0B12u, 32);
    OSString * product = OSString::withCString("Controller");
    OSString * manufacturer = OSString::withCString("Microsoft");
    OSString * transport = OSString::withCString("USB");

    if (vendorID)     { description->setObject(kIOHIDVendorIDKey, vendorID); }
    if (productID)    { description->setObject(kIOHIDProductIDKey, productID); }
    if (product)      { description->setObject(kIOHIDProductKey, product); }
    if (manufacturer) { description->setObject(kIOHIDManufacturerKey, manufacturer); }
    if (transport)    { description->setObject(kIOHIDTransportKey, transport); }

    OSSafeReleaseNULL(vendorID);
    OSSafeReleaseNULL(productID);
    OSSafeReleaseNULL(product);
    OSSafeReleaseNULL(manufacturer);
    OSSafeReleaseNULL(transport);

    return description;
}

OSData * XbloxGamepad::newReportDescriptor(void)
{
    // Apple's descriptor verbatim, with one addition: output report 9, twelve
    // bytes, carrying a GIP rumble frame. Keeping the rest byte-identical means
    // input continues to behave exactly as it does under Apple's driver.
    static const uint8_t descriptor[] = {
        0x05, 0x01,                     // Usage Page (Generic Desktop)
        0x09, 0x05,                     // Usage (Game Pad)
        0xA1, 0x01,                     // Collection (Application)
        0x06, 0x00, 0xFF,               //   Usage Page (Vendor Defined 0xFF00)
        0x15, 0x00,                     //   Logical Minimum (0)
        0x26, 0xFF, 0x00,               //   Logical Maximum (255)

        0x85, 0x01,                     //   Report ID (1)   GIP acknowledge
        0x09, 0x01,                     //   Usage (1)
        0x75, 0x08,                     //   Report Size (8)
        0x95, 0x0C,                     //   Report Count (12)
        0x91, 0x02,                     //   Output (Data,Var,Abs)

        0x85, 0x05,                     //   Report ID (5)   GIP power
        0x09, 0x05,                     //   Usage (5)
        0x75, 0x08,                     //   Report Size (8)
        0x95, 0x04,                     //   Report Count (4)
        0x91, 0x02,                     //   Output (Data,Var,Abs)

        0x85, 0x09,                     //   Report ID (9)   GIP rumble  <-- added
        0x09, 0x09,                     //   Usage (9)
        0x75, 0x08,                     //   Report Size (8)
        0x95, 0x0C,                     //   Report Count (12)
        0x91, 0x02,                     //   Output (Data,Var,Abs)

        0x85, 0x07,                     //   Report ID (7)   GIP virtual key
        0x09, 0x07,                     //   Usage (7)
        0x75, 0x08,                     //   Report Size (8)
        0x95, 0x05,                     //   Report Count (5)
        0x81, 0x02,                     //   Input (Data,Var,Abs)

        0x85, 0x20,                     //   Report ID (32)  GIP input
        0x09, 0x20,                     //   Usage (32)
        0x75, 0x08,                     //   Report Size (8)
        0x95, 0x12,                     //   Report Count (18)
        0x81, 0x02,                     //   Input (Data,Var,Abs)

        0xC0                            // End Collection
    };

    return OSData::withBytes(descriptor, sizeof(descriptor));
}
