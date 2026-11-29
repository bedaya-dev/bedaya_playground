import 'dart:async';

import 'package:bedaya_mqtt/bedaya_mqtt.dart';
import 'package:bedaya_mqtt/testing.dart';
import 'package:bedaya_playground/alarm.dart';
import 'package:bedaya_playground/controller_page.dart';
import 'package:bedaya_playground/mqtt_config.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Tests the Controller screen against an in-memory broker, with a plain
/// client acting as the phone (the Device screen needs plugins that don't
/// run in tests).
void main() {
  late MemoryBroker broker;
  late MemoryTransport phoneTransport;
  late BedayaClient phoneClient;
  late DeviceEndpoint phone;
  // Stands in for connectivity_plus, which has no implementation in tests.
  late StreamController<void> network;

  // Called at the start of each test, because tests set different reconnect
  // policies. Since 0.3.0 client calls can be awaited directly in
  // testWidgets (with 0.2.2 they never completed on the fake clock).
  void createPhone({
    ReconnectPolicy? reconnect,
    ReconnectPolicy controllerReconnect = const ReconnectPolicy(),
  }) {
    broker = MemoryBroker();
    network = StreamController<void>.broadcast();
    networkBack = () => network.stream;
    createPlaygroundClient = () => BedayaClient(
      ClientConfig(
        host: 'memory',
        topicPrefix: 'test',
        reconnect: controllerReconnect,
      ),
      transport: MemoryTransport(broker),
    );
    phoneTransport = MemoryTransport(broker);
    phoneClient = BedayaClient(
      ClientConfig(
        host: 'memory',
        topicPrefix: 'test',
        reconnect: reconnect ?? const ReconnectPolicy(),
      ),
      transport: phoneTransport,
    );
    phone = phoneClient.asDevice('phone-1');
  }

  /// Lets messages travel through the in-memory broker and the UI rebuild.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> openController(WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: ControllerPage()));
    await settle(tester);
  }

  /// Closes the page (dispose closes its client) and the phone, so no
  /// timers are left running when the test ends.
  Future<void> closeAll(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    // Awaited directly: since 0.3.0 close() completes on the fake clock
    // (with 0.2.2 it needed tester.runAsync).
    await phoneClient.close();
    await settle(tester);
  }

  testWidgets('lists an online device with its battery', (tester) async {
    createPhone();
    await phoneClient.connect();
    await openController(tester);

    await phone.publish(BedayaTopics.telemetry, Telemetry({'battery': 80}));
    await settle(tester);

    expect(find.text('Connected'), findsOneWidget);
    expect(find.text('phone-1'), findsOneWidget);
    expect(find.textContaining('online'), findsOneWidget);
    expect(find.text('80%'), findsOneWidget);
    await closeAll(tester);
  });

  testWidgets('shows charging, battery state and accelerometer', (
    tester,
  ) async {
    createPhone();
    await phoneClient.connect();
    await openController(tester);

    await phone.publish(
      BedayaTopics.telemetry,
      Telemetry({
        'battery': 64,
        'charging': true,
        'batteryState': 'charging',
        'accelX': 0.12,
        'accelY': 9.81,
        'accelZ': -0.3,
      }),
    );
    await settle(tester);

    expect(find.text('64%'), findsOneWidget);
    expect(find.byIcon(Icons.battery_charging_full), findsOneWidget);
    expect(
      find.textContaining('battery charging · accel 0.1, 9.8, -0.3'),
      findsOneWidget,
    );
    await closeAll(tester);
  });

  testWidgets('ignores readings of the wrong type', (tester) async {
    // A firmware that sends 1 for true, or a number for a string: flag()
    // and text() give null, so the screen shows nothing for them.
    createPhone();
    await phoneClient.connect();
    await openController(tester);

    await phone.publish(
      BedayaTopics.telemetry,
      Telemetry({'battery': 50, 'charging': 1, 'batteryState': 3}),
    );
    await settle(tester);

    expect(find.text('50%'), findsOneWidget);
    expect(find.byIcon(Icons.battery_std), findsOneWidget);
    expect(find.byIcon(Icons.battery_charging_full), findsNothing);
    expect(find.textContaining('battery '), findsNothing);
    await closeAll(tester);
  });

  testWidgets('shows an alarm from a device', (tester) async {
    createPhone();
    await phoneClient.connect();
    await openController(tester);

    final result = await phone.publish(
      alarmTopic,
      Alarm(kind: 'shake', message: 'shaken (31 m/s²)'),
    );
    await settle(tester);

    expect(result, PublishResult.sent);
    expect(find.textContaining('⚠ shaken (31 m/s²) at'), findsOneWidget);
    await closeAll(tester);
  });

  testWidgets('an alarm raised offline arrives after the reconnect', (
    tester,
  ) async {
    createPhone();
    await phoneClient.connect();
    await openController(tester);

    // The phone loses its network (it reconnects by itself about 1 s later).
    phoneTransport.drop();
    final alarm = await phone.publish(
      alarmTopic,
      Alarm(kind: 'test', message: 'raised offline'),
    );
    final reading = await phone.publish(
      BedayaTopics.telemetry,
      Telemetry({'battery': 42}),
    );
    // The difference between the two policies:
    expect(alarm, PublishResult.queued); // OfflinePolicy.queue
    expect(reading, PublishResult.dropped); // OfflinePolicy.drop

    await settle(tester);
    await settle(tester);
    expect(find.textContaining('online'), findsOneWidget);
    expect(find.textContaining('⚠ raised offline'), findsOneWidget);
    expect(find.text('42%'), findsNothing); // the reading never arrives
    await closeAll(tester);
  });

  testWidgets('relay switch sends the command and shows the ack', (
    tester,
  ) async {
    createPhone();
    final received = <Command>[];
    await phoneClient.connect();
    // Like the real Device: report the new state, then ack.
    phone.commands.listen((command) async {
      received.add(command);
      await phone.reportState(DeviceState({'relay': command.params['on']}));
      await phone.ack(command);
    });
    await phone.reportState(DeviceState({'relay': false}));
    await openController(tester);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);

    await tester.tap(find.byType(Switch));
    await settle(tester);

    expect(received.single.name, 'relay');
    expect(received.single.params['on'], true);
    expect(find.textContaining('relay on ✓'), findsOneWidget);
    // Moved by the reported state, not by the command sent.
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
    await closeAll(tester);
  });

  testWidgets('relay switch is disabled while the controller reconnects', (
    tester,
  ) async {
    createPhone();
    await phoneClient.connect();
    await phone.reportState(DeviceState({'relay': false}));
    await openController(tester);
    Switch relaySwitch() => tester.widget<Switch>(find.byType(Switch));
    expect(relaySwitch().onChanged, isNotNull);

    broker.stop();
    await settle(tester);
    expect(find.textContaining('Reconnecting'), findsOneWidget);
    expect(relaySwitch().onChanged, isNull);

    broker.start();
    // Both clients retry with backoff (about 1s for the first attempt).
    for (var i = 0; i < 5 && relaySwitch().onChanged == null; i++) {
      await settle(tester);
    }
    expect(find.text('Connected'), findsOneWidget);
    expect(relaySwitch().onChanged, isNotNull);
    await closeAll(tester);
  });

  testWidgets('reconnects at once when the network is back', (tester) async {
    // A long wait before each retry, so only reconnectNow() can explain a
    // quick reconnect.
    createPhone(
      controllerReconnect: const ReconnectPolicy(
        initialDelay: Duration(seconds: 30),
        jitter: 0,
      ),
    );
    await phoneClient.connect();
    await openController(tester);
    expect(find.text('Connected'), findsOneWidget);

    broker.stop();
    await settle(tester);
    expect(find.textContaining('Reconnecting'), findsOneWidget);

    // The broker is reachable again, but the client waits 30 s...
    broker.start();
    await settle(tester);
    expect(find.textContaining('Reconnecting'), findsOneWidget);

    // ...until the app says the network is back.
    network.add(null);
    await settle(tester);
    expect(find.text('Connected'), findsOneWidget);
    await closeAll(tester);
  });

  testWidgets('after a failed reconnectNow the next try comes soon', (
    tester,
  ) async {
    // As seen on the phone: network events come in a burst (mobile data,
    // then Wi-Fi), and the attempt started by the first one fails. Since
    // bedaya_mqtt 0.3.1 the backoff then starts over (initialDelay, 1 s)
    // instead of staying at maxDelay (30 s); with 0.3.0 the app needed its
    // own retries for this.
    createPhone(controllerReconnect: const ReconnectPolicy(jitter: 0));
    await phoneClient.connect();
    await openController(tester);

    broker.stop();
    // A minute of failed attempts: the wait between them reaches 30 s.
    for (var i = 0; i < 60; i++) {
      await settle(tester);
    }
    expect(find.textContaining('Reconnecting'), findsOneWidget);

    network.add(null); // too early: the broker is still unreachable
    await tester.pump(const Duration(milliseconds: 100));
    broker.start(); // the network really works now

    // The next attempt comes after about 1 s, not 30 s.
    await settle(tester);
    await settle(tester);
    expect(find.text('Connected'), findsOneWidget);
    await closeAll(tester);
  });

  testWidgets('reconnects at once when the app comes back to the front', (
    tester,
  ) async {
    // As seen on the phone: Android cut the network while the app was in
    // the background. Opening it again sends no network event.
    createPhone(
      controllerReconnect: const ReconnectPolicy(
        initialDelay: Duration(seconds: 30),
        jitter: 0,
      ),
    );
    await phoneClient.connect();
    await openController(tester);

    // Step by step, like a real phone (AppLifecycleListener rejects jumps).
    void lifecycle(List<AppLifecycleState> states) {
      for (final state in states) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
    }

    lifecycle(const [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]);
    broker.stop(); // the network is cut while in the background
    await settle(tester);
    broker.start(); // reachable again once in the foreground
    await settle(tester);
    // (No check of the screen here: while paused, no frames are drawn.)

    // The client alone would wait 30 s; resuming tries at once.
    lifecycle(const [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]);
    await settle(tester);
    expect(find.text('Connected'), findsOneWidget);
    await closeAll(tester);
  });

  testWidgets('forgets an offline device', (tester) async {
    createPhone(reconnect: ReconnectPolicy.never());
    await phoneClient.connect();
    await phone.reportState(DeviceState({'relay': false}));
    await openController(tester);
    // Online: nothing to forget.
    expect(find.byIcon(Icons.delete_outline), findsNothing);

    phoneTransport.drop();
    await settle(tester);
    expect(find.textContaining('offline'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.delete_outline));
    await tester.pumpAndSettle();
    expect(find.text('Forget phone-1?'), findsOneWidget);
    await tester.tap(find.text('Forget'));
    await settle(tester);

    expect(find.text('phone-1'), findsNothing);
    expect(find.text('No devices yet'), findsOneWidget);
    await closeAll(tester);
  });

  testWidgets('shows the retained relay state of an offline device', (
    tester,
  ) async {
    // The device reported "on" and then lost its network. A controller that
    // opens afterwards still learns the last known state (it's retained),
    // with no telemetry at all.
    createPhone(reconnect: ReconnectPolicy.never());
    await phoneClient.connect();
    await phone.reportState(DeviceState({'relay': true}));
    phoneTransport.drop();
    await settle(tester);

    await openController(tester);

    expect(find.textContaining('offline'), findsOneWidget);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
    expect(find.textContaining('%'), findsNothing);
    await closeAll(tester);
  });

  testWidgets('a device that loses its network shows offline (Last Will)', (
    tester,
  ) async {
    // After drop() the client reconnects (about 1s later) and publishes
    // `online` again, so keep it down to see the Last Will's `offline`.
    createPhone(reconnect: ReconnectPolicy.never());
    await phoneClient.connect();
    await openController(tester);
    expect(find.textContaining('online'), findsOneWidget);

    phoneTransport.drop();
    await settle(tester);

    expect(find.textContaining('offline'), findsOneWidget);
    await closeAll(tester);
  });
}
