import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:battery_plus/battery_plus.dart';
import 'package:bedaya_mqtt/bedaya_mqtt.dart';
import 'package:bedaya_playground/alarm.dart';
import 'package:bedaya_playground/mqtt_config.dart';
import 'package:flutter/material.dart';
import 'package:sensors_plus/sensors_plus.dart';
import 'package:torch_light/torch_light.dart';

class DevicePage extends StatefulWidget {
  const DevicePage({super.key, required this.title});

  final String title;

  @override
  State<DevicePage> createState() => _DevicePageState();
}

class _DevicePageState extends State<DevicePage> {
  int _counter = 0;
  int _batteryLevel = 0;
  List<double> _accelerometerValues = <double>[0, 0, 0];
  bool _accelerometerAvailable = true;
  StreamSubscription<AccelerometerEvent>? _accelerometerSubscription;
  StreamSubscription<int>? normalNumberSubscription;
  late int _normalNumber = 0;
  BedayaClient? deviceClient;
  DeviceEndpoint? _device;
  Timer? _telemetryTimer;
  StreamSubscription<Command>? _commandSubscription;
  NetworkReconnector? _networkReconnector;

  /// The relay's state, set by the `relay` command. Shown as a big lamp on
  /// every platform; on a phone it also drives the torch.
  bool _lampOn = false;
  String? _lastCommand;

  /// The last alarm raised here and what publish() did with it.
  String? _lastAlarm;
  DateTime? _lastShake;
  bool _batteryLowSent = false;

  @override
  void initState() {
    super.initState();
    _accelerometerSubscription = sensors.accelerometerEventStream().listen(
      (event) {
        setState(() {
          _accelerometerValues = <double>[event.x, event.y, event.z];
        });
        _checkShake(event);
      },
      onError: (Object error) {
        // No accelerometer on this device/platform (e.g. Linux desktop).
        setState(() {
          _accelerometerAvailable = false;
        });
      },
      cancelOnError: true,
    );
    normalNumberSubscription = generateNormalNumbers().listen((number) {
      setState(() {
        _normalNumber = number;
      });
    });
    deviceClient = createPlaygroundClient();
    _networkReconnector = NetworkReconnector(deviceClient!);

    deviceClient?.connectionStates.listen((state) {
      print('Connection state: $state');
    });

    clientConnect();
  }

