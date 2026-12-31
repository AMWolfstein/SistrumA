import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/providers/lyrics_translation_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/services/lyrics_translation_languages.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/utils/nav_bar_inset.dart';
import 'package:mornye/widgets/app_alert_dialog.dart';
import 'package:mornye/widgets/app_bottom_sheet.dart';
import 'package:mornye/widgets/app_sliver_header.dart';
import 'package:mornye/widgets/app_snack_bar.dart';
import 'package:mornye/widgets/lyrics_options_button.dart';
import 'package:mornye/widgets/settings_choice_item.dart';
import 'package:mornye/widgets/settings_form.dart';
import 'package:mornye/widgets/settings_group.dart';
import 'package:mornye/widgets/settings_previews_lyrics.dart';
import 'package:mornye/widgets/settings_reveal_group.dart';

/// Settings for the manual lyrics translation editor: its target language,
/// where translations are saved and whether they save themselves.
class LyricsTranslationSettingsPage extends ConsumerStatefulWidget {
  const LyricsTranslationSettingsPage({super.key});

  @override
  ConsumerState<LyricsTranslationSettingsPage> createState() =>
      _LyricsTranslationSettingsPageState();
}

class _LyricsTranslationSettingsPageState
    extends ConsumerState<LyricsTranslationSettingsPage> {
  int? _cachedCount;

  @override
  void initState() {
    super.initState();
    _loadCachedCount();
  }

  Future<void> _loadCachedCount() async {
    final count = await ref
        .read(lyricsTranslationProvider.notifier)
        .cachedCount();
    if (mounted) setState(() => _cachedCount = count);
  }

  void _showMessage(String message) {
    if (!mounted) return;
    showAppSnackBar(context, content: Text(message));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final settings = ref.watch(settingsProvider);
    final notifier = ref.read(settingsProvider.notifier);
    final target = lyricsTranslationLanguageFor(
      settings.lyricsTranslationLanguage,
    );
    final appLanguage = lyricsTranslationTargetFor(
      settings.copyWith(lyricsTranslationLanguage: ''),
    );
    final targetRow = SettingsItem(
      key: const ValueKey('lyrics-translation-target-language'),
      icon: Icons.language_outlined,
      title: l10n.lyricsTranslationTargetLanguage,
      subtitle: target == null
          ? l10n.lyricsTranslationTargetLanguageApp(appLanguage.nativeName)
          : target.nativeName,
      onTap: () async {
        final code = await showLyricsLanguagePicker(
          context,
          title: l10n.lyricsTranslationTargetLanguage,
          selected: target?.code ?? '',
          appDefaultLabel: l10n.lyricsTranslationTargetLanguageApp(
            appLanguage.nativeName,
          ),
        );
        if (code != null) {
          notifier.setLyricsTranslationLanguage(code);
        }
      },
    );
    final saveToRow = SettingsChoiceItem<String>(
      key: const ValueKey('lyrics-translation-save-to'),
      icon: Icons.save_alt,
      title: l10n.lyricsTranslationSaveTo,
      subtitle: settings.lyricsTranslationSaveTo == lyricsTranslationSaveToMlrc
          ? l10n.lyricsTranslationSaveToMlrc
          : l10n.lyricsTranslationSaveToSongFile,
      selected: settings.lyricsTranslationSaveTo,
      choices: [
        AppChoice(
          lyricsTranslationSaveToSongFile,
          Icons.audio_file_outlined,
          l10n.lyricsTranslationSaveToSongFile,
          subtitle: l10n.lyricsTranslationSaveToSongFileDescription,
        ),
        AppChoice(
          lyricsTranslationSaveToMlrc,
          Icons.insert_drive_file_outlined,
          l10n.lyricsTranslationSaveToMlrc,
          subtitle: l10n.lyricsTranslationSaveToMlrcDescription,
        ),
      ],
      onSelected: notifier.setLyricsTranslationSaveTo,
    );
    final autoSaveRow = SettingsSwitchItem(
      icon: Icons.autorenew_rounded,
      title: l10n.lyricsTranslationAutoSave,
      subtitle: l10n.lyricsTranslationAutoSaveSubtitle,
      value: settings.lyricsTranslationAutoSave,
      onChanged: notifier.setLyricsTranslationAutoSave,
    );
    final clearRow = SettingsDimmed(
      enabled: MornyeSettingsForm.of(context)
          ? (_cachedCount ?? 0) > 0
          : _cachedCount != 0,
      child: SettingsItem(
        key: const ValueKey('lyrics-translation-clear'),
        icon: Icons.delete_outline,
        title: l10n.lyricsTranslationClearCache,
        subtitle: _cachedCount == null
            ? ' '
            : l10n.lyricsTranslationClearCacheSubtitle(_cachedCount!),
        onTap: (_cachedCount ?? 0) > 0 ? _clearCache : null,
        showDivider: false,
      ),
    );

    return MornyeSettingsTheme(
      child: Scaffold(
        body: CustomScrollView(
          slivers: [
            AppSliverHeader.page(title: l10n.lyricsTranslation),
            SliverToBoxAdapter(
              child: SettingsRevealGroup(
                children: [
                  if (!context.isMornye)
                    LyricsTranslationPreview(
                      translated: settings.playerShowTranslation,
                      romanized: settings.lyricsRomanize,
                    ),
                  targetRow,
                ],
              ),
            ),
            ...settingsSectionSlivers(
              title: l10n.lyricsTranslationSectionFiles,
              connected: true,
              children: [saveToRow, autoSaveRow, clearRow],
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 32)),
            const NavBarSliverSpacer(),
          ],
        ),
      ),
    );
  }

  Future<void> _clearCache() async {
    final l10n = context.l10n;
    final confirmed = await showAppConfirmDialog(
      context,
      title: l10n.lyricsTranslationClearCacheConfirm,
      message: l10n.lyricsTranslationClearCacheMessage,
      confirmLabel: l10n.dialogClear,
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    await ref.read(lyricsTranslationProvider.notifier).clearCache();
    _showMessage(l10n.lyricsTranslationClearCacheDone);
    await _loadCachedCount();
  }
}
