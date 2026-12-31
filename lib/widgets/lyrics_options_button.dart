import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/controllers/player_metadata_controller.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/providers/lyrics_translation_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/providers/song_lyrics_offset_provider.dart';
import 'package:mornye/services/lyrics_translation.dart';
import 'package:mornye/services/lyrics_translation_languages.dart';
import 'package:mornye/services/network_storage_service.dart';
import 'package:mornye/theme/app_motion.dart';
import 'package:mornye/utils/logger.dart';
import 'package:mornye/utils/lyrics_parser.dart';
import 'package:mornye/widgets/app_bottom_sheet.dart';
import 'package:mornye/widgets/settings_group.dart';
import 'package:mornye/widgets/app_icon.dart';
import 'package:mornye/widgets/app_icon_button.dart';
import 'package:mornye/widgets/app_snack_bar.dart';
import 'package:mornye/widgets/lyrics_editor_sheet.dart';
import 'package:mornye/widgets/lyrics_provider_picker.dart';
import 'package:mornye/widgets/lyrics_translation_editor_sheet.dart';
import 'package:mornye/widgets/lyrics_accessibility.dart';
import 'package:mornye/widgets/lyrics_options_activity.dart';
import 'package:mornye/widgets/lyrics_size_setting.dart';
import 'package:mornye/widgets/desktop/context_menu.dart'
    show ContextMenuAction;
import 'package:mornye/widgets/mornye_context_menu.dart';
import 'package:mornye/widgets/player_lyrics_controls.dart';
import 'package:mornye/widgets/sheet_choice_settle.dart';
import 'package:mornye/widgets/sheet_pages.dart';
import 'package:mornye/widgets/song_menu/menu_kind.dart';
import 'package:mornye/widgets/song_menu/song_menu_sheet.dart';

final _log = AppLogger('LyricsOptions');

/// Picks a target language: rows that apply on tap. [appDefaultLabel] adds
/// a first row, returned as an empty code, that follows the app language.
Future<String?> showLyricsLanguagePicker(
  BuildContext context, {
  required String title,
  required String selected,
  required String appDefaultLabel,
}) => showAppModalBottomSheet<String>(
  context: context,
  useRootNavigator: true,
  isScrollControlled: true,
  builder: (_) => LyricsLanguagePage(
    title: title,
    selected: selected,
    appDefaultLabel: appDefaultLabel,
  ),
);

/// The languages of [showLyricsLanguagePicker] as a step of a [SheetFlow],
/// answered with the code picked.
class LyricsLanguagePage extends StatelessWidget {
  const LyricsLanguagePage({
    super.key,
    required this.title,
    required this.selected,
    required this.appDefaultLabel,
  });

  final String title;
  final String selected;
  final String appDefaultLabel;

  @override
  Widget build(BuildContext context) => AppScrollableSheet(
    keyboardInside: true,
    builder: (context, controller) => AppBottomSheet(
      title: title,
      child: _LyricsLanguageList(
        controller: controller,
        selected: selected,
        appDefaultLabel: appDefaultLabel,
      ),
    ),
  );
}

/// The language rows. In the Material style the check moves to the row
/// picked before the sheet closes.
class _LyricsLanguageList extends StatefulWidget {
  const _LyricsLanguageList({
    required this.controller,
    required this.selected,
    required this.appDefaultLabel,
  });

  final ScrollController controller;
  final String selected;
  final String appDefaultLabel;

  @override
  State<_LyricsLanguageList> createState() => _LyricsLanguageListState();
}

class _LyricsLanguageListState extends State<_LyricsLanguageList>
    with SingleTickerProviderStateMixin, SheetChoiceSettle {
  late String _selected = widget.selected;

  void _choose(String code) => settleThen(
    () => SheetFlow.answer(context, code),
    show: () => _selected = code,
  );

  @override
  Widget build(BuildContext context) {
    final count = lyricsTranslationLanguages.length + 1;
    return ListView.builder(
      controller: widget.controller,
      padding: const EdgeInsets.only(bottom: 16),
      itemCount: count,
      itemBuilder: (context, index) {
        final language = index == 0
            ? null
            : lyricsTranslationLanguages[index - 1];
        return ConnectedGroupRow(
          index: index,
          count: count,
          child: language == null
              ? AppSheetOption.choice(
                  title: Text(widget.appDefaultLabel),
                  selected: _selected.isEmpty,
                  onTap: () => _choose(''),
                )
              : AppSheetOption.choice(
                  key: ValueKey('lyrics-language-${language.code}'),
                  title: Text(language.nativeName),
                  subtitle: language.nativeName == language.englishName
                      ? null
                      : Text(language.englishName),
                  selected: language.code == _selected,
                  onTap: () => _choose(language.code),
                ),
        );
      },
    );
  }
}

