import 'dart:async';

import 'package:bedaya_mqtt/bedaya_mqtt.dart';
import 'package:flutter/material.dart';

import 'alarm.dart';
import 'mqtt_config.dart';

/// Watches the devices and (later) sends them commands.
///
/// Step 3b: connect and show the connection state. No `asDevice` here: the
/// controller is not a device.
/// Step 3c: list every device under the prefix with online/offline and
/// last seen, from `client.devices`.
/// Step 3d: show each device's latest telemetry (battery) next to it, and
/// (0.3.0) its reported state, both from `DeviceInfo`.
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
  NetworkReconnector? _networkReconnector;

  // Our own topic: the registry doesn't know it, so subscribe to it for
  // every device (`{prefix}/+/alarm`), like the telemetry before 0.3.0.
  StreamSubscription<TopicMessage<Alarm>>? _alarmSubscription;

  /// Alarms per device, newest first, with when each arrived here.
  final Map<String, List<({Alarm alarm, DateTime arrived})>> _alarms = {};
  // Everything the list shows comes from here: online, lastSeen, the last
  // telemetry (battery) and the reported state (relay).
  Map<String, DeviceInfo> _devices = const {};

  /// Result of the last relay command per device, shown under it.
  final Map<String, String> _relayResult = {};
  final Set<String> _sending = {};

  @override
  void initState() {
    super.initState();
    _client = createPlaygroundClient();
    _networkReconnector = NetworkReconnector(_client);
    _alarmSubscription = _client.subscribe(alarmTopic).listen((message) {
      final id = message.params['deviceId'];
      if (id == null) return;
      final alarm = message.value;
      debugPrint('alarm from $id: $alarm');
      setState(() {
        final list = _alarms.putIfAbsent(id, () => []);
        list.insert(0, (alarm: alarm, arrived: DateTime.now()));
        if (list.length > 20) list.removeLast();
      });
    });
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
    _networkReconnector?.cancel();
    _alarmSubscription?.cancel();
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
              ?_readingsLine(device),
              ?_alarmLine(device.id),
              ?_relayResult[device.id],
            ].join('\n'),
          ),
          isThreeLine:
              _readingsLine(device) != null ||
              _alarmLine(device.id) != null ||
              _relayResult.containsKey(device.id),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ?_batteryLabel(device.id),
              const SizedBox(width: 8),
              Switch(
                // The device's reported state, not the last command sent:
                // that one may never have arrived.
                value: _relayState(device.id) ?? false,
                // Disabled while this controller isn't connected: send()
                // would wait silently for the connection (up to its 10s
                // timeout). The state line at the top says why. Left
                // enabled for offline *devices* on purpose, to see the
                // timeout.
                onChanged: _state is! Connected || _sending.contains(device.id)
                    ? null
                    : (on) => _sendRelay(device.id, on),
              ),
              // Only for offline devices: one that is running comes back
              // with its next message (see forgetDevice docs).
              if (!device.online)
                IconButton(
                  icon: const Icon(Icons.delete_outline),
                  tooltip: 'Forget ${device.id}',
                  onPressed: _state is Connected
                      ? () => _forgetDevice(device.id)
                      : null,
                ),
            ],
          ),
        );
      },
    );
  }

  /// Removes an old device from the broker (its retained status and
  /// state). Every listening registry then drops it, so the list updates
  /// through `changes`, here and in other controllers.
  Future<void> _forgetDevice(String deviceId) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Forget $deviceId?'),
        content: const Text(
          'Removes it from the broker. If it is still running somewhere, '
          'it shows up again when it next connects.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Forget'),
          ),
        ],
      ),
    );
    if (sure != true) return;
    try {
      await _client.forgetDevice(deviceId);
      _relayResult.remove(deviceId);
    } on ConnectionException catch (e) {
      // Never queued: sent late, it could erase a device that came back.
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Not forgotten: $e')));
    }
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
        // No need to move the switch here: the device reports its state
        // before the ack, and the registry's `changes` moves it.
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

  /// The relay state the device last reported (retained, so known right
  /// after connecting, also while it's offline), or null if it never
  /// reported one.
  bool? _relayState(String deviceId) =>
      _devices[deviceId]?.state?.flag('relay');

  /// The battery from the device's latest telemetry, or nothing if none
  /// arrived yet (telemetry isn't retained) or it has no `battery` reading.
  Widget? _batteryLabel(String deviceId) {
    final telemetry = _devices[deviceId]?.lastTelemetry;
    final battery = telemetry?.number('battery');
    if (battery == null) return null;
    // flag() gives a bool, or null if the device doesn't send `charging`
    // (or sends something that isn't a JSON true/false).
    final charging = telemetry?.flag('charging') ?? false;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          charging ? Icons.battery_charging_full : Icons.battery_std,
          size: 18,
        ),
        const SizedBox(width: 4),
        Text('${battery.round()}%'),
      ],
    );
  }

  /// The other readings from the latest telemetry, or null if there are
  /// none: the battery state (text) and the accelerometer (numbers). Each
  /// is left out when the device doesn't send it.
  String? _readingsLine(DeviceInfo device) {
    final telemetry = device.lastTelemetry;
    if (telemetry == null) return null;
    final parts = <String>[];
    final batteryState = telemetry.text('batteryState');
    if (batteryState != null) parts.add('battery $batteryState');
    final x = telemetry.number('accelX');
    final y = telemetry.number('accelY');
    final z = telemetry.number('accelZ');
    if (x != null && y != null && z != null) {
      String f(num v) => v.toStringAsFixed(1);
      parts.add('accel ${f(x)}, ${f(y)}, ${f(z)}');
    }
    return parts.isEmpty ? null : parts.join(' · ');
  }

  /// The newest alarm from this device, how many there were, and how late
  /// it arrived: a queued one (raised while the device was offline) arrives
  /// after the reconnect, so `at` and `arrived` differ.
  String? _alarmLine(String deviceId) {
    final list = _alarms[deviceId];
    if (list == null || list.isEmpty) return null;
    final (:alarm, :arrived) = list.first;
    final late = arrived.difference(alarm.at);
    final when = _clock(alarm.at.toLocal());
    final lateness = late.inSeconds >= 5
        ? ', arrived ${late.inSeconds} s late'
        : '';
    final count = list.length > 1 ? ' (${list.length} alarms)' : '';
    return '⚠ ${alarm.message} at $when$lateness$count';
  }

  String _clock(DateTime t) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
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