  Future<void> clientConnect() async {
    // A different id on each platform, so phone and laptop don't share one.
    final deviceId = Platform.isAndroid ? 'phone-123' : 'laptop-123';
    final device = deviceClient?.asDevice(deviceId);
    _device = device;
    try {
      await deviceClient?.connect();
    } on ConnectionException catch (error) {
      // Thrown when close()/disconnect() is called while still retrying
      // (e.g. the screen was disposed), or when maxAttempts runs out.
      debugPrint('connect() failed: $error');
      return;
    }
    // The screen may have been disposed while connect() was waiting.
    if (!mounted) return;

    debugPrint('connect() finished');

    // Once after connecting: the lamp starts off. The state is retained, so
    // this also corrects a controller that still shows an old "on" from
    // before this screen was closed.
    await _reportState();

    _commandSubscription = device?.commands.listen(_handleCommand);

    _telemetryTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => _publishTelemetry(),
    );
  }

  /// Answers every command with an ack, also a failed one: without an ack
  /// the controller's send() waits until its timeout.
  Future<void> _handleCommand(Command command) async {
    final device = _device;
    if (device == null) return;
    debugPrint('device got: ${command.name} ${command.params}');

    if (command.name != 'relay') {
      await device.ack(command, error: 'unknown command: ${command.name}');
      return;
    }
    final on = command.params['on'];
    if (on is! bool) {
      await device.ack(command, error: 'relay needs a bool "on" param');
      return;
    }

    // The on-screen lamp always follows the command; the torch only exists
    // on phones (torch_light supports Android and iOS only).
    String? error;
    if (Platform.isAndroid || Platform.isIOS) {
      try {
        on ? await TorchLight.enableTorch() : await TorchLight.disableTorch();
      } on Exception catch (e) {
        error = 'torch: $e';
      }
    }
    if (mounted) {
      setState(() {
        _lampOn = on;
        _lastCommand =
            'relay ${on ? 'on' : 'off'}${error == null ? '' : ' (torch failed)'}';
      });
    }
    // Report the new state before the ack (see reportState docs), so a
    // controller that gets the ack already has the state.
    await _reportState();
    await device.ack(command, error: error);
  }

  /// Reports the device's whole state on `{deviceId}/state` (retained).
  /// Call it after every change and once after connecting.
  Future<void> _reportState() async {
    final device = _device;
    if (device == null) return;
    try {
      final result = await device.reportState(DeviceState({'relay': _lampOn}));
      debugPrint('state relay=$_lampOn: $result');
    } on Exception catch (error) {
      debugPrint('state failed: $error');
    }
  }

  /// A shake is a jolt well above gravity (about 9.8 m/s² at rest). At
  /// most one alarm every 3 s, because one shake gives many readings.
  void _checkShake(AccelerometerEvent event) {
    final strength = sqrt(
      event.x * event.x + event.y * event.y + event.z * event.z,
    );
    if (strength < 25) return;
    final now = DateTime.now();
    if (_lastShake != null && now.difference(_lastShake!).inSeconds < 3) {
      return;
    }
    _lastShake = now;
    _raiseAlarm('shake', 'shaken (${strength.toStringAsFixed(0)} m/s²)');
  }

  /// Publishes an alarm on our own topic. While offline it is queued
  /// (`alarmTopic` uses `OfflinePolicy.queue`) and sent after the
  /// reconnect, so the log says `queued`, not `dropped` like telemetry.
  Future<void> _raiseAlarm(String kind, String message) async {
    final device = _device;
    if (device == null) return;
    final alarm = Alarm(kind: kind, message: message);
    String what;
    try {
      final result = await device.publish(alarmTopic, alarm);
      what = switch (result) {
        PublishResult.sent => 'sent',
        PublishResult.queued => 'queued (offline), sent after reconnect',
        PublishResult.dropped => 'dropped',
      };
    } on Exception catch (error) {
      what = 'failed: $error';
    }
    debugPrint('alarm $kind: $what');
    if (mounted) setState(() => _lastAlarm = '$kind: $what');
  }

  Future<void> _publishTelemetry() async {
    final device = _device;
    if (device == null) return;
    try {
      final level = await battery.batteryLevel;
      // Once when it drops below 20%, again only after it went back above
      // 25%. Level 0 means "no battery" (a laptop), not empty.
      if (level > 0 && level < 20 && !_batteryLowSent) {
        _batteryLowSent = true;
        unawaited(_raiseAlarm('battery_low', 'battery at $level%'));
      } else if (level >= 25) {
        _batteryLowSent = false;
      }
      // Readings only. The relay is state, not a reading: see _reportState.
      // A flat object of numbers, booleans and strings, so the controller
      // reads each with number(), flag() or text().
      final readings = <String, Object?>{'battery': level};
      try {
        final batteryState = await battery.batteryState;
        readings['charging'] = batteryState == BatteryState.charging; // bool
        readings['batteryState'] = batteryState.name; // e.g. "discharging"
      } on Exception catch (error) {
        // Left out where it can't be read, like the accelerometer below.
        debugPrint('battery state not available: $error');
      }
      // Only where sensors_plus works (see the plugins table); elsewhere it
      // reads 0, 0, 0, which would look like a real value.
      if (_accelerometerAvailable && (Platform.isAndroid || Platform.isIOS)) {
        double round(double v) => (v * 100).roundToDouble() / 100;
        readings['accelX'] = round(_accelerometerValues[0]);
        readings['accelY'] = round(_accelerometerValues[1]);
        readings['accelZ'] = round(_accelerometerValues[2]);
      }
      final result = await device.publish(
        BedayaTopics.telemetry,
        Telemetry(readings),
      );
      // publish() says what it did with the message. Telemetry is
      // OfflinePolicy.drop, so offline it is `dropped`, never `queued`.
      final what = switch (result) {
        PublishResult.sent => 'sent',
        PublishResult.queued => 'queued (offline)',
        PublishResult.dropped => 'dropped (offline)',
      };
      debugPrint('telemetry $what: $readings');
    } on Exception catch (error) {
      debugPrint('telemetry failed: $error');
    }
  }

  @override
  void dispose() {
    _telemetryTimer?.cancel();
    _commandSubscription?.cancel(); // no new commands while shutting down
    _networkReconnector?.cancel();
    _accelerometerSubscription?.cancel();
    normalNumberSubscription?.cancel();
    // dispose can't wait, so the steps that must happen in order run in a
    // helper that isn't awaited (README "Using in Flutter → A device
    // screen").
    unawaited(_shutDown());
    super.dispose();
  }

  /// Turns the lamp off, tells the broker, then closes the client.
  ///
  /// Without the report, the broker would keep the last state (maybe
  /// `{"relay": true}`) next to `{"online": false}`, and a controller would
  /// show an offline device whose lamp looks on. `close()` doesn't send it
  /// for us: it doesn't wait for messages on their way.
  Future<void> _shutDown() async {
    final device = _device;
    final client = deviceClient;
    if (_lampOn && (Platform.isAndroid || Platform.isIOS)) {
      // Don't leave the torch on after leaving the Device screen.
      try {
        await TorchLight.disableTorch();
      } on Exception catch (_) {}
    }
    _lampOn = false; // no setState: the screen is gone
    // Only while connected: offline it would only be queued, and close()
    // drops the queue (README "Shutting down").
    if (device != null && client?.connectionState is Connected) {
      try {
        // Wait for the broker, but not forever on a dead link.
        final result = await device
            .reportState(DeviceState({'relay': false}))
            .timeout(const Duration(seconds: 2));
        debugPrint('shutdown: state relay=false: $result');
      } on TimeoutException {
        // The broker keeps the old state; `online: false` says it's old.
        debugPrint('shutdown: state not confirmed in 2 s');
      } on Exception catch (error) {
        debugPrint('shutdown: state failed: $error');
      }
    }
    await client?.close();
  }

  void _incrementCounter() {
    setState(() {
      _counter++;
    });
  }

  Battery battery = Battery();
  SensorsPlatform sensors = Sensors();

  Future<int> getBatteryLevel() async {
    final level = await battery.batteryLevel;
    return level;
  }

  Stream<int> generateNormalNumbers() async* {
    while (true) {
      await Future.delayed(const Duration(seconds: 1));
      int randomNumber = (DateTime.now().millisecondsSinceEpoch % 100);
      yield randomNumber;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        // TRY THIS: Try changing the color here to a specific color (to
        // Colors.amber, perhaps?) and trigger a hot reload to see the AppBar
        // change color while the other colors stay the same.
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
        // Here we take the value from the MyHomePage object that was created by
        // the App.build method, and use it to set our appbar title.
        title: Text(widget.title),
      ),
      body: Center(
        child: Column(
          mainAxisAlignment: .center,
          children: [
            Icon(
              _lampOn ? Icons.lightbulb : Icons.lightbulb_outline,
              size: 120,
              color: _lampOn ? Colors.amber : Colors.grey,
            ),
            Text(
              _lastCommand ?? 'Lamp ${_lampOn ? 'on' : 'off'}',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              // For the laptop (no accelerometer) and for tests: shaking is
              // the phone's way.
              onPressed: () => _raiseAlarm('test', 'test alarm'),
              icon: const Icon(Icons.warning_amber),
              label: const Text('Send test alarm'),
            ),
            if (_lastAlarm != null) Text('Last alarm: $_lastAlarm'),
            const SizedBox(height: 24),
            const Text('You have pushed the button this many times:'),
            Text(
              '$_counter',
              style: Theme.of(context).textTheme.headlineMedium,
            ),
            FilledButton(
              child: const Text('Get Battery Level'),
              onPressed: () async {
                final level = await getBatteryLevel();
                setState(() {
                  _batteryLevel = level;
                });
                debugPrint('Battery Level: $_batteryLevel%');
              },
            ),
            Text(
              'Battery Level: $_batteryLevel%',
              style: Theme.of(context).textTheme.headlineSmall,
            ),

            Text(
              _accelerometerAvailable
                  ? 'Accelerometer: x=${_accelerometerValues[0]}, y=${_accelerometerValues[1]}, z=${_accelerometerValues[2]}'
                  : 'Accelerometer: not available',
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            Text(
              'Normal Number: $_normalNumber',
              style: Theme.of(context).textTheme.headlineSmall,
            ),
          ],
        ),
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: _incrementCounter,
        tooltip: 'Increment',
        child: const Icon(Icons.add),
      ),
    );
  }
}
