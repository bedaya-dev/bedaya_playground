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

/// Retries the connection when the network comes back, or when the app
/// comes back to the foreground, instead of waiting for the next attempt
/// (up to `ReconnectPolicy.maxDelay`, 30 s by default). Call [cancel] in
/// `dispose`.
///
/// The foreground case: Android cuts the network of apps in the
/// background (`blocked=APP_BACKGROUND` in `dumpsys netpolicy`), even
/// while the phone is online, so the connection drops there. When the app
/// is opened again the phone's network didn't change, so no network event
/// comes.
///
/// Network events come in a burst (mobile data, then Wi-Fi), so the
/// attempt started by the first one often fails (`Network is unreachable`)
/// and the client would wait 30 s again. So it tries at once and then again
/// after each of [retryDelays], until the client is connected.
class NetworkReconnector {
  NetworkReconnector(this._client) {
    _subscription = networkBack().listen(
      (_) => _start('network is back'),
      // The plugin can fail (no NetworkManager on a Linux box, for
      // example); the normal retries still work without it.
      onError: (Object error) => debugPrint('network watch failed: $error'),
    );
    _lifecycle = AppLifecycleListener(onResume: () => _start('app resumed'));
  }

  /// When to try again after an event, counted from the event.
  static const retryDelays = <Duration>[
    Duration(seconds: 2),
    Duration(seconds: 5),
    Duration(seconds: 10),
  ];

  final BedayaClient _client;
  late final StreamSubscription<void> _subscription;
  late final AppLifecycleListener _lifecycle;
  final List<Timer> _timers = [];

  void _start(String why) {
    // A new event starts the sequence again.
    _cancelTimers();
    _try(why);
    for (final delay in retryDelays) {
      _timers.add(Timer(delay, () => _try('retry after ${delay.inSeconds}s')));
    }
  }

  void _try(String why) {
    if (_client.connectionState is Connected) {
      _cancelTimers();
      return;
    }
    // Only acts while Reconnecting and waiting; returns false otherwise
    // (already connecting, or closed). See its docs.
    final started = _client.reconnectNow();
    debugPrint('$why: reconnectNow() -> $started');
  }

  void _cancelTimers() {
    for (final timer in _timers) {
      timer.cancel();
    }
    _timers.clear();
  }

  void cancel() {
    _cancelTimers();
    _subscription.cancel();
    _lifecycle.dispose();
  }
}
