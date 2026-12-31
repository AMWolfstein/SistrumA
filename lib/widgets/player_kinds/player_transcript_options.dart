import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:audio_service/audio_service.dart' show MediaItem;
import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/providers/transcript_provider.dart';
import 'package:mornye/services/spoken_transcript.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/utils/lyrics_parser.dart';
import 'package:mornye/widgets/app_alert_dialog.dart';
import 'package:mornye/widgets/app_bottom_sheet.dart';
import 'package:mornye/widgets/app_icon.dart';
import 'package:mornye/widgets/app_icon_button.dart';
import 'package:mornye/widgets/app_snack_bar.dart';
import 'package:mornye/widgets/desktop/context_menu.dart';
import 'package:mornye/widgets/lyrics_options_button.dart';
import 'package:mornye/widgets/lyrics_size_setting.dart';
import 'package:mornye/widgets/mornye_context_menu.dart';
import 'package:mornye/widgets/player_kinds/player_chapters_sheet.dart';
import 'package:mornye/widgets/player_kinds/player_kind_state.dart';
import 'package:mornye/widgets/settings_group.dart';
import 'package:mornye/widgets/song_menu/song_menu_sheet.dart';

/// What the transcript of [media] is stored and found under.
TranscriptItem transcriptItemOf(MediaItem media) => (
  id: media.id,
  source: media.extras?['source']?.toString() ?? '',
  episode: mediaKindOf(media) == MediaKind.episode,
);

/// The timing offset of one episode or book part.
String transcriptOffsetKey(TranscriptItem item) => 'spoken:${item.id}';

enum TranscriptAction { showTranslation, chapters, import, reset, display }

typedef _MenuEntry = (TranscriptAction, String, IconData, bool);

/// Runs [action] on the transcript of [media]. [data] is the transcript
/// shown, if any. Failures end in a snack bar.
Future<void> runTranscriptAction(
  BuildContext context,
  WidgetRef ref,
  TranscriptAction action, {
  required MediaItem media,
  ParsedLyrics? data,
}) async {
  final l10n = context.l10n;
  final item = transcriptItemOf(media);
  Future<bool> confirm(
    String title,
    String message,
    String label, {
    bool destructive = false,
  }) => showAppConfirmDialog(
    context,
    title: title,
    message: message,
    confirmLabel: label,
    destructive: destructive,
  );
  try {
    switch (action) {
      case TranscriptAction.showTranslation:
        final notifier = ref.read(settingsProvider.notifier);
        notifier.setPlayerShowTranslation(
          !ref.read(settingsProvider).playerShowTranslation,
        );
      case TranscriptAction.chapters:
        await showPlayerChaptersSheet(context);
      case TranscriptAction.import:
        final imported = await _pickTranscript();
        if (imported == null || !context.mounted) return;
        await ref.read(transcriptStoreProvider).save(item.id, imported);
        ref.invalidate(transcriptProvider(item));
      case TranscriptAction.reset:
        if (!await confirm(
              l10n.transcriptReset,
              l10n.transcriptResetInfo,
              l10n.dialogRemove,
              destructive: true,
            ) ||
            !context.mounted) {
          return;
        }
        await ref.read(transcriptStoreProvider).removeSelected(item.id);
        ref.invalidate(transcriptProvider(item));
      case TranscriptAction.display:
        await _showDisplaySheet(context, item, media, synced: data?.synced);
    }
  } on Object {
    if (context.mounted) {
      showAppSnackBar(context, content: Text(l10n.transcriptFailed));
    }
  }
}

/// A timed SRT, VTT or LRC file the person picks, or null when they cancel.
Future<ParsedLyrics?> _pickTranscript() async {
  final files = await FilePicker.pickFiles(type: FileType.any);
  if (files.isEmpty) return null;
  final file = files.first;
  final type = file.extension?.toLowerCase();
  if (!const ['srt', 'vtt', 'lrc'].contains(type) ||
      (await file.length() ?? 0) > maxTranscriptBytes) {
    throw const FormatException();
  }
  final bytes = BytesBuilder(copy: false);
  await for (final chunk in file.readAsByteStream()) {
    if (bytes.length + chunk.length > maxTranscriptBytes) {
      throw const FormatException();
    }
    bytes.add(chunk);
  }
  final data = await decodeTranscript(utf8.decode(bytes.takeBytes()), type!);
  if (data.isEmpty || !data.synced) throw const FormatException();
  return data;
}

/// Text size and the item's own timing, laid out as the lyrics timing sheet.
Future<void> _showDisplaySheet(
  BuildContext context,
  TranscriptItem item,
  MediaItem media, {
  bool? synced,
}) {
  final l10n = context.l10n;
  return showAppBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    backgroundColor: Theme.of(context).colorScheme.surfaceContainerHigh,
    title: l10n.transcriptAppearance,
    maxHeightFactor: 0.85,
    dialogSize: AppDialogSize.compact,
    builder: (_) => SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 16),
      child: SettingsGroup(
        connected: true,
        children: [
          const LyricsSizeSetting(),
          if (synced == true)
            SongLyricsOffsetSetting(
              songKey: transcriptOffsetKey(item),
              title: l10n.transcriptTiming,
              subtitle: media.title.trim().isEmpty ? null : media.title,
            ),
        ],
      ),
    ),
  );
}

/// The transcript's menu, a round button over the end of the text as the
/// lyrics options are. Hidden while there is neither a transcript nor
/// chapters.
class TranscriptOptionsButton extends ConsumerStatefulWidget {
  const TranscriptOptionsButton({
    super.key,
    required this.colorScheme,
    this.onOpenChanged,
  });

  final ColorScheme colorScheme;

  /// Reports the menu opening and closing, so auto-hiding controls wait.
  final ValueChanged<bool>? onOpenChanged;

