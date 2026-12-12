import 'dart:async';
import 'package:flutter/material.dart';
import 'package:your_scanner/core/theme/app_theme.dart';
import 'package:your_scanner/screens/home_screen.dart';
import 'package:your_scanner/services/preferences_service.dart';
import 'package:your_scanner/widgets/app_lock_gate.dart';
import 'package:your_scanner/widgets/brand_logo.dart';

/// Screen 1: Minimalist Launch Splash Screen (transitions in 800ms).
class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _animController;
  late final Animation<double> _fadeAnim;
  Timer? _navTimer;

  @override
  void initState() {
    super.initState();
    _animController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 500),
    );
    _fadeAnim = CurvedAnimation(
      parent: _animController,
      curve: Curves.easeOutCubic,
    );
    _animController.forward();

    _navTimer = Timer(const Duration(milliseconds: 800), _navigateNext);
  }

  void _navigateNext() {
    if (!mounted) return;
    final settings = PreferencesService.instance.current;
    final Widget destination = settings.appLockEnabled
        ? AppLockScreen(
            onUnlocked: () {
              if (!mounted) return;
              Navigator.of(context).pushReplacement(
                PageRouteBuilder(
                  pageBuilder: (_, __, ___) => const HomeScreen(),
                  transitionsBuilder: (_, anim, __, child) =>
                      FadeTransition(opacity: anim, child: child),
                  transitionDuration: const Duration(milliseconds: 280),
                ),
              );
            },
          )
        : const HomeScreen();

    Navigator.of(context).pushReplacement(
      PageRouteBuilder(
        pageBuilder: (_, __, ___) => destination,
        transitionsBuilder: (_, anim, __, child) =>
            FadeTransition(opacity: anim, child: child),
        transitionDuration: const Duration(milliseconds: 280),
      ),
    );
  }

  @override
  void dispose() {
    _navTimer?.cancel();
    _animController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bgColor = context.isDark ? AppColors.canvasDark : Colors.white;

    return Scaffold(
      backgroundColor: bgColor,
      body: SafeArea(
        child: FadeTransition(
          opacity: _fadeAnim,
          child: Column(
            children: [
              const Spacer(flex: 3),
              const Center(child: ScannerBrandIcon(size: 108)),
              const SizedBox(height: 22),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    'YOUR SCANNER',
                    style: TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.4,
                      color: context.textPrimary,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    width: 8,
                    height: 8,
                    decoration: const BoxDecoration(
                      color: AppColors.emeraldDot,
                      shape: BoxShape.circle,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              const OfflinePrivacyBadge(showCheck: true),
              const Spacer(flex: 4),
              Padding(
                padding: const EdgeInsets.only(bottom: 28),
                child: Text(
                  '100% Free • Unlimited • Secure',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: context.textSecondary,
                    letterSpacing: 0.2,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
