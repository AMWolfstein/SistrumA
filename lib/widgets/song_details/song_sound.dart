import 'dart:async';

import 'package:flutter/services.dart';
import 'package:intl/intl.dart' show NumberFormat;
import 'package:material_ui/material_ui.dart';
import 'package:mornye/controllers/song_sound_check.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/utils/audio_format_utils.dart';
import 'package:mornye/utils/desktop_platform.dart';
import 'package:mornye/widgets/app_bottom_sheet.dart';
import 'package:mornye/widgets/app_snack_bar.dart';
import 'package:mornye/widgets/audio_analysis_widget.dart';
import 'package:mornye/widgets/song_details/fact_run.dart';
import 'package:mornye/widgets/song_details/fact_tile.dart';
import 'package:mornye/widgets/song_details/sound_picture.dart';

/// What the page knows about a song's sound before anything is read.
@immutable
class SongSoundFacts {
  const SongSoundFacts({
    required this.title,
    required this.details,
    required this.length,
    required this.kiloHertz,
    required this.lossy,
    required this.path,
    required this.codecHint,
    required this.exportName,
    this.gains = const [],
    this.peaks = const [],
  });

  /// "24-bit, 96 kHz" or "320 kbps".
  final String title;

  /// "FLAC, 2,911 kbps, 3:42".
  final String details;
  final String? length;
  final double kiloHertz;
  final bool lossy;
  final String path;
  final String? codecHint;

  /// Names a saved picture.
  final String exportName;

  /// The file's ReplayGain tags, as name and value.
  final List<(String, String)> gains;
  final List<(String, String)> peaks;
}

/// The page's Sound section: the quality in words, the sound as a drawing,
/// and after a check its numbers and picture.
class SongSoundSection extends StatefulWidget {
  const SongSoundSection({
    super.key,
    required this.check,
    required this.facts,
    required this.actions,
    this.playing = false,
    this.gone = false,
    this.columns = 2,
  });

  final SongSoundCheck check;
  final SongSoundFacts facts;
  final FactActions actions;
  final bool playing;
  final bool gone;
  final int columns;

  @override
  State<SongSoundSection> createState() => _SongSoundSectionState();
}

class _SongSoundSectionState extends State<SongSoundSection> {
  bool _all = false;
  bool _saving = false;

