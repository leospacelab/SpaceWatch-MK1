import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'ble_manager.dart';
import 'scrolling_text.dart';

class HomeTab extends StatelessWidget {
  const HomeTab({super.key});

  @override
  Widget build(BuildContext context) {
    final bleManager = Provider.of<BleManager>(context);
    final state = bleManager.connectionState;
    final device = bleManager.connectedDevice;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildConnectionCard(context, state, device, bleManager),
          const SizedBox(height: 16),
          _buildTimeSyncCard(context, state, bleManager),
          const SizedBox(height: 16),
          _buildLogsCard(context, bleManager),
        ],
      ),
    );
  }

  Widget _buildConnectionCard(BuildContext context, BleConnectionState state, dynamic device, BleManager manager) {
    IconData icon;
    Color color;
    String statusText;
    
    switch (state) {
      case BleConnectionState.disconnected:
        icon = Icons.bluetooth_disabled;
        color = Colors.grey;
        statusText = 'Disconnected';
        break;
      case BleConnectionState.scanning:
        icon = Icons.bluetooth_searching;
        color = Colors.orange;
        statusText = 'Scanning...';
        break;
      case BleConnectionState.connecting:
        icon = Icons.bluetooth_connected;
        color = Colors.orange;
        statusText = 'Connecting...';
        break;
      case BleConnectionState.connected:
        icon = Icons.bluetooth_connected;
        color = Colors.green;
        statusText = 'Connected to ${device?.platformName ?? "Smartwatch"}';
        break;
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20.0),
        child: Column(
          children: [
            Icon(icon, size: 64, color: color),
            const SizedBox(height: 16),
            ScrollingText(statusText, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 24),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (state == BleConnectionState.disconnected || state == BleConnectionState.scanning)
                  FilledButton.icon(
                    onPressed: state == BleConnectionState.scanning ? manager.stopScan : manager.startScan,
                    icon: Icon(state == BleConnectionState.scanning ? Icons.stop : Icons.search),
                    label: Text(state == BleConnectionState.scanning ? 'Stop Scan' : 'Connect Watch'),
                  )
                else
                  OutlinedButton.icon(
                    onPressed: manager.disconnect,
                    icon: const Icon(Icons.bluetooth_disabled),
                    label: const Text('Disconnect'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTimeSyncCard(BuildContext context, BleConnectionState state, BleManager manager) {
    final isConnected = state == BleConnectionState.connected;
    
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.sync),
                const SizedBox(width: 8),
                Text('Sincronizzazione Ora', style: Theme.of(context).textTheme.titleMedium),
              ],
            ),
            const SizedBox(height: 16),
            const Text('L\'ora si sincronizza automaticamente quando lo smartwatch si connette. Puoi anche sincronizzare manualmente.'),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: FilledButton.tonalIcon(
                onPressed: isConnected ? () {
                  final now = DateTime.now().toUtc();
                  final cmd = "SYNC_TIME:${now.year}:${now.month}:${now.day}:${now.hour}:${now.minute}:${now.second}";
                  manager.sendCommand(cmd);
                } : null,
                icon: const Icon(Icons.schedule),
                label: const Text('Sincronizza Ora'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLogsCard(BuildContext context, BleManager manager) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('BLE Logs', style: Theme.of(context).textTheme.titleMedium),
            const Divider(),
            Container(
              height: 200,
              decoration: BoxDecoration(
                color: Colors.black12,
                borderRadius: BorderRadius.circular(8),
              ),
              child: manager.logs.isEmpty
                  ? const Center(child: Text('No logs yet'))
                  : ListView.builder(
                      itemCount: manager.logs.length,
                      itemBuilder: (context, index) {
                        return Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 4.0),
                          child: Text(
                            manager.logs[index],
                            style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
