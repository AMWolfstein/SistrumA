import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/services/audio_analysis_cache.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/utils/desktop_platform.dart';
import 'package:mornye/widgets/app_content_card.dart';
import 'package:mornye/widgets/audio_analysis_widget.dart';
import 'package:mornye/widgets/desktop/desktop_info_section.dart';
import 'package:mornye/widgets/settings_form.dart';
import 'package:mornye/widgets/settings_form_choice.dart';

Widget _app(Widget child) => ProviderScope(
  child: MaterialApp(
    theme: MornyeTheme.build(Brightness.dark),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: SingleChildScrollView(child: child)),
  ),
);

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('analysis-desktop-');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (_) async => '${root.path}/support',
    );
  });

  tearDown(() async {
    debugDesktopPlatformOverride = null;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    await root.delete(recursive: true);
  });

  Future<void> showAnalysis(
    WidgetTester tester, {
    required bool desktop,
  }) async {
    debugDesktopPlatformOverride = desktop;
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final path = '${root.path}/song.flac';
    await tester.runAsync(() async {
      await File(path).writeAsBytes([1, 2, 3, 4]);
      await AudioAnalysisDiskCache.saveToCache(
        path,
        AudioAnalysisData(
          filePath: path,
          fileSize: 4,
          codec: 'flac',
          sampleRate: 44100,
          channels: 2,
          bitsPerSample: 16,
          duration: 200,
          bitrate: 900000,
          bitDepth: '16-bit',
          dynamicRange: 12,
          peakAmplitude: -1,
          rmsLevel: -13,
          totalSamples: 8820000,
        ),
      );
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawRect(
        const Rect.fromLTWH(0, 0, 8, 4),
        Paint()..color = Colors.orange,
      );
      final image = await recorder.endRecording().toImage(8, 4);
      await AudioAnalysisDiskCache.saveSpectrogramToCache(
        path,
        image,
        channel: -1,
      );
    });
    await tester.pumpWidget(_app(AudioAnalysisCard(filePath: path)));
    for (
      var i = 0;
      i < 50 &&
          find
              .byKey(const ValueKey('audio-analysis-save-spectrogram'))
              .evaluate()
              .isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
  }

  testWidgets('Mornye on a computer lists the analysis as labeled rows', (
    tester,
  ) async {
    await showAnalysis(tester, desktop: true);

    expect(find.byType(AppContentCard), findsNothing);
    expect(find.text('Codec: '), findsNothing);
    final label = tester.widget<Text>(find.text('Dynamic Range'));
    expect(label.style?.fontSize, 12);
    expect(label.textAlign, TextAlign.end);
    final value = find.descendant(
      of: find.byType(DesktopInfoRow),
      matching: find.text('12.00 dB'),
    );
    expect(tester.widget<Text>(value).style?.fontSize, 13);
    expect(
      tester.widget(find.byKey(const ValueKey('audio-analysis-compare'))),
      isA<SettingsFormPushButton>(),
    );
    // The channel choice is a pop-up, and the plot sits on the window.
    expect(find.byType(SettingsFormPopUp), findsOneWidget);
    expect(
      find.byKey(const ValueKey('audio-analysis-save-spectrogram')),
      findsOneWidget,
    );
    expect(find.text('Sample Rate: 44100 Hz  ·  Nyquist: 22.1 kHz'), findsOne);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a phone keeps the analysis card and its chips', (tester) async {
    await showAnalysis(tester, desktop: false);

    expect(find.byType(AppContentCard), findsWidgets);
    expect(find.text('Codec: '), findsOneWidget);
    expect(find.byType(DesktopInfoRow), findsNothing);
    expect(find.byType(SettingsFormPopUp), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
