import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/unified_library_item.dart';
import 'package:mornye/providers/download_history_provider.dart';
import 'package:mornye/providers/local_library_provider.dart';
import 'package:mornye/services/library_database.dart';
import 'package:mornye/services/link/link_library_jobs.dart';
import 'package:mornye/services/replaygain_service.dart';
import 'package:mornye/utils/logger.dart';
import 'package:mornye/widgets/app_snack_bar.dart';
import 'package:mornye/widgets/batch_progress_dialog.dart';
import 'package:mornye/widgets/link/link_library_actions.dart';
import 'package:mornye/widgets/sheet_pages.dart' show SheetFlow;

final _batchActionsLog = AppLogger('BatchActions');

/// Adds or removes ReplayGain tags for [selectedItems].
///
/// [onConfirmOpen] / [onConfirmClosed] let the caller hide and restore any
/// selection UI around the confirmation dialog; [onConfirmClosed] receives
/// whether the user confirmed.
Future<void> runBatchReplayGain(
  BuildContext sourceContext,
  List<UnifiedLibraryItem> selectedItems, {
  required VoidCallback onExitSelectionMode,
  bool remove = false,
  VoidCallback? onConfirmOpen,
  Future<void> Function(bool confirmed)? onConfirmClosed,
}) async {
  if (selectedItems.isEmpty) return;

  final container = ProviderScope.containerOf(sourceContext, listen: false);
  // The selection overlay can disappear when opening the confirmation dialog.
  final context = Navigator.of(sourceContext, rootNavigator: true).context;

  if (hasLinkLibrarySongs(container, selectedItems)) {
    onConfirmOpen?.call();
    var accepted = false;
    await runLinkLibraryAction(
      context,
      container,
      selectedItems,
      remove
          ? LinkLibraryAction.removeReplayGain
          : LinkLibraryAction.replayGain,
      onAccepted: () {
        accepted = true;
        if (sourceContext.mounted) onExitSelectionMode();
      },
    );
    if (context.mounted) await onConfirmClosed?.call(accepted);
    return;
  }

  onConfirmOpen?.call();

  final title = remove
      ? context.l10n.trackRemoveReplayGain
      : context.l10n.replayGainBatchConfirmTitle;
  final confirmed = await SheetFlow.run(context, (flow) async {
    final question = flow.question(
      title: title,
      message: remove
          ? context.l10n.replayGainRemoveConfirmMessage(selectedItems.length)
          : context.l10n.replayGainBatchConfirmMessage(selectedItems.length),
      confirmLabel: title,
      confirmIsDefault: true,
    );
    if (!(await question.ask() ?? false)) return false;
    await onConfirmClosed?.call(true);
    if (!context.mounted) return true;
    if (sourceContext.mounted) onExitSelectionMode();
    await _replayGainAll(
      context,
      container,
      flow,
      selectedItems,
      remove: remove,
    );
    return true;
  });
  if (!confirmed) await onConfirmClosed?.call(false);
}

Future<void> _replayGainAll(
  BuildContext context,
  ProviderContainer container,
  SheetFlow flow,
  List<UnifiedLibraryItem> selectedItems, {
  required bool remove,
}) async {
  int successCount = 0;
  var unsupportedDecoder = false;
  final total = selectedItems.length;

  Future<void> process(UnifiedLibraryItem item) async {
    try {
      final ok = remove
          ? await ReplayGainService.removeFromFile(item.filePath)
          : await ReplayGainService.applyToFile(
              item.filePath,
              onUnsupportedDecoder: () => unsupportedDecoder = true,
            );
      if (ok) {
        successCount++;
        try {
          if (item.historyItem case final history?) {
            await container
                .read(downloadHistoryProvider.notifier)
                .updateAudioMetadataForItem(
                  id: history.id,
                  hasReplayGain: !remove,
                  replayGainMetadataScanVersion: 1,
                );
          }
          if (item.localItem case final local?) {
            await LibraryDatabase.instance.updateAudioMetadata(
              local.id,
              hasReplayGain: !remove,
            );
          }
        } catch (e) {
          _batchActionsLog.w('Could not refresh ReplayGain availability: $e');
        }
      }
    } catch (_) {}
  }

  final l10n = context.l10n;
  var told = false;
  final message = await BatchProgressDialog.run(
    context: context,
    flow: flow,
    title: remove ? l10n.replayGainRemoving : l10n.replayGainBatchAnalyzing,
    total: total,
    icon: Icons.graphic_eq,
    canMinimize: true,
    single: true,
    onTold: () => told = true,
    action: (work) async {
      for (final (index, item) in selectedItems.indexed) {
        if (work.cancelled) break;
        work.update(
          current: index + 1,
          detail: item.trackName,
          cover: item.localCoverPath ?? item.coverUrl,
        );
        await process(item);
      }
      if (successCount > 0) {
        await container.read(localLibraryProvider.notifier).reloadFromStorage();
      }
      work.failed = successCount == 0;
      work.incomplete = successCount < total;
      return work.summary = [
        remove
            ? l10n.replayGainRemoveBatchSuccess(successCount, total)
            : l10n.replayGainBatchSuccess(successCount, total),
        if (unsupportedDecoder) l10n.replayGainUnsupportedDecoder,
      ].join('\n');
    },
  );
  flow.close();
  if (!told && context.mounted) {
    showAppSnackBar(context, content: Text(message));
  }
}
