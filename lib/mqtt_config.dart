import 'dart:async';

import 'package:bedaya_mqtt/bedaya_mqtt.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/widgets.dart';

/// The broker settings shared by both roles. Device and Controller must use
/// the same `topicPrefix`, or they never see each other (and get no error).
ClientConfig playgroundConfig() => ClientConfig(
  host: 'broker.hivemq.com',
  port: 1883,
  topicPrefix: 'example-app-123',
  retryFirstConnect: true,
  // The offline queue (used by `state`, acks and our `alarmTopic`): an
  // alarm older than this is skipped instead of arriving very late.
  queueTtl: const Duration(minutes: 10),
  logger: (record) => debugPrint('$record'),
);

/// Creates the client each screen uses. Tests replace this with one that
/// talks to an in-memory broker (`package:bedaya_mqtt/testing.dart`).
BedayaClient Function() createPlaygroundClient = () =>
    BedayaClient(playgroundConfig());

/// Fires when the device gets a network again (Wi-Fi or mobile data, after
/// having none). Tests replace this, because the plugin has no
/// implementation there.
Stream<void> Function() networkBack = () => Connectivity().onConnectivityChanged
    .where((results) => !results.contains(ConnectivityResult.none));

/// Tries to reconnect right away when the network comes back, or when the
/// app comes back to the foreground, instead of waiting for the next
/// attempt (up to `ReconnectPolicy.maxDelay`, 30 s by default). Call
/// [cancel] in `dispose`.
///
/// The foreground case: Android cuts the network of apps in the
/// background (`blocked=APP_BACKGROUND` in `dumpsys netpolicy`), even
/// while the phone is online, so the connection drops there. When the app
/// is opened again the phone's network didn't change, so no network event
/// comes.
///
/// One call per event is enough since bedaya_mqtt 0.3.1: if the attempt
/// fails (network events come in a burst, mobile data then Wi-Fi), the
/// backoff starts over at `initialDelay`. With 0.3.0 it went back to
/// `maxDelay`, and this class had its own retries after 2, 5 and 10 s.
class NetworkReconnector {
  NetworkReconnector(this._client) {
    _subscription = networkBack().listen(
      (_) => _reconnect('network is back'),
      // The plugin can fail (no NetworkManager on a Linux box, for
      // example); the normal retries still work without it.
      onError: (Object error) => debugPrint('network watch failed: $error'),
    );
    _lifecycle = AppLifecycleListener(
      onResume: () => _reconnect('app resumed'),
    );
  }

  final BedayaClient _client;
  late final StreamSubscription<void> _subscription;
  late final AppLifecycleListener _lifecycle;

  void _reconnect(String why) {
    // Only acts while Reconnecting and waiting; returns false otherwise
    // (connected, already connecting, or closed). See its docs.
    final started = _client.reconnectNow();
    debugPrint('$why: reconnectNow() -> $started');
  }

  void cancel() {
    _subscription.cancel();
    _lifecycle.dispose();
  }
}
