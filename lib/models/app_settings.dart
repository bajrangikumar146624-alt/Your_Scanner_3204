import 'package:flutter/material.dart';
import 'package:your_scanner/models/scan_page.dart';

class AppSettings {
  const AppSettings({
    this.themeMode = ThemeMode.system,
    this.defaultFilter = ScanFilterType.magicColor,
    this.defaultPageSize = ExportPageSize.a4,
    this.appLockEnabled = false,
    this.pinCode,
    this.permissionPrimerShown = false,
  });

  final ThemeMode themeMode;
  final ScanFilterType defaultFilter;
  final ExportPageSize defaultPageSize;
  final bool appLockEnabled;
  final String? pinCode;
  final bool permissionPrimerShown;

  AppSettings copyWith({
    ThemeMode? themeMode,
    ScanFilterType? defaultFilter,
    ExportPageSize? defaultPageSize,
    bool? appLockEnabled,
    String? pinCode,
    bool clearPin = false,
    bool? permissionPrimerShown,
  }) {
    return AppSettings(
      themeMode: themeMode ?? this.themeMode,
      defaultFilter: defaultFilter ?? this.defaultFilter,
      defaultPageSize: defaultPageSize ?? this.defaultPageSize,
      appLockEnabled: appLockEnabled ?? this.appLockEnabled,
      pinCode: clearPin ? null : (pinCode ?? this.pinCode),
      permissionPrimerShown:
          permissionPrimerShown ?? this.permissionPrimerShown,
    );
  }
}
