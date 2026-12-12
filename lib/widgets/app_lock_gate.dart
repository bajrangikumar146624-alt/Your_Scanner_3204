import 'package:flutter/material.dart';
import 'package:local_auth/local_auth.dart';
import 'package:your_scanner/core/theme/app_theme.dart';
import 'package:your_scanner/screens/home_screen.dart';
import 'package:your_scanner/services/preferences_service.dart';
import 'package:your_scanner/widgets/brand_logo.dart';

/// Biometric + PIN App Lock screen.
class AppLockScreen extends StatefulWidget {
  const AppLockScreen({super.key, this.onUnlocked});

  final VoidCallback? onUnlocked;

  @override
  State<AppLockScreen> createState() => _AppLockScreenState();
}

class _AppLockScreenState extends State<AppLockScreen> {
  final LocalAuthentication _auth = LocalAuthentication();
  final TextEditingController _pinController = TextEditingController();
  String? _error;
  bool _authenticating = false;
  bool _unlocked = false;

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

  void _completeUnlock() {
    if (_unlocked || !mounted) return;
    _unlocked = true;
    FocusScope.of(context).unfocus();

    if (widget.onUnlocked != null) {
      widget.onUnlocked!();
      return;
    }

    Navigator.of(context).pushReplacement(
      PageRouteBuilder(
        pageBuilder: (_, __, ___) => const HomeScreen(),
        transitionsBuilder: (_, anim, __, child) =>
            FadeTransition(opacity: anim, child: child),
        transitionDuration: const Duration(milliseconds: 260),
      ),
    );
  }

  Future<void> _tryBiometric() async {
    if (_authenticating || _unlocked) return;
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
          _completeUnlock();
          return;
        }
      }
    } catch (_) {
      // Fallback to PIN entry silently if biometrics unavailable or cancelled
    } finally {
      if (mounted) setState(() => _authenticating = false);
    }
  }

  Future<void> _verifyPin({bool silentMismatch = false}) async {
    var savedPin = PreferencesService.instance.current.pinCode;
    if (savedPin == null || savedPin.isEmpty) {
      await PreferencesService.instance.init();
      savedPin = PreferencesService.instance.current.pinCode;
    }
    final entered = _pinController.text.trim();
    if (savedPin == null || savedPin.isEmpty || entered == savedPin) {
      _completeUnlock();
    } else if (!silentMismatch) {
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
        child: Center(
          child: SingleChildScrollView(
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
                    onChanged: (val) {
                      if (_error != null) {
                        setState(() => _error = null);
                      }
                      final savedPin =
                          PreferencesService.instance.current.pinCode ?? '';
                      if (savedPin.isNotEmpty &&
                          val.trim().length == savedPin.length) {
                        _verifyPin(silentMismatch: true);
                      }
                    },
                    onSubmitted: (_) => _verifyPin(),
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: () => _verifyPin(),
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
      ),
    );
  }
}
