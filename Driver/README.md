# XbloxGamepad — USB rumble driver

A DriverKit extension that makes an Xbox controller vibrate over USB.

## Status

**The code is complete and compiles. It cannot be loaded without entitlements
that only Apple can grant.** See [Blockers](#blockers).

```bash
./build-dext.sh      # builds the dext and its installer app
```

## Why this is needed

Over USB the controller speaks GIP, Microsoft's protocol — not HID. Apple's
`XboxGamepad.dext` translates GIP to HID by passing each frame through verbatim,
using the GIP command byte as the HID report ID:

| GIP command | Frame bytes | Apple's HID report |
| --- | --- | --- |
| `0x01` acknowledge | 13 | id 1 + 12 payload |
| `0x07` virtual key | 6 | id 7 + 5 payload |
| `0x20` input | 19 | id 32 + 18 payload |
| **`0x09` rumble** | **13** | **not declared** |

Apple simply never exposed rumble. Nothing above the driver can work around it:
IOKit validates every `SetReport` against the report descriptor, so a write to
report 9 is rejected, and the USB interface carrying the endpoints is held
exclusively by Apple's driver — `open`, `deviceCapture` and `deviceSeize` all
fail. Chrome's Gamepad API hits the same wall: it advertises `dual-rumble`,
`playEffect()` resolves, and no motor moves.

## What this driver does

It replaces Apple's driver for this one interface with a higher `IOProbeScore`
(100000 against Apple's 90000) and republishes **Apple's exact report
descriptor plus one added output report — id 9, twelve bytes**, carrying a GIP
rumble frame.

Because the rest of the descriptor is byte-identical and input frames are passed
through unchanged, input behaves exactly as it does under Apple's driver. The
only difference is that rumble becomes reachable.

`RumbleDevice.swift` already probes for report 9 and uses it automatically, so
once this driver loads, `xblox` needs no changes.

## Blockers

Three, in order of difficulty:

1. **DriverKit entitlements.** `com.apple.developer.driverkit`,
   `.transport.usb` and `.family.hid.device` cannot be self-signed — they must
   come from a provisioning profile, which requires Apple granting the DriverKit
   capability to your developer account. Request it at
   <https://developer.apple.com/system-extensions/>. Apple reviews these
   individually and generally grants them to hardware vendors.

2. **`com.apple.developer.system-extension.install`** for the installer app,
   from the same profile. The catch-22 is demonstrable: signed ad-hoc *with*
   the entitlement the kernel kills the process immediately; *without* it the
   request fails with `Missing entitlement com.apple.developer.system-extension.install`.

3. **Reduced Security.** On Apple Silicon, loading a locally built dext needs
   SIP disabled and `systemextensionsctl developer on`. Reboot into recovery
   (hold the power button), Startup Security Utility, Reduced Security.

## Installing, once entitlements exist

```bash
./build-dext.sh
cp -R build/XbloxDriverInstaller.app /Applications/
/Applications/XbloxDriverInstaller.app/Contents/MacOS/XbloxDriverInstaller install
```

Approve it in System Settings > General > Login Items & Extensions, replug the
controller, then confirm:

```bash
curl -s http://127.0.0.1:8765/health | grep rumble
# rumbleStatus: "Rumble ready over USB via GIP report 9"
```

To remove it: `… XbloxDriverInstaller uninstall`.

## If it loads but misbehaves

The driver has never run on hardware, so treat the first load as a bring-up.

- `log stream --predicate 'eventMessage CONTAINS "XbloxGamepad"'` shows its
  logging, including which pipes it found.
- If input breaks but rumble works, the input passthrough in `ReadComplete` is
  wrong — Apple may reshape frames rather than forwarding them verbatim.
- If it never matches, compare probe scores:
  `ioreg -r -c IOUSBHostInterface -l | grep -A3 UsbExclusiveOwner`
- `Tools/hid-info` should list `id=9 len=13` once the driver is active.

## Files

| File | Purpose |
| --- | --- |
| `XbloxGamepad/XbloxGamepad.iig` | Driver interface definition |
| `XbloxGamepad/XbloxGamepad.cpp` | GIP passthrough and rumble output |
| `XbloxGamepad/Info.plist` | Matching personality and probe score |
| `XbloxGamepad/XbloxGamepad.entitlements` | The restricted entitlements |
| `Installer/main.swift` | Submits the extension to the system |
| `build-dext.sh` | Builds both |
