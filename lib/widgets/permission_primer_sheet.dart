import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:your_scanner/core/theme/app_theme.dart';
import 'package:your_scanner/services/preferences_service.dart';

/// Clean Material 3 bottom sheet explaining "100% Offline Privacy" before
/// requesting system Camera or Storage permissions.
class PermissionPrimerSheet extends StatelessWidget {
  const PermissionPrimerSheet({
    super.key,
    required this.title,
    required this.description,
    required this.icon,
    required this.permissionLabel,
  });

  final String title;
  final String description;
  final IconData icon;
  final String permissionLabel;

  static Future<bool> ensureCameraPermission(BuildContext context) async {
    var status = await Permission.camera.status;
    if (status.isGranted) return true;

    if (!context.mounted) return false;
    final agreed = await _showPrimer(
      context,
      title: 'Camera Access',
      description:
          '100% Offline Privacy — Camera/Storage is only used locally on your phone. Zero photos or documents ever leave your device.',
      icon: Icons.camera_alt_rounded,
      permissionLabel: 'Allow Camera',
    );
    if (!agreed) return false;

    await PreferencesService.instance.markPermissionPrimerShown();
    status = await Permission.camera.request();
    if (status.isPermanentlyDenied && context.mounted) {
      await _showSettingsDialog(context, 'Camera');
      return false;
    }
    return status.isGranted;
  }

  static Future<bool> ensurePhotoOrStoragePermission(
    BuildContext context,
  ) async {
    // On Android 13+, system Photo Picker & FilePicker via SAF require no
    // blanket permission; request photos/storage cleanly if needed.
    if (!PreferencesService.instance.current.permissionPrimerShown) {
      final agreed = await _showPrimer(
        context,
        title: 'Local Storage & Photos',
        description:
            '100% Offline Privacy — Camera/Storage is only used locally on your phone. We never upload or inspect your personal files.',
        icon: Icons.folder_open_rounded,
        permissionLabel: 'Continue Offline',
      );
      if (!agreed) return false;
      await PreferencesService.instance.markPermissionPrimerShown();
    }
    return true;
  }

  static Future<bool> _showPrimer(
    BuildContext context, {
    required String title,
    required String description,
    required IconData icon,
    required String permissionLabel,
  }) async {
    final result = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (_) => PermissionPrimerSheet(
        title: title,
        description: description,
        icon: icon,
        permissionLabel: permissionLabel,
      ),
    );
    return result ?? false;
  }

  static Future<void> _showSettingsDialog(
    BuildContext context,
    String permissionName,
  ) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('$permissionName Permission Needed'),
        content: Text(
          'Please enable $permissionName access in App Settings so YOUR SCANNER can process documents locally on your phone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.pop(ctx);
              openAppSettings();
            },
            child: const Text('Open Settings'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 14, 24, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: context.borderColor,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 20),
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: context.mintBg,
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 30, color: context.mintText),
            ),
            const SizedBox(height: 16),
            Text(
              title,
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w700,
                color: context.textPrimary,
              ),
            ),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: context.mintBg.withValues(alpha: 0.7),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.verified_user_rounded,
                      size: 20, color: context.mintText),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      description,
                      style: TextStyle(
                        fontSize: 13.5,
                        height: 1.4,
                        color: context.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 22),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('Not Now'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: Text(permissionLabel),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