/// A round player options button's glyph and fill: a light veil at rest,
/// nearly solid while its menu or editor is open. Material eases between.
class PlayerOptionsTint extends StatelessWidget {
  const PlayerOptionsTint({
    super.key,
    required this.colorScheme,
    required this.open,
    required this.builder,
  });

  final ColorScheme colorScheme;
  final bool open;
  final Widget Function(
    BuildContext context,
    Color foreground,
    Color background,
  )
  builder;

  @override
  Widget build(BuildContext context) {
    if (!materialRefreshedLayout(context)) {
      return builder(
        context,
        open ? colorScheme.surface : colorScheme.onSurface,
        colorScheme.onSurface.withValues(alpha: open ? 0.85 : 0.16),
      );
    }
    final motion = AppMotion.effectsFast(
      context,
      const AppMotionSpec(Duration.zero, Curves.linear),
    );
    return TweenAnimationBuilder<double>(
      tween: Tween(end: open ? 1 : 0),
      duration: motion.duration,
      curve: motion.curve,
      builder: (context, t, _) => builder(
        context,
        Color.lerp(colorScheme.onSurface, colorScheme.surface, t)!,
        colorScheme.onSurface.withValues(alpha: 0.16 + 0.69 * t),
      ),
    );
  }
}

/// The player's lyrics menu: pronunciation and translation toggles, the
/// translation editor, and the timing of synced lyrics. Hidden when it would
/// offer nothing.
class LyricsOptionsButton extends ConsumerStatefulWidget {
  const LyricsOptionsButton({
    super.key,
    required this.metadata,
    required this.colorScheme,
    this.onOpenChanged,
  });

  final PlayerMetadataController metadata;
  final ColorScheme colorScheme;

  /// Reports the menu opening and closing, so auto-hiding controls wait.
  final ValueChanged<bool>? onOpenChanged;

  @override
  ConsumerState<LyricsOptionsButton> createState() =>
      _LyricsOptionsButtonState();
}

