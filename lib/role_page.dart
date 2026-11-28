import 'package:bedaya_playground/device_page.dart';
import 'package:flutter/material.dart';

import 'controller_page.dart';

/// First screen: pick whether this app acts as a Device or a Controller.
class RolePage extends StatelessWidget {
  const RolePage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('bedaya playground')),
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Choose a role',
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            const SizedBox(height: 24),
            SizedBox(
              width: 220,
              child: FilledButton.icon(
                icon: const Icon(Icons.sensors),
                label: const Text('Device'),
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const DevicePage(title: 'Device'),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: 220,
              child: OutlinedButton.icon(
                icon: const Icon(Icons.settings_remote),
                label: const Text('Controller'),
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const ControllerPage(),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
