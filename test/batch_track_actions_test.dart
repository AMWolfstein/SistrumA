import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/controllers/batch_track_actions.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/library_database_models.dart';
import 'package:mornye/models/selection_action_id.dart';
import 'package:mornye/models/unified_library_item.dart';
import 'package:mornye/services/link/link_library_jobs.dart';
import 'package:mornye/theme/app_theme.dart';
import 'package:mornye/widgets/song_menu/menu_kind.dart';

void main() {
  for (final mornye in [false, true]) {
    test('batch action enums omit convert ($mornye)', () {
      expect(
        SelectionActionId.values.map((action) => action.name),
        isNot(contains('convert')),
      );
      expect(
        MenuKind.values.map((kind) => kind.name),
        isNot(contains('convert')),
      );
      expect(
        LinkLibraryAction.values.map((action) => action.name),
        isNot(contains('convert')),
      );
    });
  }

  testWidgets('an empty ReplayGain batch returns without a dialog', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.light(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => runBatchReplayGain(
                  context,
                  const [],
                  onExitSelectionMode: () {},
                ),
                child: const Text('Run'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Run'));
    await tester.pumpAndSettle();
    expect(find.text('Run'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('cancelling ReplayGain keeps selection and reports false', (
    tester,
  ) async {
    var exited = false;
    bool? confirmed;
    final item = UnifiedLibraryItem.fromLocalLibrary(
      LocalLibraryItem(
        id: 'track-1',
        trackName: 'Track',
        artistName: 'Artist',
        albumName: 'Album',
        filePath: '/music/track.flac',
        format: 'flac',
        scannedAt: DateTime(2026),
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.light(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => runBatchReplayGain(
                  context,
                  [item],
                  onExitSelectionMode: () => exited = true,
                  onConfirmClosed: (value) async => confirmed = value,
                ),
                child: const Text('ReplayGain'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('ReplayGain'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(exited, isFalse);
    expect(confirmed, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('batch remove ReplayGain asks with remove wording', (
    tester,
  ) async {
    final l10n = lookupAppLocalizations(const Locale('en'));
    final item = UnifiedLibraryItem.fromLocalLibrary(
      LocalLibraryItem(
        id: 'track-1',
        trackName: 'Track',
        artistName: 'Artist',
        albumName: 'Album',
        filePath: '/music/track.flac',
        format: 'flac',
        scannedAt: DateTime(2026),
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.light(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => runBatchReplayGain(
                  context,
                  [item],
                  remove: true,
                  onExitSelectionMode: () {},
                ),
                child: const Text('Remove ReplayGain'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Remove ReplayGain').first);
    await tester.pumpAndSettle();
    expect(find.text(l10n.replayGainRemoveConfirmMessage(1)), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  test('localized menu wording no longer advertises conversion', () {
    final en = lookupAppLocalizations(const Locale('en'));
    expect(en.songMenuTools, 'Edit and manage');
    expect(en.linkPermissionFilesSubtitle, isNot(contains('convert')));
    expect(en.linkFileJobsSubtitle('PC'), isNot(contains('conversion')));
    expect(en.linkFileJobsEmptyMessage, isNot(contains('conversion')));
    expect(en.linkDesktopFileJobsEmptyMessage, isNot(contains('conversion')));
  });
}
