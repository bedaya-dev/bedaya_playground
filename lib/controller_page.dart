import 'dart:async';

import 'package:bedaya_mqtt/bedaya_mqtt.dart';
import 'package:flutter/material.dart';

import 'mqtt_config.dart';

/// Watches the devices and (later) sends them commands.
///
/// Step 3b: connect and show the connection state. No `asDevice` here: the
/// controller is not a device.
/// Step 3c: list every device under the prefix with online/offline and
/// last seen, from `client.devices`.
/// Step 3d: show each device's latest telemetry (battery) next to it.
/// Step 4: a relay switch per device that sends `Command.relay(on:)` and
/// shows the ack, the failure, or the timeout.
class ControllerPage extends StatefulWidget {
  const ControllerPage({super.key});

  @override
  State<ControllerPage> createState() => _ControllerPageState();
}

class _ControllerPageState extends State<ControllerPage> {
  late final BedayaClient _client;
  StreamSubscription<MqttConnectionState>? _stateSubscription;
  MqttConnectionState? _state;
  StreamSubscription<Map<String, DeviceInfo>>? _devicesSubscription;
  Map<String, DeviceInfo> _devices = const {};

  // The registry sees every telemetry message (it updates lastSeen from
  // them) but doesn't keep the values, so keep the latest one per device here.
  StreamSubscription<TopicMessage<Telemetry>>? _telemetrySubscription;
  final Map<String, Telemetry> _telemetry = {};

  /// Result of the last relay command per device, shown under it.
  final Map<String, String> _relayResult = {};
  final Set<String> _sending = {};

  @override
  void initState() {
    super.initState();
    _client = createPlaygroundClient();
    _stateSubscription = _client.connectionStates.listen((state) {
      setState(() => _state = state);
    });

    // `changes` sends the full map after every change. Start from the current
    // snapshot too, in case it doesn't replay what is already known.
    final registry = _client.devices;
    _devices = registry.devices;
    _devicesSubscription = registry.changes.listen((all) {
      debugPrint('devices changed: ${all.values.join(', ')}');
      setState(() => _devices = all);
    });

    // One wildcard subscription for all devices: `{prefix}/+/telemetry`.
    // The device id comes from the topic, in `params['deviceId']`.
    _telemetrySubscription = _client.subscribe(BedayaTopics.telemetry).listen((
      message,
    ) {
      final id = message.params['deviceId'];
      if (id == null) return;
      setState(() => _telemetry[id] = message.value);
    });

    _connect();
  }

  Future<void> _connect() async {
    try {
      await _client.connect();
    } on ConnectionException catch (error) {
      // Thrown when close() runs while still retrying (the page was closed),
      // or when maxAttempts runs out.
      debugPrint('controller connect() failed: $error');
      return;
    }
    if (!mounted) return;
    debugPrint('controller connect() finished');
  }

  @override
  void dispose() {
    _stateSubscription?.cancel();
    _devicesSubscription?.cancel();
    _telemetrySubscription?.cancel();
    _client.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Controller')),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              _stateLabel(_state),
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          const Divider(height: 1),
          Expanded(child: _deviceList()),
        ],
      ),
    );
  }

  Widget _deviceList() {
    if (_devices.isEmpty) {
      return const Center(child: Text('No devices yet'));
    }
    final devices = _devices.values.toList()
      ..sort((a, b) => a.id.compareTo(b.id));
    return ListView.builder(
      itemCount: devices.length,
      itemBuilder: (context, index) {
        final device = devices[index];
        return ListTile(
          leading: Icon(
            Icons.circle,
            size: 14,
            color: device.online ? Colors.green : Colors.grey,
          ),
          title: Text(device.id),
          subtitle: Text(
            [
              '${device.online ? 'online' : 'offline'} · ${_lastSeenLabel(device)}',
              ?_relayResult[device.id],
            ].join('\n'),
          ),
          isThreeLine: _relayResult.containsKey(device.id),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ?_batteryLabel(device.id),
              const SizedBox(width: 8),
              // Left enabled for offline devices on purpose, to see the
              // timeout.
              Switch(
                // The device's reported state (telemetry `relay`), not the
                // last command sent: that one may never have arrived.
                value: _relayState(device.id) ?? false,
                onChanged: _sending.contains(device.id)
                    ? null
                    : (on) => _sendRelay(device.id, on),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _sendRelay(String deviceId, bool on) async {
    setState(() {
      _sending.add(deviceId);
      _relayResult[deviceId] = 'sending relay ${on ? 'on' : 'off'}…';
    });
    String result;
    try {
      final ack = await _client.device(deviceId).send(Command.relay(on: on));
      if (ack.ok) {
        // Show the new state until the device's own telemetry confirms it
        // (it publishes right after the ack).
        final old = _telemetry[deviceId]?.values ?? const {};
        _telemetry[deviceId] = Telemetry({...old, 'relay': on});
        result = 'relay ${on ? 'on' : 'off'} ✓';
      } else {
        result = 'device said: ${ack.error}';
      }
    } on CommandTimeoutException {
      // The outcome is unknown: the device may have done it and only the
      // ack was late (see send() docs).
      result = 'no answer in time (outcome unknown)';
    } on SubscriptionException catch (e) {
      result = 'not sent: $e';
    } on ConnectionException catch (e) {
      result = 'not sent: $e';
    }
    if (!mounted) return;
    setState(() {
      _sending.remove(deviceId);
      _relayResult[deviceId] = result;
    });
  }

  /// The relay state the device last reported, or null if unknown (no
  /// telemetry yet, or a device that doesn't report it).
  bool? _relayState(String deviceId) {
    final relay = _telemetry[deviceId]?['relay'];
    return relay is bool ? relay : null;
  }

  /// The battery from the device's latest telemetry, or nothing if none
  /// arrived yet (or it has no `battery` reading).
  Widget? _batteryLabel(String deviceId) {
    final battery = _telemetry[deviceId]?.number('battery');
    if (battery == null) return null;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.battery_std, size: 18),
        const SizedBox(width: 4),
        Text('${battery.round()}%'),
      ],
    );
  }

  String _lastSeenLabel(DeviceInfo device) {
    final lastSeen = device.lastSeen;
    // Per the DeviceInfo docs: null means only the broker's retained status
    // is known, which may be old.
    if (lastSeen == null) return 'not seen live (retained status only)';
    String two(int n) => n.toString().padLeft(2, '0');
    return 'last seen ${two(lastSeen.hour)}:${two(lastSeen.minute)}:'
        '${two(lastSeen.second)}';
  }

  String _stateLabel(MqttConnectionState? state) => switch (state) {
    null => 'Starting…',
    Connected() => 'Connected',
    Connecting() => 'Connecting…',
    Reconnecting(:final attempt) => 'Reconnecting (attempt $attempt)…',
    Failed(:final error) => 'Failed: $error',
    Disconnected() => 'Disconnected',
  };
}
