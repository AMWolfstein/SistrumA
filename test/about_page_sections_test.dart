import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/constants/app_info.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/screens/settings/about_page.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/utils/desktop_platform.dart';
import 'package:mornye/utils/settings_search_catalog.dart';
import 'package:mornye/widgets/settings_form.dart';

Future<void> _pumpAbout(
  WidgetTester tester, {
  required bool desktopForm,
}) async {
  tester.view.physicalSize = const Size(1200, 5000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  if (desktopForm) {
    debugDesktopPlatformOverride = true;
    addTearDown(() => debugDesktopPlatformOverride = null);
  }
  await tester.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        theme: MornyeTheme.build(Brightness.dark),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: desktopForm
              ? MornyeSettingsForm(
                  child: Navigator(
                    onGenerateRoute: (_) => MaterialPageRoute<void>(
                      builder: (_) => const AboutPage(),
                    ),
                  ),
                )
              : const AboutPage(),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  for (final (layout, desktopForm) in [('list', false), ('form', true)]) {
    testWidgets('$layout About page renders retained sections without '
        'translators', (tester) async {
      await _pumpAbout(tester, desktopForm: desktopForm);
      final l10n = lookupAppLocalizations(const Locale('en'));

      // Translators section, names and links are gone.
      for (final absent in [
        'Translators',
        'Traducteurs',
        'المترجمون',
        'Pedro Marcondes',
        'Credits 125',
        'Владислав',
        'Re*Index.(ot_inc)',
        'unkn0wn',
        'lunching1272',
        'Serhii Ilchenko',
        'Girl-lass',
        'Kaan',
        'BedirhanGltkn',
        'Mickael81',
        'BrandQc',
        'blackgold8282',
      ]) {
        expect(find.text(absent), findsNothing, reason: absent);
      }
      expect(find.byIcon(Icons.translate), findsNothing);

      // Contributors still render with their exact roles.
      expect(find.text('Contributors'), findsOneWidget);
      expect(find.text('zarzet'), findsOneWidget);
      expect(find.text(l10n.aboutMobileDeveloper), findsOneWidget);
      expect(find.text('Amonoman'), findsOneWidget);
      expect(find.text(l10n.aboutAppManager), findsOneWidget);
      expect(find.text('Ruubiiiii'), findsOneWidget);
      expect(find.text(l10n.aboutBackendContributor), findsOneWidget);

      // The lyrics links and credits still render.
      expect(find.text('Special Thanks'), findsOneWidget);
      expect(find.text('Zarz-LRC'), findsOneWidget);
      expect(find.text(l10n.lyricsProviderZarzLrcDesc), findsOneWidget);
      expect(find.text('Paxsenix'), findsOneWidget);
      expect(find.text(l10n.lyricsProviderPaxsenixDesc), findsOneWidget);
      expect(find.text('Links'), findsOneWidget);
      expect(find.text('Lyrics website'), findsOneWidget);
      expect(find.text('lyrics.zarz.moe'), findsOneWidget);

      // Removed upstream and donation links are gone.
      for (final absent in [
        'Support Development',
        'Buy the developer a coffee',
        'Donate',
        'Mobile source code',
        'Service status',
        'Report an issue',
        'Report any problems you encounter',
        'Feature request',
        'Suggest new features for the app',
        'Social',
        'Telegram Channel',
        'Telegram Community',
        'Announcements and updates',
        'Chat with other users',
        'status.zarz.moe',
        'github.com/mornyeapp/Mornye',
      ]) {
        expect(find.text(absent), findsNothing, reason: absent);
      }
      expect(find.textContaining('t.me/mornye'), findsNothing);
      expect(find.byIcon(Icons.telegram), findsNothing);

      // Third-party attribution and the app license stay.
      for (final (title, description) in [
        ('UniTune', l10n.aboutUnituneDesc),
        ('MusicBrainz', l10n.aboutMusicBrainzDesc),
        ('Radio Browser', l10n.aboutRadioBrowserDesc),
        ('Squigly', l10n.aboutSquiglyDesc),
        ('AutoEq', l10n.aboutAutoEqDesc),
      ]) {
        expect(find.text(title), findsOneWidget, reason: title);
        expect(find.text(description), findsOneWidget, reason: title);
      }
      expect(l10n.aboutAutoEqDesc, contains('MIT License'));
      expect(find.text('App'), findsOneWidget);
      final material = MaterialLocalizations.of(
        tester.element(find.byType(AboutPage)),
      );
      expect(find.text(material.licensesPageTitle), findsOneWidget);
      expect(find.text(AppInfo.license), findsOneWidget);
      expect(find.text(AppInfo.copyright), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  test('Settings search omits translators and keeps contributors', () {
    final l10n = lookupAppLocalizations(const Locale('en'));
    final about = SettingsSearchCatalog(l10n).about;
    expect(about.map((entry) => entry.title), isNot(contains('Translators')));
    expect(about.map((entry) => entry.title), [
      l10n.aboutVersion,
      l10n.aboutContributors,
    ]);
    expect(
      about.expand((entry) => entry.keywords),
      isNot(contains('translation credits')),
    );
    expect(
      about.expand((entry) => entry.keywords),
      isNot(contains('source code')),
    );
  });

  testWidgets('retained lyrics links still open their pages', (tester) async {
    const launcher = MethodChannel('plugins.flutter.io/url_launcher');
    final messenger = tester.binding.defaultBinaryMessenger;
    final opened = <String>[];
    messenger.setMockMethodCallHandler(launcher, (call) async {
      expect(call.method, 'launch');
      final arguments = Map<String, dynamic>.from(call.arguments as Map);
      opened.add(arguments['url'] as String);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(launcher, null));
    await _pumpAbout(tester, desktopForm: false);
    await tester.tap(find.text('Lyrics website'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Zarz-LRC'));
    await tester.pumpAndSettle();
    expect(opened, [
      'https://lyrics.zarz.moe',
      'https://api.zarz.moe/apple-music/docs',
    ]);
    expect(tester.takeException(), isNull);
  });
}
