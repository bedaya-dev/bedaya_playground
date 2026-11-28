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

  // Created inside each test body, not in setUp: the clients must live on
  // the widget test's fake clock, or pumping it doesn't move them.
  void createPhone({ReconnectPolicy? reconnect}) {
    broker = MemoryBroker();
    createPlaygroundClient = () => BedayaClient(
      ClientConfig(host: 'memory', topicPrefix: 'test'),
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
    // close() doesn't complete on the fake clock, even when pumped, so run
    // it on the real one.
    await tester.runAsync(phoneClient.close);
    await settle(tester);
  }

  testWidgets('lists an online device with its battery', (tester) async {
    createPhone();
    await run(tester, phoneClient.connect());
    await openController(tester);

    await run(
      tester,
      phone.publish(
        BedayaTopics.telemetry,
        Telemetry({'battery': 80, 'relay': false}),
      ),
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
    phone.commands.listen((command) {
      received.add(command);
      phone.ack(command);
    });
    await run(
      tester,
      phone.publish(
        BedayaTopics.telemetry,
        Telemetry({'battery': 80, 'relay': false}),
      ),
    );
    await openController(tester);

    await tester.tap(find.byType(Switch));
    await settle(tester);

    expect(received.single.name, 'relay');
    expect(received.single.params['on'], true);
    expect(find.textContaining('relay on ✓'), findsOneWidget);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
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
