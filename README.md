# xblox

`xblox` turns a connected Xbox controller into a local, agent-neutral physical approval device. It is a headless macOS service: agents publish events over HTTP, the service plays distinct haptic patterns, and controller button presses become durable approval decisions.

## Status

This repository contains the first MVP. It provides a localhost-only HTTP server, an in-memory event/decision store, Xbox controller discovery, A/B approval controls, and controller haptics driven over raw HID.

### Alert channels: rumble on Bluetooth, sound on USB

**The controller only vibrates over Bluetooth.** On USB there is no path to the
motors for any application, so `xblox` falls back to playing a distinct macOS
system sound per event. Button input and approvals work identically on both
transports; only the alert channel differs.

`GET /health` reports `alertChannel` as `rumble`, `sound`, or `none`. Set
`XBLOX_SOUND=0` to disable the audible fallback.

| Event | Rumble | Sound |
| --- | --- | --- |
| `approval_required` | two hard pulses, repeating every 3s | Submarine |
| `agent_started` | one soft pulse | Pop |
| `agent_completed` | three pulses | Glass |
| `agent_failed` | one long heavy pulse | Basso |

#### Why USB cannot rumble

This is a platform limit, not something `xblox` can code around.

Apple ships a DriverKit extension, `com.apple.gamecontroller.driver.XboxGamepad`,
which claims the controller on USB. It holds interface 0 — the only interface
with endpoints, and the one carrying GIP rumble — exclusively. Opening it from
user space fails in every mode, including `deviceSeize`:

```
interface 0 — current owner: XboxSeriesXGamepad
  open(none): FAILED   open(deviceCapture): FAILED   open(deviceSeize): FAILED
```

Above that, the HID report IDs the driver publishes are GIP command IDs: `0x01`
acknowledge, `0x05` power, `0x07` virtual key, `0x20` input. Rumble is GIP
`0x09`, which is absent from the descriptor, so IOKit rejects any write to it.

Chrome's Gamepad API fails the same way on USB — it reports
`vibrationActuator: present` with `dual-rumble` and `trigger-rumble` support,
`playEffect()` resolves without error, and no motor moves. Use
`Tools/rumble-test.html` to reproduce that.

The only route to USB rumble would be a DriverKit extension replacing Apple's,
which needs the `com.apple.developer.driverkit.transport.usb` entitlement,
reduced security on Apple Silicon, and reimplementing GIP input parsing. A
charge-only USB cable is the practical alternative: the pad stays on Bluetooth
and keeps its rumble while charging.

CoreHaptics also cannot drive an Xbox controller on macOS. `GCDeviceHaptics`
advertises eight haptic localities and CoreHaptics accepts every pattern and
reports success, but no motor moves — verified over USB at full intensity, with
a two second pulse, across all eight localities, with no error at any layer.
Apple's controller rumble implementation covers the DualSense and DualShock 4.

So `xblox` writes HID output reports to the controller directly
(`RumbleDevice.swift`). What the pad exposes depends entirely on the transport:

| Transport | Product ID | Output reports | Rumble |
| --- | --- | --- | --- |
| USB | `0x0B12` | id 1 (12 bytes), id 5 (4 bytes) — vendor-wrapped GIP | none |
| Bluetooth | `0x0B13` | id 3 (8 bytes) — standard PID interface | works |

Over USB both channels accept correctly sized writes and return success while
driving nothing. Over Bluetooth the pad presents a real Physical Interface
Device rumble report:

```
report 3: [mask, leftHandle, rightHandle, leftTrigger, rightTrigger,
           duration, startDelay, loopCount]
```

Magnitudes are 0–100 and `mask` is a 4-bit actuator-enable field. `xblox` always
enables everything (`0x0F`) and selects motors by magnitude. The handle motors
are the ones you feel; the trigger actuators are very subtle on this model.

CoreHaptics remains as a fallback for controllers that do support it. If you
revisit that path, note that `makeAdvancedPlayer` always throws
`NSXPCConnectionInvalid` (`NSCocoaErrorDomain` 4097) on a controller haptic
engine — use `makePlayer`. Building an app bundle makes no difference; an
earlier version of this README claimed it did, which was wrong.

### Diagnosing haptics

`GET /health` reports `rumbleAvailable` and `rumbleStatus`. If rumble is
unavailable the status says so, and the usual cause is a USB connection.

```bash
swiftc -O Tools/hid-info.swift -o Tools/hid-info && ./Tools/hid-info
swiftc -O Tools/rumble-sweep.swift -o Tools/rumble-sweep && ./Tools/rumble-sweep bt
```

`hid-info` dumps the report descriptor and every output channel the controller
accepts, on whichever transport it is currently using. `rumble-sweep` drives the
motors directly; `bt` plays each motor in turn, `report1`/`report5` probe the USB
channels byte by byte, and `off` silences everything. `usb-probe` reports which
driver owns each USB interface and whether it can be opened or seized.
`rumble-test.html` checks rumble through Chrome's Gamepad API for comparison.

## Run

Requirements: macOS 13+, Xcode command-line tools, and an Xbox controller paired
to the Mac. Pair it **over Bluetooth** for vibration; on USB you still get input
and approvals, with audible alerts instead (see the alert channel note above).

```bash
swift run xblox
```

The service listens on `http://127.0.0.1:8765`. Haptics work from the terminal
executable; an app bundle is not required.

Only one instance can hold the port. If a stale one is already running, the new
process reports the conflict and exits — check with:

```bash
lsof -nP -iTCP:8765 -sTCP:LISTEN
```

A UI-less app bundle is also available if you prefer launching it like an app.
It has no Dock icon or dashboard; it only hosts the local service and controller
integration.

```bash
chmod +x Scripts/build-app.sh
Scripts/build-app.sh
open .build/XBlox.app
```

## Agent protocol

Create an approval request:

```bash
curl -X POST http://127.0.0.1:8765/v1/events \
  -H 'content-type: application/json' \
  -d '{"source":"codex","type":"approval_required","id":"deploy-api","message":"Deploy API to production?","priority":"high"}'
```

When the controller is connected, `A` approves the most recent pending request and `B` rejects it. Approval haptics repeat every three seconds until the request is decided. An adapter can poll for the decision:

```bash
curl http://127.0.0.1:8765/v1/decisions/deploy-api
```

Other event types are `agent_started`, `agent_completed`, and `agent_failed`.

## API

| Method | Path | Purpose |
| --- | --- | --- |
| `GET` | `/health` | Service, controller, and haptics diagnostic status |
| `GET` | `/v1/controllers` | Every controller GameController sees, and which is bound |
| `POST` | `/v1/haptics/test` | Play one long full-strength buzz |
| `POST` | `/v1/haptics/sweep` | Buzz each CoreHaptics locality in turn (diagnostic) |
| `POST` | `/v1/events` | Publish an agent event |
| `GET` | `/v1/events` | Read the local event history |
| `GET` | `/v1/decisions/:id` | Read one approval decision |
| `POST` | `/v1/decisions` | Record a decision from a local adapter |

`xblox` deliberately does not call Codex, Claude, or a browser itself. Each agent receives a tiny adapter that publishes events and acts on a returned decision in its own supported integration surface.

See [PRD.md](PRD.md) for the product definition and delivery plan.
