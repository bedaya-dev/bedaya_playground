import 'package:bedaya_mqtt/bedaya_mqtt.dart';
import 'package:flutter/foundation.dart';

/// The broker settings shared by both roles. Device and Controller must use
/// the same `topicPrefix`, or they never see each other (and get no error).
ClientConfig playgroundConfig() => ClientConfig(
  host: 'broker.hivemq.com',
  port: 1883,
  topicPrefix: 'example-app-123',
  retryFirstConnect: true,
  logger: (record) => debugPrint('$record'),
);

/// Creates the client each screen uses. Tests replace this with one that
/// talks to an in-memory broker (`package:bedaya_mqtt/testing.dart`).
BedayaClient Function() createPlaygroundClient = () =>
    BedayaClient(playgroundConfig());
