# bedaya_mqtt: notes from building bedaya_playground

What was missing, confusing, undocumented or broken while using the
package in a real Flutter app. Each entry becomes an issue or a change for
the next version. Newest at the top. Format: see `CLAUDE.md`.

## Plan for 0.3.0

15 findings: 1 bug, 6 undocumented, 2 confusing, 6 missing. Grouped by
the kind of change, in the suggested order. Each item links to its entry
below. Groups 1–4 are released in 0.3.0; group 5 was found after it.

### Checked in the app with 0.3.0

| Item | Result |
|---|---|
| `close()` on the fake clock (group 1) | ✓ Fixed. `tester.runAsync` removed; the tests now `await client.close()` directly (and every other client call too, see the group 2 row). 10 tests pass, repeatedly. |
| Device state (group 4) | ✓ The Device reports `{"relay": …}` after connecting and before each ack (phone, real broker). The Controller's switch follows `DeviceInfo.state`, also for an offline device (test). |
| `PublishResult` (group 4) | ✓ Phone with Wi-Fi off: telemetry logs `dropped (offline)` from the result, no `connectionState` check. |
| `DeviceInfo.lastTelemetry` (group 3) | ✓ The Controller's own telemetry subscription is gone; battery comes from the registry. |
| `ConnectionException` message (group 3) | ✓ Seen on the phone: `Broker at broker.hivemq.com:1883 did not answer CONNECT within 5s`. |
| `forgetDevice` (group 3) | ✓ The Controller has a bin icon on offline devices; after it the device leaves the list through `changes` (test, `MemoryBroker`). On `broker.hivemq.com` (script, same call): completed in about 0.2 s, a listening registry dropped the id at once, nothing retained was left for it, and the same id came back when a device connected with it again. From the app's bin icon on the phone: state then status cleared in about 0.2 s, the list updated through `changes`, other devices untouched. |
| `reconnectNow` (group 3) | ✓ in a test: with a 30 s retry delay, the Controller reconnects at once after a "network back" event (`connectivity_plus` is replaced in tests). On the phone it starts the attempt at once, but that attempt can fail while the network is still changing (tested over USB adb: connected 4.6 s after the network was back thanks to the app's 2 s retry, instead of about 32 s). Also called on `AppLifecycleState.resumed` (see the background entry in group 5): on the phone, back in the foreground after Android had cut the network, it connected in 3.9 s instead of about 28 s. See [the group 5 entry](#reconnectnow-from-a-network-event-is-often-too-early-then-the-client-waits-maxdelay-again). |
| The docs in group 2 | ✓ All five are in the 0.3.0 README: "Using in Flutter" (platform setup, a screen with a client, widget tests), "Shutting down", the `retryFirstConnect` table in "Reconnect" (with `close()` in the Errors table), the `connectionState` getter, `PublishResult.dropped`, and "The broker remembers every device id" with `lastSeen == null`. Checked the widget test claims with a throwaway test: a plain `await` of `connect`, `publish`, `send` and `close` now completes in `testWidgets`, also for a client created in `setUp` (in 0.2.2 neither did). The app's tests now use plain `await` everywhere; the pump-until-done helper is gone. Small gap: "All devices at once" lists the topics the registry listens to as status, telemetry and command ack, without `state` (the `DeviceRegistry` doc comment includes it). |
| `Telemetry.flag/text` (group 3) | ✓ The Device sends `charging` (bool) and `batteryState` (string) next to `battery` and `accelX/Y/Z`; the Controller reads them with `flag`, `text` and `number` (phone, real broker, and a script: each getter returns its type, and `null` for a reading of another type). A test sends `"charging": 1` and `"batteryState": 3`: both read as `null`, so nothing is shown for them. |

### 1. Fix first: the bug

| Item | Change |
|---|---|
| [close() never completes on a widget test's fake clock](#close-never-completes-on-a-widget-tests-fake-clock) | Find what `close()` waits on; add a `fakeAsync` regression test. Blocks clean Flutter widget tests. |

### 2. Docs only (no API change; could ship early as 0.2.3)

Most of these fit in one new README section, **"Using in Flutter"**:
platform setup, a full `initState`/`dispose` example, and widget tests.

| Item | What to write |
|---|---|
| [Flutter platform setup](#flutter-platform-setup-for-network-access-is-not-mentioned) | Android `INTERNET` (debug hides it), macOS `network.client`. |
| [How to shut down a client](#how-to-shut-down-a-client-is-not-in-the-readme) | `close()` vs `disconnect()`, and `close()` in `dispose`. |
| [What `await connect()` does with `retryFirstConnect`](#what-await-connect-does-with-retryfirstconnect-is-not-documented) | Waits until connected (maybe forever); throws after `maxAttempts` and after `close()`; add `close()` to the Errors table; don't await it in `initState`. |
| [The testing helpers don't cover Flutter widget tests](#the-testing-helpers-dont-cover-flutter-widget-tests) | A `testWidgets` example: inject the client, pump instead of await, create clients in the test body. (A `pumpUntilDone` helper can't live in `testing.dart` without depending on `flutter_test`, so document the pattern instead.) |
| Parts of the API entries below | `client.connectionState` (sync getter) in "Connection state"; whether `OfflinePolicy.drop` reports to `client.errors`; that the broker remembers device ids and `lastSeen == null` means "old retained status only"; what `DeviceRegistry` keeps. |

### 3. Small API additions (non-breaking)

| Item | Addition |
|---|---|
| [ConnectionException shows the inner library's message](#connectionexception-shows-the-inner-librarys-message) | The package's own message (`broker did not answer CONNECT within 5s`), inner exception as the cause. Also a neutral message when `close()` interrupts `connect()`. |
| [DeviceRegistry sees telemetry but doesn't keep it](#deviceregistry-sees-telemetry-but-doesnt-keep-it) | `DeviceInfo.lastTelemetry`. |
| [No way to forget a device](#no-way-to-forget-a-device-old-ids-stay-on-the-broker-forever) | `client.forgetDevice(id)`; registry drops a device when its status is cleared. |
| [No way to retry right away](#no-way-to-retry-right-away-when-the-network-comes-back) | `client.reconnectNow()`. |
| From the relay entry | `Telemetry.flag(name)` / `Telemetry.text(name)` next to `number()`. |

### 4. Design changes (decide before coding)

| Item | Why it needs a decision |
|---|---|
| [`Command.relay` has no built-in way to read the relay state](#commandrelay-is-built-in-but-theres-no-built-in-way-to-read-the-relay-state) | Changes the **contract** (`contract.yaml`), so firmware is affected too. Suggested: a retained `{deviceId}/state` topic plus `DeviceInfo.relay`. |
| [publish() can't tell the caller that a message was dropped](#publish-cant-tell-the-caller-that-a-message-was-dropped) | Changing `Future<void>` to `Future<PublishResult>` doesn't break callers that ignore the result, but does break anyone who implements or mocks `publish`. The docs part (group 2) can ship without it. |

### 5. Found after 0.3.0 (while moving the app to it)

| Item | Type | Change |
|---|---|---|
| [What happens when Android blocks a background app's network](#what-happens-when-android-blocks-a-background-apps-network-is-not-documented) | undocumented | Docs ("Using in Flutter"): background apps lose the network while Wi-Fi works; no network event comes; call `reconnectNow()` on `AppLifecycleState.resumed`. |
| [`reconnectNow()` from a network event is often too early](#reconnectnow-from-a-network-event-is-often-too-early-then-the-client-waits-maxdelay-again) | missing | When an attempt started by `reconnectNow()` fails, retry after `initialDelay`, not `maxDelay`; in the docs, warn that network events come in a burst and the first attempt may fail. |
| [The Offline queue table says commands "fail"](#the-offline-queue-table-says-commands-fail-but-send-waits-for-the-connection) | confusing | Docs: in the table, say that `send()` waits for the connection within its timeout; suggest disabling the UI while not `Connected`. |
| [What a device should report when it shuts down](#what-a-device-should-report-when-it-shuts-down-is-not-documented) | undocumented | Docs: report the final state before `close()`; whether `close()` sends pending QoS 1 messages; how to do it from `dispose`. |

### What worked as documented

Tested on a phone (Android) and a laptop (Linux) against `broker.hivemq.com`,
and with `MemoryBroker`. No surprises in:

- connect, reconnect with backoff (timings matched the README), and restoring
  subscriptions after a reconnect;
- `asDevice` before `connect`, Last Will on a lost connection, `offline` on
  `close()`;
- retained status filling `client.devices` right after connecting;
- `OfflinePolicy.drop` for telemetry while offline;
- `send()` with ack, failed ack (`error`), and `CommandTimeoutException` after
  10 s, with a clear message;
- `MemoryBroker`: wildcards, retained messages, Last Will with `drop()`.

## Findings

<!-- Example:
### Waiting for the connection in a widget
- Type: missing
- Where: BedayaClient
- What happened: needed "wait until connected" in initState, had to filter connectionStates by hand.
- Suggestion: add client.whenConnected.
-->

### What happens when Android blocks a background app's network is not documented
- Type: undocumented
- Where: README "Using in Flutter" / BedayaClient.reconnectNow (0.3.0)
- What happened: on the phone (Android, MIUI), opening the system Settings put the app in the background. About half a minute later the connection dropped (`connection lost`), and every attempt failed with `Failed host lookup: 'broker.hivemq.com'`, although the Wi-Fi was connected and validated. `dumpsys netpolicy` showed the app's uid with `blocked=APP_BACKGROUND`: Android cuts the network of apps in the background. No `connectivity_plus` event came (the phone's network didn't change), so `reconnectNow()` was never called. When the app came back to the foreground, the client didn't try at once: it waited for its next scheduled attempt (10 s here, up to `maxDelay`, 30 s). This first looked like a bug in the network handling; it took `dumpsys` to find the cause.
- Suggestion: in "Using in Flutter", say that on Android a background app can lose the network even while the phone is online (and the Last Will then marks the device offline), that no network event comes when it is foregrounded again, and show calling `reconnectNow()` from `AppLifecycleListener(onResume: ...)`. Maybe mention it in the `reconnectNow` doc comment next to the `connectivity_plus` example. "Shutting down" suggests `disconnect()` while the app is in the background; say there that on Android the network may go anyway, so reconnecting on resume matters either way.

### `reconnectNow()` from a network event is often too early; then the client waits `maxDelay` again
- Type: missing
- Where: BedayaClient.reconnectNow / ReconnectPolicy (0.3.0)
- What happened: following the `reconnectNow` doc comment, the app calls it from `connectivity_plus`'s `onConnectivityChanged`. Tested on the phone over USB adb, with the app in the foreground the whole time: Wi-Fi and mobile data off for 75 s (the wait had reached 30 s), then both on. Mobile data came up first and sent an event; `reconnectNow()` started an attempt at once (`-> true`). The Wi-Fi then came up and sent a second event, and the attempt failed with `Network is unreachable` while the phone switched networks. The client then scheduled the next attempt `in 0:00:30`. With only the client's own retries, the app would have stayed offline about 32 s after the network was back; the app's own retry 2 s after the second event connected it after 4.6 s. So one early attempt per event is not enough: the network often changes more than once in the first seconds, and a failed `reconnectNow()` attempt puts the client back on `maxDelay`.
- Earlier tests showed `Failed host lookup` for minutes after the network came back, but there the app was in the background (Wi-Fi toggled from Settings), and Android blocks the network of background apps (`blocked=APP_BACKGROUND` in `dumpsys netpolicy`). That case is not this finding.
- Suggestion: when an attempt started by `reconnectNow()` fails, schedule the next one after `initialDelay` (or restart the backoff) instead of continuing at `maxDelay`: the app just said the network is likely back. In the `reconnectNow` docs, warn that network events often come in a burst (mobile data, then Wi-Fi) and that the first attempt may fail, and show a retry (call it again after a few seconds while not `Connected`).

### The Offline queue table says commands "fail", but send() waits for the connection
- Type: confusing
- Where: README "Offline queue" table / Device.send (0.3.0)
- What happened: the public broker was slow to answer CONNECT, and the Controller was still reconnecting when the relay switch was tapped. The first command seemed to hang for many seconds; it went out only once the client connected (the device then answered in about 160 ms). A script confirmed it: `send()` while `Reconnecting` logs `offline: .../command waits up to 0:00:09.98 for the connection` and throws `CommandTimeoutException` after 10 s if the connection doesn't come. That is what the `send()` doc comment and the sentence under the table say, but the table itself lists `command` under `fail` ("`publish` throws `ConnectionException`"), so a reader of the table expects `send()` to fail at once while offline. Nothing tells the app that the command is waiting for the connection, not for the device.
- Suggestion: in the table's `fail` row, add that `send()` doesn't throw at once but waits for the connection within its timeout. In "Using in Flutter", suggest disabling command buttons (or showing "waiting for connection") while `connectionState` isn't `Connected`. Maybe log the wait at `info` rather than `debug`, since it explains a delay the user can see.

### What a device should report when it shuts down is not documented
- Type: undocumented
- Where: DeviceEndpoint.reportState / BedayaClient.close (0.3.0)
- What happened: with 0.3.0 the Device screen reports `{"relay": ...}` after connecting and after every command (tested on the phone: the state arrives before the ack, and is retained). Then the screen was closed with the lamp on. Its `dispose` turns the torch off and calls `close()`, but the broker kept `{"relay":true}` while the status went `{"online":false}`, so a controller sees an offline device whose relay is "on" although it is off. The README says to check `online` to know whether the state is current, which covers a device that lost its network. It doesn't say what a device that shuts down on purpose and changes its state while doing so (torch off, relay released) should do: report the new state before `close()`? And does `close()` wait for a `reportState` (or any publish) that is still in flight, or can it cut it off? In Flutter this matters more, because `dispose` can't await, so the app can only start `reportState` and then `close()` without waiting.
- Suggestion: in "Device state" and "Shutting down", say what a device should report before it closes on purpose, and whether `close()` sends pending QoS 1 messages first. If it doesn't, document the order (`await me.reportState(...)` then `await client.close()`) and how to do it from a widget's `dispose` (for example from a `close` helper that is not awaited by `dispose` itself).

### close() never completes on a widget test's fake clock
- Type: bug
- Status: fixed in 0.3.0, checked in the app's tests.
- Where: BedayaClient.close (with MemoryTransport, inside `testWidgets`)
- What happened: in a Flutter widget test (fake clock), `connect()` completes once the test pumps the clock, but `close()` never does, even after pumping 5 fake seconds. Reproduced with a bare client (`BedayaClient(ClientConfig(host: 'memory'), transport: MemoryTransport(MemoryBroker()))`), with and without `asDevice`, and no other clients. It only completes on the real clock (`tester.runAsync(client.close)`). So `close()` seems to wait on something that is not a timer or microtask driven by the zone (not checked in the source; found from the outside only). A screen that calls `close()` in `dispose` can't await it in a test, and a test that awaits it hangs until the test timeout.
- Suggestion: find what `close()` waits on and make it complete under `FakeAsync` (or document why it can't). Add a regression test that runs `connect()` and `close()` inside `fakeAsync`.

### The testing helpers don't cover Flutter widget tests
- Type: undocumented
- Where: README "Testing your code" / `package:bedaya_mqtt/testing.dart`
- What happened: the examples use a plain Dart `test()`. In Flutter, screens are tested with `testWidgets`, which runs on a fake clock: a plain `await client.connect()` in the test body never completes, because the client's work only moves forward when the test pumps the clock. Clients created in `setUp` also didn't move when the test pumped. Writing the playground's Controller tests needed a helper that pumps until each client call is done, creating every client inside the test body, `tester.runAsync` for `close()` (see the bug above), and a way to hand the screen a client (the screen builds its own in `initState`, so the app had to add a replaceable factory).
- Suggestion: add a Flutter section to "Testing your code" with a full `testWidgets` example: inject the client, pump instead of awaiting, close the clients so no timers are left. Maybe ship a small helper (for example `pumpUntilDone(tester, future)`) or explain why the client needs the clock pumped.

### `Command.relay` is built in, but there's no built-in way to read the relay state
- Type: missing
- Where: Command.relay / contract (telemetry, status) / DeviceInfo
- What happened: the controller showed its switch from the last acked command. Then the phone's Device screen was closed (torch off, device offline), the laptop sent `relay off` (timed out, as documented: commands are never queued), and the screen was opened again with the lamp off, while the controller still showed "on". The fix was for the device to report its real state, so the app added `'relay': _lampOn` to its telemetry and the controller reads that. That still leaves a gap: telemetry is not retained, so a controller that starts while the device is offline gets no telemetry at all and can't know the relay state (tested on the phone: a fresh controller saw only the retained `{"online":false}` status, then timed out on `relay off`). But that key is the app's own invention: the README says every Bedaya board understands `relay`, yet the contract says nothing about how a board reports whether its relay is on, so firmware and controllers will each pick their own way. Small related gap: `Telemetry` has `number()` but no typed getter for booleans or strings, so the controller reads `telemetry['relay']` and checks `is bool` itself.
- Suggestion: define the relay state in the contract, preferably a retained `{deviceId}/state` topic (retained, so a controller that starts while the device is offline still learns the last known state; a `relay` key in telemetry can't do that), and expose it (for example `DeviceInfo.relay`). In the README, explain "the device is the source of truth" vs. desired state, and that a controller should show the reported state, not the last command. Add `Telemetry.flag(name)` / `Telemetry.text(name)` next to `number()`.

### DeviceRegistry sees telemetry but doesn't keep it
- Type: missing
- Where: DeviceRegistry / DeviceInfo (`client.devices`)
- What happened: the controller lists devices from `client.devices` and wants to show each one's battery. The registry already receives every telemetry message (it updates `lastSeen` from them), but `DeviceInfo` has no field for the values. So the app needed a second wildcard subscription, `client.subscribe(BedayaTopics.telemetry)`, read the id from `message.params['deviceId']`, and keep its own `Map<String, Telemetry>` in step with the registry's map. Every telemetry message is now handled twice.
- Suggestion: add `Telemetry? lastTelemetry` (and maybe its time) to `DeviceInfo`, so a device list can be built from `client.devices.changes` alone. Mention in "All devices at once" what the registry keeps and what it doesn't.

### publish() can't tell the caller that a message was dropped
- Type: missing
- Where: DeviceEndpoint.publish / BedayaClient.publish, OfflinePolicy.drop, client.errors
- What happened: with the Wi-Fi off, every telemetry publish was thrown away (`[debug] offline: dropped .../telemetry` in the logger), as the Offline queue table says ("`publish` completes normally"). But `publish()` returns `Future<void>`, so the app's own log printed "telemetry sent" for every dropped reading; only the logger knew. To log it correctly the app had to read `client.connectionState` before publishing, which can race with a disconnect. Also unclear: the README says "A dropped message is reported on `client.errors` as a `MessageDroppedException`", but that sentence sits under the queue settings (full queue, TTL), so it's not clear whether `OfflinePolicy.drop` drops are reported there too.
- Suggestion: make `publish()` return an outcome (for example `PublishResult.sent / queued / dropped`), or at least say in the README whether `OfflinePolicy.drop` drops show up on `client.errors`. Also mention the synchronous `client.connectionState` getter in the Connection state section (it exists but the README only shows `connectionStates`).

### No way to forget a device; old ids stay on the broker forever
- Type: missing
- Where: BedayaTopics.status (retained) / DeviceRegistry (`client.devices`)
- What happened: after changing the device id from `flutter-device-123` to `phone-123`/`laptop-123`, `mosquitto_sub` still got `example-app-123/flutter-device-123/status {"online":false}`. The status is retained (the Topics table says so, which is good), so every id ever used stays on the broker and will show up in `client.devices` as an offline device. The README doesn't mention this, and the package has no way to remove a device. The only clue is in the `DeviceInfo.lastSeen` doc comment: it is `null` when only the retained status is known, "which may be old". It is also not documented what `client.devices` does when the retained status is cleared with an empty retained message (does the device disappear, or does it end up as a `DecodeException` on `client.errors`?).
- Suggestion: add a way to forget a device, for example `client.forgetDevice(id)` that publishes an empty retained message on its status topic, and make `DeviceRegistry` drop a device when its status is cleared. In the README, say that ids are remembered by the broker, and that `lastSeen == null` means "only an old retained status is known".

### What `await connect()` does with `retryFirstConnect` is not documented
- Type: undocumented
- Where: BedayaClient.connect / ClientConfig.retryFirstConnect
- What happened: the README only says `retryFirstConnect` retries the first connect. Tested on Linux with the network off at start: `await connect()` kept waiting through 5 failed attempts (about 35 seconds) and completed only after `Connected()`. Not documented: (1) that `connect()` waits until connected, (2) that with the default `ReconnectPolicy` (no `maxAttempts`) this wait can last forever, (3) what happens when `maxAttempts` runs out, (4) what happens to the pending `connect()` when `close()` is called (the Errors table only mentions `disconnect()`).
- Tested (3) and (4) with a small script against `127.0.0.1:1` (every attempt refused): when `maxAttempts` runs out, `connect()` throws `ConnectionException` with the last attempt's cause and the state becomes `Failed`. When `close()` is called while waiting, `connect()` throws `ConnectionException: disconnect() was called before the connect completed` and the state becomes `Disconnected`, the same as `disconnect()`. Both behaviours are sensible; only the docs are missing. Small detail: the message says `disconnect()` even when `close()` was called.
- Suggestion: in the Reconnect section, say that `connect()` completes only when connected, that it may never complete with the default policy, that it throws `ConnectionException` after `maxAttempts` (state `Failed`) and after `close()`/`disconnect()`. Add `close()` to the Errors table row for `connect()`, and use a neutral message ("the client was closed or disconnected before the connect completed"). Show a Flutter example that doesn't block on it (start `connect()` without awaiting in `initState`, catch `ConnectionException`, show `connectionStates`).

### No way to retry right away when the network comes back
- Type: missing
- Where: BedayaClient / ReconnectPolicy
- What happened: after a few failed attempts the delay reaches `maxDelay` (30s). When the network came back right after a failed attempt, the client waited about 30 seconds before trying again. A Flutter app often knows the network is back (for example from `connectivity_plus`), but can't tell the client.
- Suggestion: add something like `client.reconnectNow()` that skips the current wait and tries at once (a no-op when connected or connecting), and mention it in the Reconnect section.

### ConnectionException shows the inner library's message
- Type: confusing
- Where: ConnectionException (during reconnect)
- What happened: when the broker didn't answer CONNECT in time, the logger printed `reconnect #6 failed (ConnectionException: Could not connect to broker.hivemq.com:1883 (mqtt-client::NoConnectionException: The maximum allowed connection attempts ({1}) were exceeded. The broker is not responding to the connection request message (Missing Connection Acknowledgement?))`. It names the internal `mqtt-client` library, has an unfilled `{1}` placeholder, and says the maximum attempts were exceeded while the client was only at attempt 6 and kept retrying.
- Suggestion: map this case to the package's own message, for example `broker did not answer CONNECT within 5s`, and keep the inner exception only as the cause.

### How to shut down a client is not in the README
- Type: undocumented
- Where: README / BedayaClient (`close()`, `disconnect()`)
- What happened: in a Flutter app the client has to be shut down in `dispose`, but the README never mentions `close()` or `disconnect()`. Both exist in the API docs; only their doc comments explain that `close()` also closes every stream and the client can't be used after, while `disconnect()` only stops the connection.
- Suggestion: add a short "Shutting down" section (or a line in Quick start) showing `await client.close()`, when to use `disconnect()` instead, and a Flutter `initState`/`dispose` example.

### Flutter platform setup for network access is not mentioned
- Type: undocumented
- Where: README (Flutter usage)
- What happened: a Flutter app needs the `INTERNET` permission in the main Android manifest and `com.apple.security.network.client` in both macOS entitlements files, or it can't reach the broker. Debug builds on Android work without it (Flutter adds `INTERNET` to the debug manifest), so the failure only shows up in a release build, which makes it easy to miss.
- Suggestion: add a short "Using in Flutter" section to the README listing the Android permission and the macOS entitlement, with a note that Android debug builds hide the problem.
