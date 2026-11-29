import 'package:bedaya_mqtt/bedaya_mqtt.dart';

/// Something a device wants a controller to know about, even late: the
/// phone was shaken, the battery is low.
///
/// Not telemetry (a reading that is only worth its latest value) and not
/// state (what the device is now): an event, where every one counts.
class Alarm {
  Alarm({required this.kind, required this.message, DateTime? at})
    : at = at ?? DateTime.now();

  factory Alarm.fromJson(Map<String, dynamic> json) => Alarm(
    kind: json['kind'] as String,
    message: json['message'] as String,
    at: DateTime.parse(json['at'] as String),
  );

  /// What happened, like `shake`, `battery_low` or `test`.
  final String kind;

  /// A line for people, like `battery at 18%`.
  final String message;

  /// When it happened, on the device's clock. A queued alarm arrives later
  /// than this.
  final DateTime at;

  Map<String, dynamic> toJson() => {
    'kind': kind,
    'message': message,
    'at': at.toUtc().toIso8601String(),
  };

  @override
  String toString() => 'Alarm($kind: $message at $at)';
}

/// `{prefix}/{deviceId}/alarm`, our own topic next to the built-in ones.
///
/// `OfflinePolicy.queue` (also the default for `Topic.json`, written out
/// because it's the point): an alarm raised while offline is kept and sent
/// after the reconnect, unlike telemetry, which is dropped. The queue's
/// size and age limits are in `playgroundConfig()`. QoS 1, so the broker
/// confirms each one; not retained, because every alarm is a new event.
final Topic<Alarm> alarmTopic = Topic.json(
  '{deviceId}/alarm',
  fromJson: Alarm.fromJson,
  toJson: (alarm) => alarm.toJson(),
  qos: Qos.atLeastOnce,
  offline: OfflinePolicy.queue,
);
