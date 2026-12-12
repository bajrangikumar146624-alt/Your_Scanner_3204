import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:your_scanner/models/app_settings.dart';
import 'package:your_scanner/models/scan_page.dart';

class PreferencesService {
  PreferencesService._internal();
  static final PreferencesService instance = PreferencesService._internal();

  final SharedPreferencesAsync _prefs = SharedPreferencesAsync();
  final ValueNotifier<AppSettings> settingsNotifier =
      ValueNotifier<AppSettings>(const AppSettings());

  static const _keyTheme = 'theme_mode';
  static const _keyDefaultFilter = 'default_filter';
  static const _keyDefaultPageSize = 'default_page_size';
  static const _keyAppLock = 'app_lock_enabled';
  static const _keyPinCode = 'app_pin_code';
  static const _keyPrimerShown = 'permission_primer_shown';

  Future<void> init() async {
    final themeIndex = await _prefs.getInt(_keyTheme);
    final filterIndex = await _prefs.getInt(_keyDefaultFilter);
    final pageSizeIndex = await _prefs.getInt(_keyDefaultPageSize);
    final appLock = await _prefs.getBool(_keyAppLock);
    final pinCode = await _prefs.getString(_keyPinCode);
    final primerShown = await _prefs.getBool(_keyPrimerShown);

    settingsNotifier.value = AppSettings(
      themeMode: themeIndex != null &&
              themeIndex >= 0 &&
              themeIndex < ThemeMode.values.length
          ? ThemeMode.values[themeIndex]
          : ThemeMode.system,
      defaultFilter: filterIndex != null &&
              filterIndex >= 0 &&
              filterIndex < ScanFilterType.values.length
          ? ScanFilterType.values[filterIndex]
          : ScanFilterType.magicColor,
      defaultPageSize: pageSizeIndex != null &&
              pageSizeIndex >= 0 &&
              pageSizeIndex < ExportPageSize.values.length
          ? ExportPageSize.values[pageSizeIndex]
          : ExportPageSize.a4,
      appLockEnabled: appLock ?? false,
      pinCode: pinCode,
      permissionPrimerShown: primerShown ?? false,
    );
  }

  AppSettings get current => settingsNotifier.value;

  Future<void> setThemeMode(ThemeMode mode) async {
    await _prefs.setInt(_keyTheme, mode.index);
    settingsNotifier.value = current.copyWith(themeMode: mode);
  }

  Future<void> setDefaultFilter(ScanFilterType filter) async {
    await _prefs.setInt(_keyDefaultFilter, filter.index);
    settingsNotifier.value = current.copyWith(defaultFilter: filter);
  }

  Future<void> setDefaultPageSize(ExportPageSize size) async {
    await _prefs.setInt(_keyDefaultPageSize, size.index);
    settingsNotifier.value = current.copyWith(defaultPageSize: size);
  }

  Future<void> setAppLock(bool enabled, {String? pin}) async {
    await _prefs.setBool(_keyAppLock, enabled);
    if (pin != null) {
      await _prefs.setString(_keyPinCode, pin);
      settingsNotifier.value =
          current.copyWith(appLockEnabled: enabled, pinCode: pin);
    } else {
      settingsNotifier.value = current.copyWith(appLockEnabled: enabled);
    }
  }

  Future<void> markPermissionPrimerShown() async {
    await _prefs.setBool(_keyPrimerShown, true);
    settingsNotifier.value = current.copyWith(permissionPrimerShown: true);
  }
}