class _LyricsOptionsButtonState extends ConsumerState<LyricsOptionsButton> {
  bool _open = false;
  bool _hidden = false;
  bool _hovered = false;
  bool _focused = false;
  bool _canHide = false;
  Timer? _hideTimer;
  ValueListenable<(int, bool)>? _activity;
  ParsedLyrics? _lastLyrics;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final activity = LyricsOptionsActivity.maybeOf(context);
    if (identical(activity, _activity)) return;
    _activity?.removeListener(_reveal);
    _activity = activity;
    _activity?.addListener(_reveal);
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _activity?.removeListener(_reveal);
    super.dispose();
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    if (!_canHide ||
        _hidden ||
        _open ||
        _hovered ||
        _focused ||
        _activity?.value.$2 == true) {
      return;
    }
    _hideTimer = Timer(const Duration(seconds: 5), () {
      if (!mounted || ModalRoute.of(context)?.isCurrent == false) return;
      setState(() => _hidden = true);
    });
  }

  void _reveal() {
    if (_hidden) setState(() => _hidden = false);
    _scheduleHide();
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(lyricsTranslationProvider.select((s) => s.results));
    final selectedSettings = ref.watch(
      settingsProvider.select(
        (s) => (
          autoHideA11y: s.autoHideLyricsControlsWithAccessibility,
          autoSave: s.lyricsTranslationAutoSave,
          romanize: s.lyricsRomanize,
          romanizeMain: s.lyricsRomanizedMainLine,
          locale: s.locale,
          translationLang: s.lyricsTranslationLanguage,
        ),
      ),
    );
    // The button sits over lyric text, so it fades whether or not the
    // player's own controls stay. Accessible navigation keeps it unless
    // hiding was chosen there.
    final autoHide =
        !LyricsAccessibility.accessibleNavigationOf(context) ||
        selectedSettings.autoHideA11y;
    return ListenableBuilder(
      listenable: widget.metadata,
      builder: (context, _) {
        final button = _buildButton(context);
        final canHide = autoHide && button != null && _activity != null;
        final lyrics = widget.metadata.lyrics;
        if (_canHide != canHide || !identical(_lastLyrics, lyrics)) {
          _canHide = canHide;
          _lastLyrics = lyrics;
          _hidden = false;
          _scheduleHide();
        }
        if (button == null) return _faded(null);
        return _faded(
          Focus(
            onFocusChange: (focused) {
              _focused = focused;
              _reveal();
            },
            child: MouseRegion(
              onEnter: (_) {
                _hovered = true;
                _reveal();
              },
              onExit: (_) {
                _hovered = false;
                _scheduleHide();
              },
              child: PlayerLyricsControlsVisibility(
                hidden: _hidden,
                child: button,
              ),
            ),
          ),
        );
      },
    );
  }

  /// Leaves while the next song's lyrics load, and comes back with them.
  Widget _faded(Widget? button) {
    final motion = AppMotion.effectsFast(
      context,
      const AppMotionSpec(Duration(milliseconds: 150), Curves.easeOut),
    );
    return IgnorePointer(
      ignoring: button == null,
      child: ExcludeSemantics(
        excluding: button == null,
        child: AnimatedSwitcher(
          duration: motion.duration,
          switchInCurve: motion.curve,
          switchOutCurve: motion.leaving,
          child: button ?? const SizedBox.shrink(key: ValueKey(0)),
        ),
      ),
    );
  }

  Widget? _buildButton(BuildContext context) {
    final metadata = widget.metadata;
    if (metadata.loading || metadata.lyrics.isEmpty) return null;
    final canEdit = canEditPlayerLyrics(metadata);
    final canChoose = canChoosePlayerLyrics(metadata);
    final original = metadata.lyrics;
    final lyrics = ref
        .read(lyricsTranslationProvider.notifier)
        .display(original);
    final source = LyricsTranslationSource.cached(original);
    // The offline romanization can be hidden too, though it is never saved.
    final pronunciation = ref
        .read(lyricsTranslationProvider.notifier)
        .shown(original)
        .lines
        .any((line) => line.romanization?.trim().isNotEmpty == true);
    final translation = lyricsHaveTranslation(lyrics);
    final canSaveTranslation =
        metadata.canSaveTranslations &&
        lyricsTranslationUnsaved(original, lyrics);
    // A translation can be written or edited by hand as long as the song
    // has lines to translate and the translation can be saved with it.
    final canEditTranslation = metadata.canSaveTranslations && !source.isEmpty;
    // Synced lyrics can always be timed, for this song or every song.
    final timing = original.synced;
    if (canSaveTranslation &&
        ref.read(settingsProvider).lyricsTranslationAutoSave) {
      _scheduleAutoSave(lyrics);
    }
    final language = pronunciation || translation || canEditTranslation;
    if (!language && !timing && !canChoose) {
      return canEdit ? _editButton(context) : null;
    }
    return _openTint(
      context,
      (buttonContext, foreground, background) => AppIconButton.filledTonal(
        // Without language choices the menu holds timing (and editing), so
        // a language glyph would mislead.
        key: ValueKey(language ? 'lyrics-language-options' : 'lyrics-options'),
        tooltip: language
            ? context.l10n.nowPlayingLyricsLanguageOptions
            : context.l10n.lyricsOffsetOptions,
        icon: language
            ? const AppIcon.adaptive(Icons.translate_rounded)
            : const AppIcon.adaptive(Icons.tune_rounded),
        style: IconButton.styleFrom(
          foregroundColor: foreground,
          backgroundColor: background,
        ),
        onPressed: () => _showMenu(
          buttonContext,
          pronunciation: pronunciation,
          translation: translation,
          canSaveTranslation: canSaveTranslation,
          canEditTranslation: canEditTranslation,
          canChoose: canChoose,
          canEdit: canEdit,
          timing: timing,
        ),
      ),
    );
  }

  /// The button alone when editing is the only option, as for plain lyrics.
  Widget _editButton(BuildContext context) => _openTint(
    context,
    (context, foreground, background) => AppIconButton.filledTonal(
      key: const ValueKey('lyrics-edit'),
      tooltip: context.l10n.lyricsEditTitle,
      icon: const AppIcon.adaptive(Icons.edit_note),
      style: IconButton.styleFrom(
        foregroundColor: foreground,
        backgroundColor: background,
      ),
      onPressed: _edit,
    ),
  );

  Widget _openTint(
    BuildContext context,
    Widget Function(BuildContext context, Color foreground, Color background)
    builder,
  ) => PlayerOptionsTint(
    colorScheme: widget.colorScheme,
    open: _open,
    builder: builder,
  );

  Future<void> _edit() async {
    _setOpen(true);
    try {
      await openLyricsEditor(context, widget.metadata);
    } finally {
      _setOpen(false);
    }
  }

  void _setOpen(bool open) {
    if (!mounted) {
      // Rebuilt away (a song loading) while open: the player still waits.
      if (!open) widget.onOpenChanged?.call(false);
      return;
    }
    setState(() => _open = open);
    _reveal();
    widget.onOpenChanged?.call(open);
  }

  Future<void> _showMenu(
    BuildContext buttonContext, {
    required bool pronunciation,
    required bool translation,
    required bool canSaveTranslation,
    required bool canEditTranslation,
    required bool canChoose,
    required bool canEdit,
    required bool timing,
  }) async {
    final settings = ref.read(settingsProvider);
    final l10n = context.l10n;
    final showsBoth = settings.playerShowPronunciation;
    final romanizedMain = settings.lyricsRomanizedMainLine;
    final actions = <(String, String, IconData)>[
      if (pronunciation) ...[
        // The line under the main one: the original while they are swapped.
        (
          'pronunciation',
          romanizedMain
              ? (showsBoth
                    ? l10n.nowPlayingHideOriginal
                    : l10n.nowPlayingShowOriginal)
              : (showsBoth
                    ? l10n.nowPlayingHidePronunciation
                    : l10n.nowPlayingShowPronunciation),
          romanizedMain
              ? (showsBoth
                    ? Icons.visibility_off_outlined
                    : Icons.visibility_outlined)
              : (showsBoth
                    ? Icons.voice_over_off_outlined
                    : Icons.record_voice_over_outlined),
        ),
        (
          'mainLine',
          romanizedMain
              ? l10n.lyricsOriginalMainLine
              : l10n.lyricsRomanizedMainLine,
          Icons.swap_vert_rounded,
        ),
      ],
      if (translation)
        (
          'translation',
          settings.playerShowTranslation
              ? l10n.nowPlayingHideTranslation
              : l10n.nowPlayingShowTranslation,
          Icons.translate_rounded,
        ),
      if (canSaveTranslation)
        ('saveTranslation', l10n.nowPlayingSaveTranslation, Icons.save_alt),
      if (canEditTranslation)
        (
          'editTranslation',
          translation
              ? l10n.lyricsTranslationEditTitle
              : l10n.lyricsTranslationAddTitle,
          Icons.edit_outlined,
        ),
      if (timing) ('timing', l10n.lyricsOffset, Icons.timer_outlined),
      if (canChoose) ('choose', l10n.lyricsPickerTitle, Icons.manage_search),
      if (canEdit) ('edit', l10n.lyricsEditTitle, Icons.edit_note),
    ];
    _setOpen(true);
    // What a row opens keeps the player's controls visible until it closes.
    try {
      final anchor = mornyeMenuAnchor(buttonContext);
      if (materialRefreshedLayout(context)) {
        await _showSongMenu(buttonContext, actions, anchor);
        return;
      }
      var menuWidth = 240.0;
      for (final (_, label, _) in actions) {
        final painter = TextPainter(
          text: TextSpan(
            text: label,
            style: Theme.of(
              context,
            ).textTheme.bodyLarge?.copyWith(fontSize: 15),
          ),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout();
        if (painter.width + 80 > menuWidth) menuWidth = painter.width + 80;
        painter.dispose();
      }
      final String? action = await showMornyeContextMenu<String>(
        context: buttonContext,
        anchor: anchor,
        preferAbove: true,
        maxWidth: menuWidth,
        builder: (menuContext) => MornyeContextMenu(
          dense: true,
          groups: [
            [
              for (final (value, label, icon) in actions)
                MornyeMenuAction(
                  icon: icon,
                  label: label,
                  onPressed: () => Navigator.of(menuContext).pop(value),
                ),
            ],
          ],
        ),
      );
      if (action != null) await _run(action);
    } finally {
      _setOpen(false);
    }
  }

  /// Material's menu of [actions]: what a row opens is its next page.
  Future<void> _showSongMenu(
    BuildContext buttonContext,
    List<(String, String, IconData)> actions,
    Rect? anchor,
  ) async {
    Future<void>? work;
    await showSongMenu(
      buttonContext,
      at: anchor?.topRight,
      aboveEnd: true,
      lifts: false,
      menu: (_, _) => SongMenu(
        subject: switch (widget.metadata.item) {
          final item? => MenuSubject(
            title: item.title,
            subtitle: item.artist,
            art: item.artUri?.toString(),
            icon: Icons.lyrics_outlined,
          ),
          null => null,
        },
        flat: true,
        groups: [
          [
            for (final (value, label, icon) in actions)
              ContextMenuAction(
                icon: icon,
                label: label,
                kind: switch (value) {
                  'pronunciation' ||
                  'mainLine' ||
                  'translation' => MenuKind.value,
                  'timing' || 'choose' => MenuKind.hostedValue,
                  // Too wide for the panel beside a computer's menu.
                  'edit' || 'editTranslation' => MenuKind.roomyTool,
                  _ => null,
                },
                onSelected: () => work = _run(value),
              ),
          ],
        ],
      ),
    );
    await work;
  }

  /// Does what a row of the menu says; done once what it opened has closed.
  Future<void> _run(String action) async {
    if (!mounted) return;
    final settings = ref.read(settingsProvider);
    final notifier = ref.read(settingsProvider.notifier);
    switch (action) {
      case 'pronunciation':
        notifier.setPlayerShowPronunciation(!settings.playerShowPronunciation);
      case 'mainLine':
        // The original moves under the romanization, so that line shows.
        final romanizedMain = settings.lyricsRomanizedMainLine;
        if (!romanizedMain && !settings.playerShowPronunciation) {
          notifier.setPlayerShowPronunciation(true);
        }
        notifier.setLyricsRomanizedMainLine(!romanizedMain);
      case 'translation':
        notifier.setPlayerShowTranslation(!settings.playerShowTranslation);
      case 'saveTranslation':
        unawaited(_saveTranslation());
      case 'timing':
        final item = widget.metadata.item;
        await showLyricsTimingSheet(
          context,
          songKey: songLyricsOffsetKeyOf(item),
          songTitle: item?.title,
        );
      case 'choose':
        await choosePlayerLyrics(context, widget.metadata);
      case 'edit':
        await openLyricsEditor(context, widget.metadata);
      case 'editTranslation':
        await openLyricsTranslationEditor(context, widget.metadata);
    }
  }

  /// Songs a save is writing to, across every player view: two views of one
  /// song must not both save the same translation.
  static final _savingSources = <String>{};

  /// Translations already saved automatically here, or tried once.
  final _autoSaved = <(String, ParsedLyrics)>{};

  /// Saves [shown] once it is on screen, when the settings ask for that.
  void _scheduleAutoSave(ParsedLyrics shown) {
    final source = widget.metadata.source;
    if (source == null || _savingSources.contains(source)) return;
    if (_autoSaved.length > 32) _autoSaved.clear();
    if (!_autoSaved.add((source, shown))) return;
    scheduleMicrotask(() {
      if (mounted) unawaited(_saveTranslation(automatic: true));
    });
  }

  /// Saves the translation and pronunciation the player shows with the
  /// song, so they play offline and travel with it: in the song's own lyrics
  /// or a `.mlrc` file next to it, as the settings choose. An automatic save
  /// stays quiet; one that fails is only logged.
  Future<void> _saveTranslation({bool automatic = false}) async {
    final metadata = widget.metadata;
    final source = metadata.source;
    if (source == null || !_savingSources.add(source)) return;
    final l10n = context.l10n;
    final saveTo = ref.read(settingsProvider).lyricsTranslationSaveTo;
    final shown = ref
        .read(lyricsTranslationProvider.notifier)
        .display(metadata.lyrics);
    String message;
    try {
      // Only SMB and WebDAV network songs can be rewritten in place.
      if (source.startsWith('network://') &&
          !await NetworkStorageService.instance.canEditFile(source)) {
        message = l10n.lyricsEditReadOnly;
      } else {
        final target = await metadata.saveShownLyrics(
          shown,
          preferSidecar: saveTo == lyricsTranslationSaveToMlrc,
        );
        message = target == LyricsSaveTarget.sidecar
            ? l10n.nowPlayingTranslationSavedMlrc
            : l10n.nowPlayingTranslationSaved;
      }
    } on LyricsSaveUnsupported {
      message = l10n.lyricsEditReadOnly;
    } catch (error) {
      _log.w('Could not save the lyrics translation: $error');
      message = l10n.lyricsEditSaveFailed;
    } finally {
      _savingSources.remove(source);
    }
    if (!automatic && mounted) {
      showAppSnackBar(context, content: Text(message));
    }
  }
}
