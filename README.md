# bedaya_playground

A small Flutter app built on [`bedaya_mqtt`](https://pub.dev/packages/bedaya_mqtt):
a phone and a laptop talk to each other over MQTT. One acts as a **Device**,
the other as a **Controller**.

It's also a worked example of using `bedaya_mqtt` in a Flutter app: client
lifecycle in `initState`/`dispose`, connection state, telemetry, commands
with acks, the device list, and widget tests with the in-memory broker.

## What it does

When the app opens, pick a role.

**Device** (`client.asDevice(id)`)
- Connects as `phone-123` on Android and `laptop-123` everywhere else.
- Every 5 seconds publishes telemetry, a flat object:

  ```json
  {"battery": 87, "charging": false, "batteryState": "discharging",
   "accelX": -0.06, "accelY": 0.09, "accelZ": 9.71}
  ```

  The accelerometer only on phones (`sensors_plus`), and the battery state
  only where it can be read. It logs whether the telemetry was sent or
  dropped (offline), from the `PublishResult` that `publish` returns.
- Reports its state, `{"relay": false}`, with `reportState`: once after
  connecting and after every change. The state is retained, so a
  controller learns it even when it starts later.
- Answers the `relay` command (`Command.relay(on:)`): turns the phone's
  torch on or off, and shows a big lamp on screen on every platform. It
  reports the new state, then acks. Every command gets an ack, also a
  failed one (for example the torch is busy, or the command is unknown).
- Raises an **alarm** on its own typed topic, `{prefix}/{id}/alarm`
  (`Topic.json` with an `Alarm` class, in `lib/alarm.dart`): when the phone
  is shaken, when the battery drops below 20%, or from a "Send test alarm"
  button. The topic uses `OfflinePolicy.queue`, so an alarm raised while
  offline is kept and sent after the reconnect (telemetry is dropped
  instead). The queue drops alarms older than 10 minutes (`queueTtl`).
- When the screen closes, it turns the lamp off, reports `{"relay": false}`
  and waits for the broker (up to 2 s), then closes the client. Otherwise
  the broker would keep `{"relay": true}` next to `{"online": false}`.
- Also shows the battery and the accelerometer on screen.

**Controller** (`client.devices`, `client.device(id)`)
- Lists every device under the topic prefix (by id), with online /
  offline and when it was last seen.
- Shows each device's battery from its latest telemetry
  (`DeviceInfo.lastTelemetry`), with a charging icon (`flag('charging')`),
  and a line with the battery state (`text('batteryState')`) and the
  accelerometer (`number('accelX')`…). A reading that is missing or has the
  wrong type is left out.
- Has a relay switch per device. It sends `Command.relay(on:)` and shows the
  result: the ack, the device's error, or the timeout (10 s) when the device
  doesn't answer. The switch is disabled while the controller itself isn't
  connected, because `send()` would wait for the connection without saying
  so.
- The switch shows the state the **device reports** (`DeviceInfo.state`),
  not the last command sent. A command sent while the device is offline is
  never delivered later, so the device is the source of truth. For an
  offline device it is the last known state.

- Shows each device's latest alarm, how many there were, and how late it
  arrived (a queued one arrives after the device reconnects).

Everything else in the list comes from `client.devices`; the only other
subscription is the alarm topic (`{prefix}/+/alarm`), which the registry
doesn't know.

Either role runs on either platform: phone ↔ laptop, laptop ↔ phone, and so
on. Run two instances to try it.

## Running it

```bash
flutter pub get

# Laptop
flutter run -d linux        # or -d macos, -d windows

# Phone (USB or wireless debugging)
flutter run
```

Then pick **Device** on one side and **Controller** on the other.

### Broker and topic prefix

The settings are in [`lib/mqtt_config.dart`](lib/mqtt_config.dart). By
default the app uses the free public broker `broker.hivemq.com` (port 1883,
no login).

That broker is shared by everyone, so:

- **Change `topicPrefix`** to something random and keep it the same on both
  sides. With a guessable prefix, other people can see your devices and
  switch your torch. A random prefix only avoids collisions; it doesn't
  protect anything.
- Device and Controller must use the **same** prefix, or they never see
  each other (and there is no error).

Device status is retained by the broker, so a device id you used once keeps
showing up as offline. To remove one, tap the bin icon next to an offline
device in the Controller (`client.forgetDevice(id)`). It clears the
device's retained status and state, and every running Controller drops it.
Without the app:

```bash
mosquitto_pub -h broker.hivemq.com -t '<prefix>/<device-id>/status' -r -n
mosquitto_pub -h broker.hivemq.com -t '<prefix>/<device-id>/state' -r -n
```

To watch the raw messages:

```bash
mosquitto_sub -h broker.hivemq.com -t '<prefix>/#' -v
```

The client logs every step (connect, reconnect, publish, receive) to the
console through `ClientConfig.logger`.

When the network comes back (from `connectivity_plus`), both screens call
`client.reconnectNow()`, so they don't wait for the next retry, which can
be up to 30 seconds away after a few failed attempts (`NetworkReconnector`
in `lib/mqtt_config.dart`). The network often changes more than once at
first (mobile data, then Wi-Fi), and the first attempt can fail; since
`bedaya_mqtt` 0.3.1 the client then retries after about a second, so one
call is enough.

On Android, an app in the background loses its network after a few seconds
even while the phone is online, so the connection drops (and the Device
shows offline). When the app comes back to the foreground no network event
comes, so both screens also call `reconnectNow()` on
`AppLifecycleState.resumed`.

## Platform setup

Already done in this repo; listed here because it's easy to miss in your own
app:

| Platform | Setting | Without it |
|---|---|---|
| Android | `INTERNET` permission in `android/app/src/main/AndroidManifest.xml` | Release builds can't connect. Debug builds still work, because Flutter adds `INTERNET` to the debug manifest, so the problem only shows up in release. |
| macOS | `com.apple.security.network.client` in both `macos/Runner/*.entitlements` | No network at all (app sandbox). |
| iOS | `NSMotionUsageDescription` in `ios/Runner/Info.plist` | `sensors_plus` may crash the app. |

The torch needs no permission.

### Plugins and where they work

| Plugin | Android | iOS | Linux | Windows | macOS |
|---|---|---|---|---|---|
| `battery_plus` | ✓ | ✓ | ✓ | ✓ | ✓ |
| `sensors_plus` | ✓ | ✓ | ✗ | ✗ | ✗ |
| `torch_light` | ✓ | ✓ | ✗ | ✗ | ✗ |
| `connectivity_plus` | ✓ | ✓ | ✓ | ✓ | ✓ |

On a desktop the Device screen shows the lamp but has no torch, and the
accelerometer is not available (`sensors_plus` logs a
`MissingPluginException`, which is harmless). On a computer without a
battery, `battery_plus` reports `0`.

## Project layout

| File | What's in it |
|---|---|
| [`lib/main.dart`](lib/main.dart) | App entry. |
| [`lib/device_page.dart`](lib/device_page.dart) | The **Device** screen. |
| [`lib/role_page.dart`](lib/role_page.dart) | First screen: pick Device or Controller. |
| [`lib/controller_page.dart`](lib/controller_page.dart) | The **Controller** screen. |
| [`lib/alarm.dart`](lib/alarm.dart) | `Alarm` and `alarmTopic`, our own typed topic with the offline queue. |
| [`lib/mqtt_config.dart`](lib/mqtt_config.dart) | Broker settings; `createPlaygroundClient` and `networkBack`, which tests replace; `NetworkReconnector`. |
| [`test/controller_page_test.dart`](test/controller_page_test.dart) | Controller tests against the in-memory broker. |
| [`api-notes.md`](api-notes.md) | What was missing, unclear or broken in `bedaya_mqtt` while building this app, for its next version. |

## Tests

```bash
flutter test
```

The Controller tests use `MemoryBroker` and `MemoryTransport` from
`package:bedaya_mqtt/testing.dart`: no network, no real broker. They check
that a device and its battery appear, that the relay switch sends the
command, shows the ack and follows the reported state, that a device which
loses its network (Last Will) shows offline, and that its retained relay
state is still shown then.

`testWidgets` runs on a fake clock. With `bedaya_mqtt` 0.3.0 the client
calls (`connect`, `publish`, `reportState`, `close`) are simply awaited, as
in the package's "Widget tests" section; then the tests pump the clock
(`settle`) so messages reach the screen. With 0.2.2 a plain `await` never
completed there, and every call needed a helper that pumped until it was
done.

The screens build their own client in `initState`; tests give them one that
talks to the in-memory broker by replacing `createPlaygroundClient`.