  @override
  ConsumerState<TranscriptOptionsButton> createState() =>
      _TranscriptOptionsButtonState();
}

class _TranscriptOptionsButtonState
    extends ConsumerState<TranscriptOptionsButton> {
  bool _open = false;

  void _setOpen(bool open) {
    if (!mounted) {
      if (!open) widget.onOpenChanged?.call(false);
      return;
    }
    setState(() => _open = open);
    widget.onOpenChanged?.call(open);
  }

  @override
  Widget build(BuildContext context) {
    final media = ref.watch(currentMediaItemProvider).value;
    if (media == null || !mediaKindOf(media).isSpoken) {
      return const SizedBox.shrink();
    }
    final data = ref.watch(transcriptProvider(transcriptItemOf(media))).value;
    final chapters = ref.watch(playerChaptersProvider).isNotEmpty;
    if (data == null && !chapters) return const SizedBox.shrink();
    final translated =
        data?.lines.any(
          (line) => line.translation?.trim().isNotEmpty == true,
        ) ==
        true;
    final l10n = context.l10n;
    // Tinted as the lyrics options button, easing while the menu is open.
    return PlayerOptionsTint(
      colorScheme: widget.colorScheme,
      open: _open,
      builder: (buttonContext, foreground, background) =>
          AppIconButton.filledTonal(
            key: const ValueKey('transcript-options'),
            tooltip: l10n.transcriptOptions,
            icon: const AppIcon.adaptive(Icons.tune_rounded),
            style: IconButton.styleFrom(
              foregroundColor: foreground,
              backgroundColor: background,
            ),
            onPressed: () => _showMenu(
              buttonContext,
              media,
              data,
              chapters: chapters,
              translated: translated == true,
            ),
          ),
    );
  }

  Future<void> _showMenu(
    BuildContext buttonContext,
    MediaItem media,
    ParsedLyrics? data, {
    required bool chapters,
    required bool translated,
  }) async {
    final l10n = context.l10n;
    final shown = ref.read(settingsProvider).playerShowTranslation;
    // Reading the text, where it comes from and how it looks.
    final groups = <List<_MenuEntry>>[
      [
        if (translated)
          (
            TranscriptAction.showTranslation,
            shown
                ? l10n.nowPlayingHideTranslation
                : l10n.nowPlayingShowTranslation,
            Icons.translate_rounded,
            false,
          ),
        if (chapters)
          (
            TranscriptAction.chapters,
            l10n.playerChapters,
            Icons.format_list_numbered,
            false,
          ),
      ],
      [
        (
          TranscriptAction.import,
          l10n.transcriptImport,
          Icons.file_open_outlined,
          false,
        ),
        if (data?.provider == TranscriptStore.selectedProvider)
          (TranscriptAction.reset, l10n.transcriptReset, Icons.restore, false),
      ],
      if (data != null)
        [
          (
            TranscriptAction.display,
            l10n.transcriptAppearance,
            Icons.text_fields,
            false,
          ),
        ],
    ]..removeWhere((group) => group.isEmpty);
    // Wide enough that no label wraps: a dense row's 16 pt label after its
    // 22 pt glyph, a 12 pt gap and 16 pt margins.
    var menuWidth = 240.0;
    for (final group in groups) {
      for (final (_, label, _, _) in group) {
        final painter = TextPainter(
          text: TextSpan(
            text: label,
            style: Theme.of(
              context,
            ).textTheme.bodyLarge?.copyWith(fontSize: 16),
          ),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout();
        final width = painter.width.ceilToDouble() + 22 + 12 + 32 + 4;
        if (width > menuWidth) menuWidth = width;
        painter.dispose();
      }
    }
    _setOpen(true);
    TranscriptAction? action;
    try {
      final anchor = mornyeMenuAnchor(buttonContext);
      if (context.isMornye) {
        action = await showMornyeContextMenu<TranscriptAction>(
          context: buttonContext,
          anchor: anchor,
          preferAbove: true,
          maxWidth: menuWidth,
          builder: (menuContext) => MornyeContextMenu(
            dense: true,
            groups: [
              for (final group in groups)
                [
                  for (final (value, label, icon, destructive) in group)
                    MornyeMenuAction(
                      icon: icon,
                      label: label,
                      destructive: destructive,
                      onPressed: () => Navigator.of(menuContext).pop(value),
                    ),
                ],
            ],
          ),
        );
      } else {
        await showSongMenu(
          buttonContext,
          at: anchor?.topRight,
          aboveEnd: true,
          lifts: false,
          menu: (_, _) => SongMenu(
            flat: true,
            subject: MenuSubject(
              title: media.title,
              subtitle: media.artist,
              art: media.artUri?.toString(),
              icon: Icons.podcasts,
            ),
            groups: [
              [
                for (final group in groups)
                  for (final (value, label, icon, destructive) in group)
                    ContextMenuAction(
                      icon: icon,
                      label: label,
                      kind: _kindOf(value),
                      destructive: destructive,
                      onSelected: () => runTranscriptAction(
                        context,
                        ref,
                        value,
                        media: media,
                        data: data,
                      ),
                    ),
              ],
            ],
          ),
        );
      }
      if (action != null && mounted) {
        await runTranscriptAction(
          context,
          ref,
          action,
          media: media,
          data: data,
        );
      }
    } finally {
      _setOpen(false);
    }
  }
}

/// The actions that go on in the menu's own sheet.
MenuKind? _kindOf(TranscriptAction action) => switch (action) {
  TranscriptAction.chapters || TranscriptAction.display => MenuKind.hostedTool,
  TranscriptAction.reset => MenuKind.asks,
  TranscriptAction.import || TranscriptAction.showTranslation => null,
};
