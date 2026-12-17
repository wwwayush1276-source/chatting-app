import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/errors/app_failure.dart';
import '../../crypto/data/device_key_service.dart';
import '../domain/registered_device.dart';

class DevicesScreen extends StatefulWidget {
  const DevicesScreen({
    super.key,
    required this.deviceKeyService,
    this.currentDeviceUuid,
  });

  final DeviceKeyService deviceKeyService;
  final String? currentDeviceUuid;

  @override
  State<DevicesScreen> createState() => _DevicesScreenState();
}

class _DevicesScreenState extends State<DevicesScreen> {
  late Future<List<RegisteredDevice>> _devicesFuture;
  String? _revokingId;

  @override
  void initState() {
    super.initState();
    _devicesFuture = widget.deviceKeyService.listOwnDevices();
  }

  void _reload() {
    setState(() {
      _devicesFuture = widget.deviceKeyService.listOwnDevices();
    });
  }

  Future<void> _revoke(RegisteredDevice device) async {
    setState(() => _revokingId = device.id);
    try {
      await widget.deviceKeyService.revokeDevice(device.id);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Revoked ${device.deviceName}.')),
      );
      _reload();
    } on AppFailure catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message)),
      );
    } finally {
      if (mounted) {
        setState(() => _revokingId = null);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Registered Devices & Keys'),
        actions: [
          IconButton(
            tooltip: 'Refresh devices',
            onPressed: _reload,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (kIsWeb) ...[
                  const WebStorageLimitsCard(),
                  const SizedBox(height: 16),
                ],
                FutureBuilder<List<RegisteredDevice>>(
                  future: _devicesFuture,
                  builder: (context, snapshot) {
                    if (snapshot.connectionState == ConnectionState.waiting) {
                      return const Center(
                        child: Padding(
                          padding: EdgeInsets.all(24),
                          child: CircularProgressIndicator(),
                        ),
                      );
                    }
                    if (snapshot.hasError) {
                      return Card(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Text(
                            '${snapshot.error}',
                            style: TextStyle(color: theme.colorScheme.error),
                          ),
                        ),
                      );
                    }

                    final devices = snapshot.data ?? const [];
                    if (devices.isEmpty) {
                      return const Card(
                        child: Padding(
                          padding: EdgeInsets.all(16),
                          child: Text('No registered devices found.'),
                        ),
                      );
                    }

                    return Column(
                      children: devices.map((d) {
                        final isCurrent = d.id == widget.currentDeviceUuid;
                        return Card(
                          margin: const EdgeInsets.only(bottom: 12),
                          child: ListTile(
                            leading: Icon(
                              d.platform == 'android'
                                  ? Icons.phone_android
                                  : Icons.web,
                              color: d.isActive
                                  ? theme.colorScheme.primary
                                  : theme.colorScheme.outline,
                            ),
                            title: Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    d.deviceName,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                if (isCurrent) ...[
                                  const SizedBox(width: 8),
                                  Chip(
                                    label: const Text('This Device'),
                                    visualDensity: VisualDensity.compact,
                                  ),
                                ],
                                if (!d.isActive) ...[
                                  const SizedBox(width: 8),
                                  Chip(
                                    label: const Text('Revoked'),
                                    visualDensity: VisualDensity.compact,
                                  ),
                                ],
                              ],
                            ),
                            subtitle: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const SizedBox(height: 4),
                                Text(
                                  'Platform: ${d.platform} • Signal ID: ${d.signalDeviceId} • Reg ID: ${d.registrationId}',
                                ),
                                Text(
                                  'Public Identity: ${d.identityKeyPub.substring(0, d.identityKeyPub.length > 24 ? 24 : d.identityKeyPub.length)}...',
                                  style: const TextStyle(
                                    fontFamily: 'monospace',
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ),
                            trailing: d.isActive && !isCurrent
                                ? TextButton(
                                    onPressed: _revokingId == d.id
                                        ? null
                                        : () => _revoke(d),
                                    child: _revokingId == d.id
                                        ? const SizedBox(
                                            width: 16,
                                            height: 16,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                            ),
                                          )
                                        : const Text('Revoke'),
                                  )
                                : null,
                          ),
                        );
                      }).toList(growable: false),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class WebStorageLimitsCard extends StatelessWidget {
  const WebStorageLimitsCard({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: theme.colorScheme.secondaryContainer,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.info_outline,
                size: 20,
                color: theme.colorScheme.onSecondaryContainer,
              ),
              const SizedBox(width: 8),
              Text(
                'Web Key Storage Limits',
                style: theme.textTheme.titleSmall?.copyWith(
                  color: theme.colorScheme.onSecondaryContainer,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '• Browser Origin-Bound: Keys are encrypted with WebCrypto AES-GCM-256 and stored in localStorage for this exact origin (scheme + host + port). Requires HTTPS or localhost.\n'
            '• Quota (~5 MB): Browser localStorage has a small per-origin limit shared across keys and sessions.\n'
            '• Ephemeral: Clearing browser site data/cookies or using Incognito permanently deletes this browser\'s private keys (you will register as a new device next time).\n'
            '• No Hardware Keystore: Unlike Android Keystore, WebCrypto storage relies on browser same-origin isolation rather than hardware-backed key storage.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSecondaryContainer,
            ),
          ),
        ],
      ),
    );
  }
}
