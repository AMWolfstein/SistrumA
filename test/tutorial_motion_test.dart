import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/screens/onboarding/onboarding_flow.dart';
import 'package:mornye/screens/tutorial_screen.dart';
import 'package:mornye/theme/app_theme.dart';

import 'support/fixed_settings.dart';
import 'support/pump_frames.dart';

Future<ProviderContainer> _pumpTutorial(
  WidgetTester tester, {
  Size size = const Size(400, 800),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final container = ProviderContainer(
    overrides: [settingsProvider.overrideWith(FixedSettingsNotifier.new)],
  );
  addTearDown(container.dispose);
  final router = GoRouter(
    initialLocation: '/tutorial',
    routes: [
      GoRoute(path: '/', builder: (_, _) => const Text('home')),
      GoRoute(path: '/tutorial', builder: (_, _) => const TutorialScreen()),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        theme: AppTheme.light(),
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        routerConfig: router,
      ),
    ),
  );
  await pumpFrames(tester, 40);
  return container;
}

void main() {
  testWidgets('TutorialScreen hosts the shared onboarding tour on a phone', (
    tester,
  ) async {
    await _pumpTutorial(tester);
    expect(find.byType(OnboardingFlow), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('^Add what you need')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('TutorialScreen completes the tutorial and returns home', (
    tester,
  ) async {
    final container = await _pumpTutorial(tester);
    final flow = tester.widget<OnboardingFlow>(find.byType(OnboardingFlow));
    await flow.onDone();
    await pumpFrames(tester, 40);
    expect(container.read(settingsProvider).hasCompletedTutorial, isTrue);
    expect(find.text('home'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('TutorialScreen keeps the shared tour on a tablet viewport', (
    tester,
  ) async {
    await _pumpTutorial(tester, size: const Size(800, 1280));
    expect(find.byType(OnboardingFlow), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('^Add what you need')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
