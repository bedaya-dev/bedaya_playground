
import 'dart:async';
import 'dart:io';

import 'package:battery_plus/battery_plus.dart';
import 'package:bedaya_mqtt/bedaya_mqtt.dart';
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

  /// The relay's state, set by the `relay` command. Shown as a big lamp on
  /// every platform; on a phone it also drives the torch.
  bool _lampOn = false;
  String? _lastCommand;

  @override
  void initState() {
    super.initState();
    _accelerometerSubscription = sensors.accelerometerEventStream().listen(
      (event) {
        setState(() {
          _accelerometerValues = <double>[event.x, event.y, event.z];
        });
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
    await device.ack(command, error: error);
    // Report the new state right away instead of waiting up to 5s for the
    // next telemetry, so the controller's switch updates at once.
    await _publishTelemetry();
  }

  Future<void> _publishTelemetry() async {
    final device = _device;
    if (device == null) return;
    try {
      final level = await battery.batteryLevel;
      // publish() completes normally even when telemetry is dropped offline
      // (OfflinePolicy.drop), so check the state to log what really happened.
      final online = deviceClient?.connectionState is Connected;
      // `relay` reports the lamp's real state. The controller shows this,
      // not the last command it sent: a command sent while this screen was
      // closed never arrives, and the lamp starts off when it opens again.
      await device.publish(
        BedayaTopics.telemetry,
        Telemetry({'battery': level, 'relay': _lampOn}),
      );
      debugPrint(
        online
            ? 'telemetry sent: battery=$level relay=$_lampOn'
            : 'telemetry dropped (offline): battery=$level relay=$_lampOn',
      );
    } on Exception catch (error) {
      debugPrint('telemetry failed: $error');
    }
  }

  @override
  void dispose() {
    _telemetryTimer?.cancel();
    _commandSubscription?.cancel();
    if (_lampOn && (Platform.isAndroid || Platform.isIOS)) {
      // Don't leave the torch on after leaving the Device screen.
      TorchLight.disableTorch().catchError((Object _) {});
    }
    _accelerometerSubscription?.cancel();
    normalNumberSubscription?.cancel();
    deviceClient?.close();
    super.dispose();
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
