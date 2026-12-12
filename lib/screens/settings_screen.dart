import 'package:flutter/material.dart';
import 'package:local_auth/local_auth.dart';
import 'package:your_scanner/core/theme/app_theme.dart';
import 'package:your_scanner/models/app_settings.dart';
import 'package:your_scanner/models/scan_page.dart';
import 'package:your_scanner/services/preferences_service.dart';
import 'package:your_scanner/services/storage_service.dart';
import 'package:your_scanner/widgets/brand_logo.dart';

/// Screen 10: Settings Screen.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  int _cacheBytes = 0;
  bool _clearing = false;

  @override
  void initState() {
    super.initState();
    _loadCacheSize();
  }

  Future<void> _loadCacheSize() async {
    final size = await StorageService.instance.getCacheSizeBytes();
    if (mounted) setState(() => _cacheBytes = size);
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    final kb = bytes / 1024.0;
    if (kb < 1024) return '${kb.toStringAsFixed(1)} KB';
    return '${(kb / 1024.0).toStringAsFixed(2)} MB';
  }

  Future<void> _toggleAppLock(bool enable) async {
    if (!enable) {
      await PreferencesService.instance.setAppLock(false);
      return;
    }

    final auth = LocalAuthentication();
    final canBio = await auth.isDeviceSupported();
    if (!mounted) return;

    final pinController = TextEditingController();
    final pin = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Set App Lock PIN'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              canBio
                  ? 'Set a 4–6 digit backup PIN. Biometrics (fingerprint/face) will also be enabled automatically.'
                  : 'Set a 4–6 digit PIN to lock YOUR SCANNER.',
              style: const TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: pinController,
              keyboardType: TextInputType.number,
              obscureText: true,
              maxLength: 6,
              autofocus: true,
              decoration: const InputDecoration(hintText: 'Enter 4-6 digit PIN'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, pinController.text.trim()),
            child: const Text('Enable Lock'),
          ),
        ],
      ),
    );
    Future<void>.delayed(const Duration(milliseconds: 300), pinController.dispose);

    if (pin != null && pin.length >= 4) {
      await PreferencesService.instance.setAppLock(true, pin: pin);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('App Lock PIN enabled.')),
        );
      }
    } else if (pin != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('PIN must be at least 4 digits.')),
      );
    }
  }

  Future<void> _clearCache() async {
    setState(() => _clearing = true);
    await StorageService.instance.clearCache();
    await _loadCacheSize();
    if (mounted) {
      setState(() => _clearing = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Temporary cache cleared.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ValueListenableBuilder<AppSettings>(
        valueListenable: PreferencesService.instance.settingsNotifier,
        builder: (context, settings, _) {
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              // Privacy Statement Card
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: context.mintBg,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: context.mintText.withValues(alpha: 0.25),
                  ),
                ),
                child: Row(
                  children: [
                    const ScannerBrandIcon(size: 52),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '100% Offline — Zero data leaves your phone',
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w800,
                              color: context.mintText,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'No internet permission, no ads, no analytics, no watermarks, unlimited scans.',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: context.mintText.withValues(alpha: 0.9),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),

              // Appearance Card
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Appearance',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: context.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        child: SegmentedButton<ThemeMode>(
                          segments: const [
                            ButtonSegment(
                              value: ThemeMode.system,
                              label: Text('System'),
                            ),
                            ButtonSegment(
                              value: ThemeMode.light,
                              label: Text('Light'),
                            ),
                            ButtonSegment(
                              value: ThemeMode.dark,
                              label: Text('Dark'),
                            ),
                          ],
                          selected: {settings.themeMode},
                          onSelectionChanged: (s) =>
                              PreferencesService.instance.setThemeMode(s.first),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),

              // Scanning Defaults Card
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Scanner Defaults',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: context.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<ScanFilterType>(
                        value: settings.defaultFilter,
                        decoration: const InputDecoration(
                          labelText: 'Default Scan Filter',
                        ),
                        items: const [
                          ScanFilterType.magicColor,
                          ScanFilterType.removeShadow,
                          ScanFilterType.bwCrisp,
                          ScanFilterType.original,
                        ]
                            .map(
                              (f) => DropdownMenuItem(
                                value: f,
                                child: Text(f.label),
                              ),
                            )
                            .toList(),
                        onChanged: (f) {
                          if (f != null) {
                            PreferencesService.instance.setDefaultFilter(f);
                          }
                        },
                      ),
                      const SizedBox(height: 14),
                      DropdownButtonFormField<ExportPageSize>(
                        value: settings.defaultPageSize,
                        decoration: const InputDecoration(
                          labelText: 'Default Page Size',
                        ),
                        items: const [
                          ExportPageSize.a4,
                          ExportPageSize.letter,
                          ExportPageSize.legal,
                        ]
                            .map(
                              (sz) => DropdownMenuItem(
                                value: sz,
                                child: Text(sz.label),
                              ),
                            )
                            .toList(),
                        onChanged: (sz) {
                          if (sz != null) {
                            PreferencesService.instance.setDefaultPageSize(sz);
                          }
                        },
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),

              // Security & Storage Card
              Card(
                child: Column(
                  children: [
                    SwitchListTile(
                      secondary: Icon(
                        Icons.fingerprint_rounded,
                        color: context.accentColor,
                      ),
                      title: const Text('Biometric / PIN App Lock'),
                      subtitle: const Text(
                        'Require fingerprint or PIN when opening app',
                      ),
                      value: settings.appLockEnabled,
                      onChanged: _toggleAppLock,
                    ),
                    const Divider(height: 1),
                    ListTile(
                      leading: Icon(
                        Icons.cleaning_services_outlined,
                        color: context.accentColor,
                      ),
                      title: const Text('Clear Temporary Cache'),
                      subtitle: Text('Cache size: ${_formatBytes(_cacheBytes)}'),
                      trailing: _clearing
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : TextButton(
                              onPressed: _clearCache,
                              child: const Text('Clear'),
                            ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
