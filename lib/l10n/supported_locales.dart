// The app's languages are English, Arabic and French. Every ARB in
// lib/l10n/arb is generated; a missing string falls back to English.

import 'package:flutter/widgets.dart';
import 'package:mornye/l10n/app_localizations.dart';

/// The locale the language setting names, or null to follow the device.
Locale? localeFromSetting(String setting) {
  if (setting == 'system' || setting.isEmpty) return null;
  final parts = setting.split('_');
  return parts.length == 2 ? Locale(parts[0], parts[1]) : Locale(parts[0]);
}

Locale _fallbackLocale(Iterable<Locale> supportedLocales) {
  for (final supportedLocale in supportedLocales) {
    if (supportedLocale.languageCode == 'en') {
      return supportedLocale;
    }
  }
  return supportedLocales.first;
}

/// The supported locale closest to [requestedLocale]: the same language,
/// then English.
Locale resolveSupportedLocale(
  Locale? requestedLocale,
  Iterable<Locale> supportedLocales,
) {
  if (requestedLocale != null) {
    for (final supportedLocale in supportedLocales) {
      if (supportedLocale.languageCode == requestedLocale.languageCode) {
        return supportedLocale;
      }
    }
  }
  return _fallbackLocale(supportedLocales);
}

/// The app's strings outside the widget tree, such as for the media browser
/// a car opens while the app is closed, in the language [setting] names.
AppLocalizations appLocalizationsFor(String setting) => lookupAppLocalizations(
  resolveSupportedLocale(
    localeFromSetting(setting) ??
        WidgetsBinding.instance.platformDispatcher.locales.firstOrNull,
    AppLocalizations.supportedLocales,
  ),
);
