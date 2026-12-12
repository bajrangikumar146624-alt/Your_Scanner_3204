import 'package:flutter/material.dart';
import 'package:your_scanner/core/database/database_helper.dart';
import 'package:your_scanner/core/theme/app_theme.dart';
import 'package:your_scanner/models/app_settings.dart';
import 'package:your_scanner/screens/splash_screen.dart';
import 'package:your_scanner/services/preferences_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await PreferencesService.instance.init();
  await DatabaseHelper.instance.database;
  runApp(const YourScannerApp());
}

class YourScannerApp extends StatelessWidget {
  const YourScannerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<AppSettings>(
      valueListenable: PreferencesService.instance.settingsNotifier,
      builder: (context, settings, _) {
        return MaterialApp(
          title: 'YOUR SCANNER',
          debugShowCheckedModeBanner: false,
          themeMode: settings.themeMode,
          theme: AppTheme.lightTheme(),
          darkTheme: AppTheme.darkTheme(),
          home: const SplashScreen(),
        );
      },
    );
  }
}