  @override
  void didUpdateWidget(SongSoundSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.facts.path != widget.facts.path) _all = false;
  }

  void _check() {
    unawaited(HapticFeedback.lightImpact());
    setState(() => _all = false);
    unawaited(widget.check.check());
  }

  void _copyQuality() {
    widget.actions.copy('${widget.facts.title}, ${widget.facts.details}');
    showAppSnackBar(
      context,
      content: Text(context.l10n.trackCopiedToClipboard),
      duration: const Duration(seconds: 2),
    );
  }

  Future<void> _save(AudioAnalysisData data) async {
    final image = widget.check.image;
    if (image == null || _saving) return;
    setState(() => _saving = true);
    await saveAudioSpectrogram(
      context,
      image: image,
      data: data,
      filePath: widget.facts.path,
      exportName: widget.facts.exportName,
    );
    if (mounted) setState(() => _saving = false);
  }

  /// The analysis with its colours, axes and channels.
  void _showPicture() => showAppScrollableBottomSheet<void>(
    context: context,
    title: context.l10n.audioAnalysisTitle,
    dialogSize: AppDialogSize.wide,
    builder: (context, controller) => ListView(
      controller: controller,
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 20),
      children: [
        AudioAnalysisCard(
          filePath: widget.facts.path,
          codecHint: widget.facts.codecHint,
          exportName: widget.facts.exportName,
          data: widget.check.data,
          image: widget.check.image,
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.check,
    builder: (context, _) {
      final data = widget.check.data;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SongSectionHeading(context.l10n.songSound),
          FactRun(
            columns: widget.columns,
            cells: [
              FactCell(
                'sound',
                _card(context),
                wide: true,
                resizesItself: true,
              ),
              if (data != null) ..._numbers(context, data),
              ..._tags(widget.facts.gains),
              // The peaks wait behind All numbers, which takes a check.
              if (_all && data != null || !widget.check.canCheck)
                ..._tags(widget.facts.peaks),
              if (data != null)
                FactCell('sound-tools', _tools(context, data), wide: true),
            ],
          ),
        ],
      );
    },
  );

  Widget _card(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final check = widget.check;
    final facts = widget.facts;
    final data = check.data;
    final title = SongTextStyles.heading(context).copyWith(
      fontSize: isDesktopPlatform ? 22 : 25,
      height: isDesktopPlatform ? 27 / 22 : 30 / 25,
      letterSpacing: -0.4,
      fontWeight: FontWeight.w700,
    );
    Widget picture = SoundPicture(
      kiloHertz: facts.kiloHertz,
      map: check.map,
      lossy: facts.lossy,
      gone: widget.gone,
      moves: widget.playing,
      working: check.working,
      watched: check.watched,
      end: facts.length,
    );
    // The same widgets with and without numbers, or the drawing would start
    // over when they come.
    final opens = data != null;
    picture = Semantics(
      button: opens ? true : null,
      label: opens ? l10n.audioAnalysisTitle : null,
      child: MouseRegion(
        cursor: opens && isDesktopPlatform
            ? SystemMouseCursors.click
            : MouseCursor.defer,
        child: GestureDetector(
          behavior: opens
              ? HitTestBehavior.opaque
              : HitTestBehavior.deferToChild,
          onTap: opens ? _showPicture : null,
          child: picture,
        ),
      ),
    );
    final notice = switch (check.unsupportedCodec) {
      final codec? => codec,
      _ when check.error != null => l10n.errorMessage(check.error!),
      _ => null,
    };
    final largeType = MediaQuery.textScalerOf(context).scale(16) > 25;
    final heading = MergeSemantics(
      child: Semantics(
        button: true,
        onTapHint: l10n.metadataCopyValue,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _copyQuality,
          onLongPress: () => widget.actions.menu(
            l10n.trackAudioQuality,
            '${facts.title}, ${facts.details}',
            null,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              RollingWords(facts.title, style: title),
              RollingWords(
                facts.details,
                style: SongTextStyles.label(context).copyWith(
                  color: scheme.onSurfaceVariant,
                  fontSize: 14.5,
                  height: 20 / 14.5,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    final pill = check.canCheck && !widget.gone
        ? SongPill(
            label: check.working
                ? l10n.songChecking
                : check.isDone
                ? l10n.songChecked
                : l10n.audioAnalysisRescan,
            tooltip: check.isDone ? l10n.songCheckAgain : null,
            quiet: check.isDone,
            onPressed: check.working ? null : _check,
          )
        : null;
    final headingRow = pill == null
        ? heading
        : largeType
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [heading, const SizedBox(height: 8), pill],
          )
        : Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: heading),
              const SizedBox(width: 12),
              pill,
            ],
          );
    return Material(
      color: FactTile.fill(context),
      shape: FactTile.shape,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 18, 18, 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            headingRow,
            const SizedBox(height: 10),
            picture,
            if (notice != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  check.unsupportedCodec != null
                      ? '${l10n.snackbarUnsupportedAudioFormat} · $notice'
                      : notice,
                  style: SongTextStyles.label(context).copyWith(
                    color: check.error != null
                        ? scheme.error
                        : scheme.onSurfaceVariant,
                    fontSize: 13.5,
                    height: 18.5 / 13.5,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  static String _minus(String value) =>
      value.startsWith('-') ? '\u2212${value.substring(1)}' : value;

  static String _level(double value, String unit, [int digits = 1]) =>
      '${_minus(value.toStringAsFixed(digits))} $unit';

  static double _reachOf(AudioAnalysisData data) {
    final limit = data.sampleRate / 2;
    final cutoff = data.spectralCutoffHz ?? 0;
    return cutoff <= 0 || cutoff > limit ? limit : cutoff;
  }

  Iterable<FactCell> _tags(List<(String, String)> tags) => [
    for (final (label, value) in tags)
      widget.actions.cell(label, label, _minus(value), copied: value),
  ];

  List<FactCell> _numbers(BuildContext context, AudioAnalysisData data) {
    final l10n = context.l10n;
    final cell = widget.actions.cell;
    final count = NumberFormat.decimalPattern(l10n.localeName);
    final channels = [
      for (final stats in data.channelStats)
        if (stats.peakDb case final peak?) _minus(peak.toStringAsFixed(1)),
    ];
    return [
      if (data.integratedLufs case final lufs?)
        cell('lufs', l10n.songLoudness, _level(lufs, 'LUFS')),
      cell('range', l10n.songDynamicRange, _level(data.dynamicRange, 'dB')),
      cell('peak', l10n.songHighestPeak, _level(data.peakAmplitude, 'dB')),
      cell(
        'clipping',
        l10n.audioAnalysisClipping,
        data.clippingSamples > 0
            ? l10n.songClippedSamples(data.clippingSamples)
            : l10n.songNoClipping,
      ),
      if (_all) ...[
        if (data.truePeakDb case final peak?)
          cell('true-peak', l10n.songTruePeak, _level(peak, 'dBTP')),
        cell('rms', l10n.songAverageLevel, _level(data.rmsLevel, 'dB')),
        cell(
          'reach',
          l10n.songHighestSound,
          formatAudioFrequency(_reachOf(data)),
        ),
        cell(
          'limit',
          l10n.songHighestPossible,
          formatAudioFrequency(data.sampleRate / 2),
        ),
        if (channels.length > 1 && channels.length < 9)
          cell(
            'channel-peaks',
            l10n.songChannelPeaks,
            '${channels.join(', ')} dB',
            wide: channels.length > 2,
          ),
        if (data.channels > 0)
          cell('channels', l10n.audioAnalysisChannels, switch (data.channels) {
            1 => l10n.audioAnalysisMono,
            2 => l10n.audioAnalysisStereo,
            final more =>
              data.channelLayout.trim().isEmpty ||
                      data.channelLayout == 'unknown'
                  ? '$more'
                  : '$more (${data.channelLayout.trim()})',
          }),
        cell(
          'samples',
          l10n.audioAnalysisSamples,
          count.format(data.totalSamples),
          copied: '${data.totalSamples}',
        ),
        if (data.container.isNotEmpty)
          cell('container', l10n.audioAnalysisContainer, data.container),
        if (data.decodedSampleFormat.isNotEmpty)
          cell(
            'decoded',
            l10n.audioAnalysisDecodedFormat,
            data.decodedSampleFormat,
          ),
      ],
    ];
  }

  Widget _tools(BuildContext context, AudioAnalysisData data) {
    final l10n = context.l10n;
    final buttons = [
      RunButton(
        label: _all ? l10n.songFewerNumbers : l10n.songAllNumbers,
        onPressed: () => setState(() => _all = !_all),
      ),
      RunButton(
        label: l10n.songSavePicture,
        icon: Icons.save_alt_rounded,
        onPressed: _saving || widget.check.image == null
            ? null
            : () => _save(data),
      ),
      if (!widget.gone)
        RunButton(
          label: l10n.songCompare,
          icon: Icons.compare_arrows_rounded,
          onPressed: () => pickAndShowAudioCompare(
            context,
            referencePath: widget.facts.path,
            referenceSize: data.fileSize,
          ),
        ),
    ];
    return RunButtons(buttons: buttons);
  }
}
