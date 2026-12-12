import 'package:flutter/material.dart';
import 'package:local_auth/local_auth.dart';
import 'package:your_scanner/core/theme/app_theme.dart';
import 'package:your_scanner/services/preferences_service.dart';
import 'package:your_scanner/widgets/brand_logo.dart';

/// Biometric + PIN App Lock overlay supporting `local_auth` v3.0+ API.
class AppLockScreen extends StatefulWidget {
  const AppLockScreen({super.key, required this.onUnlocked});

  final VoidCallback onUnlocked;

  @override
  State<AppLockScreen> createState() => _AppLockScreenState();
}

class _AppLockScreenState extends State<AppLockScreen> {
  final LocalAuthentication _auth = LocalAuthentication();
  final TextEditingController _pinController = TextEditingController();
  String? _error;
  bool _authenticating = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _tryBiometric());
  }

  @override
  void dispose() {
    _pinController.dispose();
    super.dispose();
  }

  Future<void> _tryBiometric() async {
    if (_authenticating) return;
    setState(() {
      _authenticating = true;
      _error = null;
    });
    try {
      final supported = await _auth.isDeviceSupported();
      final canCheck = await _auth.canCheckBiometrics;
      if (supported || canCheck) {
        final didAuth = await _auth.authenticate(
          localizedReason: 'Unlock YOUR SCANNER offline vault',
          options: const AuthenticationOptions(
            biometricOnly: false,
            stickyAuth: true,
          ),
        );
        if (didAuth && mounted) {
          widget.onUnlocked();
          return;
        }
      }
    } catch (_) {
      // Fallback to PIN entry silently if biometrics unavailable or cancelled
    } finally {
      if (mounted) setState(() => _authenticating = false);
    }
  }

  void _verifyPin() {
    final savedPin = PreferencesService.instance.current.pinCode;
    final entered = _pinController.text.trim();
    if (savedPin == null || savedPin.isEmpty || entered == savedPin) {
      widget.onUnlocked();
    } else {
      setState(() => _error = 'Incorrect PIN. Please try again.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasPin =
        (PreferencesService.instance.current.pinCode ?? '').isNotEmpty;

    return Scaffold(
      backgroundColor: context.canvasColor,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const ScannerBrandIcon(size: 84),
              const SizedBox(height: 20),
              Text(
                'YOUR SCANNER Locked',
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                  color: context.textPrimary,
                ),
              ),
              const SizedBox(height: 8),
              const OfflinePrivacyBadge(),
              const SizedBox(height: 28),
              if (hasPin) ...[
                TextField(
                  controller: _pinController,
                  keyboardType: TextInputType.number,
                  obscureText: true,
                  maxLength: 6,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 8,
                  ),
                  decoration: InputDecoration(
                    hintText: 'Enter PIN',
                    counterText: '',
                    errorText: _error,
                  ),
                  onSubmitted: (_) => _verifyPin(),
                ),
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: _verifyPin,
                    child: const Text('Unlock with PIN'),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _authenticating ? null : _tryBiometric,
                  icon: const Icon(Icons.fingerprint_rounded),
                  label: const Text('Unlock with Biometrics'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
