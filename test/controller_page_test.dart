import 'dart:async';

import 'package:bedaya_mqtt/bedaya_mqtt.dart';
import 'package:bedaya_mqtt/testing.dart';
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

  // Created inside each test body, not in setUp: the clients must live on
  // the widget test's fake clock, or pumping it doesn't move them.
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

  // Widget tests run on a fake clock, and the client's work only moves
  // forward when that clock is pumped: a plain `await client.connect()` in
  // a testWidgets body never completes. So every client call goes through
  // `run`, which pumps until it's done.
  Future<T> run<T>(WidgetTester tester, Future<T> future) async {
    var done = false;
    late T result;
    future.then((value) {
      result = value;
      done = true;
    });
    for (var i = 0; i < 50 && !done; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(done, isTrue, reason: 'client call did not complete');
    return result;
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
    // Since 0.3.0 close() completes on the fake clock, so it goes through
    // `run` like every other client call (before, it needed tester.runAsync).
    await run(tester, phoneClient.close());
    await settle(tester);
  }

  testWidgets('lists an online device with its battery', (tester) async {
    createPhone();
    await run(tester, phoneClient.connect());
    await openController(tester);

    await run(
      tester,
      phone.publish(BedayaTopics.telemetry, Telemetry({'battery': 80})),
    );
    await settle(tester);

    expect(find.text('Connected'), findsOneWidget);
    expect(find.text('phone-1'), findsOneWidget);
    expect(find.textContaining('online'), findsOneWidget);
    expect(find.text('80%'), findsOneWidget);
    await closeAll(tester);
  });

  testWidgets('relay switch sends the command and shows the ack', (
    tester,
  ) async {
    createPhone();
    final received = <Command>[];
    await run(tester, phoneClient.connect());
    // Like the real Device: report the new state, then ack.
    phone.commands.listen((command) async {
      received.add(command);
      await phone.reportState(DeviceState({'relay': command.params['on']}));
      await phone.ack(command);
    });
    await run(tester, phone.reportState(DeviceState({'relay': false})));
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
    await run(tester, phoneClient.connect());
    await run(tester, phone.reportState(DeviceState({'relay': false})));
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
    await run(tester, phoneClient.connect());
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

  testWidgets('retries soon when the network event came too early', (
    tester,
  ) async {
    // As seen on the phone: the event comes before DNS works, so the first
    // attempt fails, and the client alone would wait 30 s again.
    createPhone(
      controllerReconnect: const ReconnectPolicy(
        initialDelay: Duration(seconds: 30),
        jitter: 0,
      ),
    );
    await run(tester, phoneClient.connect());
    await openController(tester);

    broker.stop();
    await settle(tester);
    network.add(null); // too early: the broker is still unreachable
    await settle(tester);
    expect(find.textContaining('Reconnecting'), findsOneWidget);

    broker.start(); // the network really works now, ~1 s after the event
    // The retry 2 s after the event connects (the client alone: 30 s).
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
    await run(tester, phoneClient.connect());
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
    await run(tester, phoneClient.connect());
    await run(tester, phone.reportState(DeviceState({'relay': false})));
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
    await run(tester, phoneClient.connect());
    await run(tester, phone.reportState(DeviceState({'relay': true})));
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
    await run(tester, phoneClient.connect());
    await openController(tester);
    expect(find.textContaining('online'), findsOneWidget);

    phoneTransport.drop();
    await settle(tester);

    expect(find.textContaining('offline'), findsOneWidget);
    await closeAll(tester);
  });
}
