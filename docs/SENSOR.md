# Accelerometer (SPU) access

Switchcraft reads the undocumented MEMS accelerometer that the Sensor Processing Unit (SPU)
exposes on Apple Silicon MacBooks. The approach comes from
[olvvier/apple-silicon-accelerometer](https://github.com/olvvier/apple-silicon-accelerometer)
(MIT, see `LICENSES/`), re-implemented natively in Swift. No Python code is used.

## What the device looks like

| Property | Value |
|---|---|
| IORegistry class | `AppleSPUHIDDevice` (driver `AppleSPUHIDDriver`) |
| Transport | `SPU` |
| Usage page / usage | `0xFF00` / `3` (accelerometer); `9` is the gyroscope |
| Report length | 22 bytes |
| Payload | X, Y, Z as little-endian `Int32` at byte offsets 6, 10, 14 |
| Scale | raw ÷ 65536 = g |
| Timestamp | `IOHIDDeviceRegisterInputReportWithTimeStampCallback`, mach ticks |

## Measured on the development machine

MacBook Air M5 (`Mac17,3`), macOS 27.0 (26A428), 16 GB:

| Finding | Result |
|---|---|
| Device present | yes, alongside gyro, ALS, lid angle, `devmotion6`, `cma`, `wakehint` |
| `IOHIDManagerOpen` as a normal user | `kIOReturnSuccess` |
| Root required | **no** |
| Wake properties | `SensorPropertyReportingState`, `SensorPropertyPowerState`, `BatchInterval`, `ReportInterval` written to the `AppleSPUHIDDriver` service with `IORegistryEntrySetCFProperty`, as a normal user. Without them the sensor delivers nothing after a restart |
| Callback rate | **801.6 Hz** measured (the `ReportInterval` value doesn't change it) |
| HID timestamp → callback | p50 0.43 ms, p99 1.1 ms |
| Gravity at rest | \|a\| ≈ 1.008 g |
| Noise floor (25 Hz high-pass) | ≈ 0.6 mg median |
| Keystroke impulse peak | ≈ 7 mg (p10) / 12 mg (p50) / 26 mg (p90) / 55 mg (max) |
| Trackpad click | ≈ 2 mg |
| Desk bump / laptop moved | up to 880 mg |

The reference project runs with `sudo` and writes those wake properties to the
`AppleSPUHIDDriver` **service** (`IORegistryEntrySetCFProperty`). On macOS 27 that same write
succeeds as a normal user, and it's required: after a restart the sensor delivers nothing until it
happens, and it then keeps streaming until the next restart. Writing the properties to the **HID
device** with `IOHIDDeviceSetProperty` returns success but never reaches the driver. Switchcraft 1.0
only did the latter and seemed to work because the sensor was already awake; after a restart on
8 Oct 2026 it delivered 0 reports for 8 hours until the driver write was added. One more trap: an
`IOHIDDevice` created with `IOHIDDeviceCreate` gets released when it goes out of scope, which
silently stops all callbacks. The first probe hit exactly this and reported 0 samples.

**Conclusion: no privileged helper is needed on this hardware.** Switchcraft never runs anything as
root and ships no LaunchDaemon. If a future macOS or another Mac refuses the open,
Switchcraft reports `SENSOR_PERMISSION_REQUIRED` with the IOReturn code and falls back to Fixed
velocity. See `TROUBLESHOOTING.md`.

## Keyboard timing relative to the sensor

`CGEvent.timestamp` is **nanoseconds on the mach clock** (ratio to `mach_absolute_time` = the
timebase, 125/3 on Apple Silicon). The event tap receives events ~0.15 ms after their timestamp.
Everything in Switchcraft is converted to seconds on this one clock (`MonotonicClock`).

Aligning ~40 isolated keystrokes on the key-event timestamp (median envelope):

```
 -12 ms  finger strike begins          ▁▂▃
  -5 ms  strike peak                   ▅▅
   0     key event (switch registers)  ▄
 +7.5 …+10 ms  bottom-out peak         ▇▇▆
 +15 ms  decayed                       ▃
```

Capturing the bottom-out peak costs latency, so the trailing edge (`postMs`) is a setting. Upstream
waits 8 ms; this fork waits 0 (see [MacBook Air M2](#macbook-air-m2)). Upstream's numbers for the M5:

| postMs | peak captured vs. unlimited window (median) | log-correlation with unlimited peak |
|---|---|---|
| 0 | 0.75 | 0.84 |
| 4 | 0.83 | 0.90 |
| 8 | 0.99 | 0.95 |
| 10 | 1.00 | 0.97 |
| 12 | 1.00 | 0.99 |

## MacBook Air M2

`Mac14,2`, macOS 27.2.1, about 799 reports a second. Two things differ from the M5 above.

**Reports arrive in batches.** The sensor's firmware holds them back and sends them together. The
documented HID key `BatchInterval` (µs) sets for how long; left alone it behaves as 10 ms.

| `BatchInterval` | HID timestamp → callback | Switchcraft's CPU use |
|---|---|---|
| not set | p50 8.0 ms, p90 17.4 ms | 1.2 % |
| 2500 | p50 1.6 ms, p90 2.8 ms | 2.0 % |
| **1000 (used)** | **p50 0.3 ms, p90 1.7 ms** | **2.5 %** |

**The whole Mac bounces.** Every press leaves it moving at 25–30 Hz, longer than the gap to the next
key, and that drowned the presses that followed. Three changes came out of one person typing a
sentence softly, normally and hard (145 presses):

- The high-pass moved from 25 to 40 Hz, so a press depends less on the one before it (correlation
  0.13 instead of 0.30).
- The adaptive noise floor is no longer subtracted. Typing itself raised it to about half the height
  of the peaks.
- The window ends at the key event. How often a press from the harder sentence measures stronger:

| Window | soft < normal | normal < hard | soft < hard |
|---|---|---|---|
| **−20 … 0 ms (default)** | **79 %** | **80 %** | **93 %** |
| −20 … +5 ms | 82 % | 78 % | 95 % |
| −20 … +8 ms | 83 % | 77 % | 96 % |

Upstream's detector scored 64 %, 68 % and 78 % on an earlier run of the same test, with batching
already turned off. It is one typist on one surface, so treat the numbers as a direction, not a spec.

## Re-running the measurements

```sh
xcrun swiftc -O Scripts/sensor-probe.swift -o build/sensor-probe && build/sensor-probe 3
```

The probe enumerates every SPU HID service, opens the accelerometer, wakes it, streams for N
seconds and prints the measured rate plus parsed samples. It never touches the keyboard.

In the app, Diagnostics → **Run Sensor Test** does the same from inside Switchcraft, and the
live graph shows key events, correlation windows and detected impacts.

## Validation still needed on other hardware

Only one Mac was available. Untested and therefore unknown:

- M1, M3 and M4 MacBook Air/Pro and the M2 Pro (the reference was tested on an M3 Pro), and this
  fork's settings on the M5.
- Whether older macOS versions (14, 15) also allow non-root access.
- Desktop Macs: no SPU accelerometer is expected → `UNSUPPORTED_SENSOR`.
- Intel Macs: not supported (the target is arm64-only).
