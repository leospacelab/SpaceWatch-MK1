import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'ble_manager.dart';
import 'scrolling_text.dart';

class QuickSettingsEditor extends StatefulWidget {
  const QuickSettingsEditor({super.key});

  @override
  State<QuickSettingsEditor> createState() => _QuickSettingsEditorState();
}

class _QuickSettingsEditorState extends State<QuickSettingsEditor> {
  BleConnectionState? _lastConnectionState;
  StreamSubscription<void>? _qsSubscription;

  final List<String> qsActionNames = [
    "None",
    "Screen Timeout",
    "Screen Rotate",
    "BLE Toggle",
    "Flashlight",
    "BLE Always-On",
    "Wake Mode",
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ble = Provider.of<BleManager>(context, listen: false);
      _qsSubscription = ble.onQsReceived.listen((_) {
        if (mounted) setState(() {});
      });
      _requestQsIfConnected();
    });
  }

  void _requestQsIfConnected() {
    if (!mounted) return;
    final ble = Provider.of<BleManager>(context, listen: false);
    if (ble.connectionState == BleConnectionState.connected) {
      ble.requestQsConfig();
    }
  }

  @override
  void dispose() {
    _qsSubscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bleManager = Provider.of<BleManager>(context);
    final isConnected = bleManager.connectionState == BleConnectionState.connected;

    // FASE 34.2: Rilettura automatica al cambio di stato BLE verso connected
    if (_lastConnectionState != bleManager.connectionState) {
      final wasConnected = _lastConnectionState == BleConnectionState.connected;
      _lastConnectionState = bleManager.connectionState;
      if (isConnected && !wasConnected) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _requestQsIfConnected();
        });
      }
    }

    return Scaffold(
      body: !isConnected
          ? const Center(child: Text("Connect watch to edit Quick Settings"))
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.all(16.0),
                  child: Row(
                    children: [
                      const Expanded(
                        child: ScrollingText(
                          "Quick Settings Layout",
                          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                        ),
                      ),
                      const SizedBox(width: 8),
                      ElevatedButton.icon(
                        icon: const Icon(Icons.download),
                        label: const Text("Load"),
                        onPressed: bleManager.requestQsConfig,
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: GridView.builder(
                    padding: const EdgeInsets.all(16),
                    gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 3,
                      childAspectRatio: 1.5,
                      crossAxisSpacing: 10,
                      mainAxisSpacing: 10,
                    ),
                    itemCount: 12,
                    itemBuilder: (context, index) {
                      int action = bleManager.qsConfig[index];
                      if (action < 0 || action >= qsActionNames.length) action = 0;

                      return InkWell(
                        onTap: () => _showActionPicker(context, index, action, bleManager),
                        child: Container(
                          decoration: BoxDecoration(
                            color: Colors.blueGrey.withOpacity(0.2),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: Colors.blueGrey),
                          ),
                          child: Center(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 4.0),
                              child: ScrollingText(
                                qsActionNames[action],
                                textAlign: TextAlign.center,
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
    );
  }

  void _showActionPicker(BuildContext context, int index, int currentAction, BleManager ble) {
    showModalBottomSheet(
      context: context,
      builder: (context) {
        return ListView.builder(
          itemCount: qsActionNames.length,
          itemBuilder: (context, i) {
            return ListTile(
              title: Text(qsActionNames[i]),
              trailing: i == currentAction ? const Icon(Icons.check, color: Colors.blue) : null,
              onTap: () {
                List<int> newConfig = List.from(ble.qsConfig);
                newConfig[index] = i;
                ble.saveQsConfig(newConfig);
                Navigator.pop(context);
              },
            );
          },
        );
      },
    );
  }
}
