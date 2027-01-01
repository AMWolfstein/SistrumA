part of 'track_metadata_screen.dart';

extension _TrackMetadataCueSplit on _TrackMetadataScreenState {
  bool get _isCueFile {
    if (isCueVirtualPath(rawFilePath)) return true;
    final lower = cleanFilePath.toLowerCase();
    if (lower.endsWith('.cue')) return true;
    if (_isLocalItem && _localLibraryItem != null) {
      final format = _localLibraryItem!.format ?? '';
      if (format.startsWith('cue+')) return true;
    }
    return false;
  }

  Future<void> _showCueSplitSheet(BuildContext context) async {
    var cuePath = cleanFilePath;
    final unknownAlbum = context.l10n.unknownAlbum;
    final unknownArtist = context.l10n.unknownArtist;
    final trackSuffix = RegExp(r'#track\d+$');
    if (trackSuffix.hasMatch(cuePath)) {
      cuePath = cuePath.replaceFirst(trackSuffix, '');
    }

    final split = await SheetFlow.run<Future<void> Function()?>(context, (
      flow,
    ) async {
      final l10n = context.l10n;
      Future<void> failed(String message) async {
        if (!mounted) return;
        if (!flow.hasPages || !flow.isOpen) {
          _showSnackBarMessage(message);
          return;
        }
        await flow
            .step<bool>(
              (_) => ReEnrichResultPage(
                title: l10n.cueSplitTitle,
                message: message,
              ),
            )
            .ask();
      }

      final Map<String, dynamic>? cueInfo;
      try {
        final parsing = PlatformBridge.parseCueSheet(cuePath);
        if (flow.hasPages) {
          cueInfo = await flow.wait(
            parsing,
            title: l10n.cueSplitTitle,
            label: l10n.snackbarLoadingCueSheet,
          );
        } else {
          showAppSnackBar(context, content: Text(l10n.snackbarLoadingCueSheet));
          cueInfo = await parsing;
          if (!mounted) return null;
          ScaffoldMessenger.of(this.context).hideCurrentSnackBar();
        }
      } catch (e) {
        _log.e('Failed to parse CUE sheet: $e');
        await failed(l10n.cueSplitFailed);
        return null;
      }
      if (cueInfo == null || !mounted) return null;

      final audioPath = cueInfo['audio_path'] as String? ?? '';
      if (cueInfo.containsKey('error') || audioPath.isEmpty) {
        await failed(l10n.cueSplitNoAudioFile);
        return null;
      }

      final album = cueInfo['album'] as String? ?? unknownAlbum;
      final artist = cueInfo['artist'] as String? ?? unknownArtist;
      final genre = cueInfo['genre'] as String? ?? '';
      final date = cueInfo['date'] as String? ?? '';
      final tracksRaw = cueInfo['tracks'] as List<dynamic>? ?? [];
      final tracks = tracksRaw
          .map((t) => CueSplitTrackInfo.fromJson(t as Map<String, dynamic>))
          .toList();
      if (tracks.isEmpty) {
        await failed(l10n.cueSplitFailed);
        return null;
      }

      final contents = flow.step<bool>(
        (_) => Builder(
          builder: (sheetContext) => CueSplitSheet(
            album: album,
            artist: artist,
            tracks: tracks,
            onSplit: () => SheetFlow.answer(sheetContext, true),
          ),
        ),
      );
      final question = flow.question(
        title: l10n.cueSplitConfirmTitle,
        message: l10n.cueSplitConfirmMessage(album, tracks.length),
        confirmLabel: l10n.cueSplitButton,
      );
      while (await contents.ask() ?? false) {
        if (!mounted) return null;
        if (!(await question.ask() ?? false)) {
          if (flow.hasPages) continue;
          return null;
        }
        return () => _performCueSplit(
          cuePath: cuePath,
          audioPath: audioPath,
          album: album,
          artist: artist,
          genre: genre,
          date: date,
          tracks: tracks,
        );
      }
      return null;
    });
    // It tells its own progress, over the page.
    if (split != null && mounted) unawaited(split());
  }

  Future<Directory> _resolvePersistentCueSplitOutputDir() async {
    final settings = ref.read(settingsProvider);
    final queueState = ref.read(downloadQueueProvider);
    final configuredOutputDir = queueState.outputDir.trim();
    if (settings.storageMode != 'saf' &&
        configuredOutputDir.isNotEmpty &&
        !isContentUri(configuredOutputDir)) {
      final dir = Directory(configuredOutputDir);
      await dir.create(recursive: true);
      return dir;
    }

    if (Platform.isAndroid) {
      final externalDir = await getExternalStorageDirectory();
      if (externalDir != null) {
        final musicDir = Directory(
          '${externalDir.parent.parent.parent.parent.path}'
          '${Platform.pathSeparator}Music'
          '${Platform.pathSeparator}Mornye',
        );
        await musicDir.create(recursive: true);
        return musicDir;
      }
    }

    final docsDir = await getApplicationDocumentsDirectory();
    final fallbackDir = Directory(
      '${docsDir.path}${Platform.pathSeparator}Mornye',
    );
    await fallbackDir.create(recursive: true);
    return fallbackDir;
  }

  Future<List<String>?> _exportCueSplitOutputsToSaf({
    required List<String> outputPaths,
    required String treeUri,
    required String relativeDir,
  }) async {
    final exportedUris = <String>[];
    for (final path in outputPaths) {
      final fileName = path.split(Platform.pathSeparator).last;
      final safUri = await PlatformBridge.createSafFileFromPath(
        treeUri: treeUri,
        relativeDir: relativeDir,
        fileName: fileName,
        mimeType: audioMimeTypeForPath(path),
        srcPath: path,
      );
      if (safUri != null && safUri.isNotEmpty) {
        exportedUris.add(safUri);
      }
    }
    return exportedUris.isEmpty ? null : exportedUris;
  }

  Future<void> _performCueSplit({
    required String cuePath,
    required String audioPath,
    required String album,
    required String artist,
    required String genre,
    required String date,
    required List<CueSplitTrackInfo> tracks,
  }) async {
    if (_isSplittingCue) return;
    _setState(() => _isSplittingCue = true);

    String? safTempAudioPath;
    Directory? tempSplitDir;
    try {
      // For SAF content:// audio paths, copy to temp for FFmpeg processing
      String workingAudioPath = audioPath;
      final isSafSource = isContentUri(audioPath);
      if (isSafSource) {
        final tempPath = await PlatformBridge.copyContentUriToTemp(audioPath);
        if (tempPath == null || tempPath.isEmpty) {
          throw Exception('Failed to copy SAF audio file to temp');
        }
        safTempAudioPath = tempPath;
        workingAudioPath = tempPath;
      }

      final String outputDir;
      final treeUri = !_isLocalItem
          ? (_downloadItem?.downloadTreeUri ?? '')
          : '';
      final relativeDir = !_isLocalItem
          ? (_downloadItem?.safRelativeDir ?? '')
          : '';
      final writeBackToSaf = isSafSource && treeUri.isNotEmpty;
      if (writeBackToSaf) {
        final tempDir = await getTemporaryDirectory();
        tempSplitDir = Directory(
          '${tempDir.path}${Platform.pathSeparator}'
          'cue_split_${DateTime.now().millisecondsSinceEpoch}',
        );
        await tempSplitDir.create(recursive: true);
        outputDir = tempSplitDir.path;
      } else if (isSafSource) {
        final persistentDir = await _resolvePersistentCueSplitOutputDir();
        outputDir = persistentDir.path;
      } else {
        outputDir = File(audioPath).parent.path;
      }

      if (!mounted) return;
      _showLongSnackBarMessage(
        context.l10n.cueSplitSplitting(1, tracks.length),
      );

      String? coverPath;
      try {
        final tempDir = await getTemporaryDirectory();
        final coverOutput =
            '${tempDir.path}${Platform.pathSeparator}cue_cover_${DateTime.now().millisecondsSinceEpoch}.jpg';
        final coverResult = await PlatformBridge.extractCoverToFile(
          workingAudioPath,
          coverOutput,
        );
        if (coverResult['error'] == null) {
          coverPath = coverOutput;
        }
      } catch (_) {}

      final albumMetadata = <String, String>{
        'artist': artist,
        'album': album,
        'genre': genre,
        'date': date,
      };

      final outputPaths = await FFmpegConversion.splitCueToTracks(
        audioPath: workingAudioPath,
        outputDir: outputDir,
        tracks: tracks,
        albumMetadata: albumMetadata,
        coverPath: coverPath,
        onProgress: (current, total) {
          if (mounted) {
            _showLongSnackBarMessage(
              context.l10n.cueSplitSplitting(current, total),
            );
          }
        },
      );

      var finalOutputPaths = outputPaths;

      if (coverPath != null && finalOutputPaths != null) {
        for (final path in finalOutputPaths) {
          if (path.toLowerCase().endsWith('.flac')) {
            try {
              // Only send the cover_path field — EditFlacFields uses
              // field-presence semantics, so omitting artist/album_artist
              // means those keys won't be rewritten.  This preserves any
              // existing split artist Vorbis Comments.
              await PlatformBridge.editFileMetadata(path, {
                'cover_path': coverPath,
              });
            } catch (e) {
              _log.w('Failed to embed cover to split track: $e');
            }
          }
        }
      }

      if (writeBackToSaf && finalOutputPaths != null) {
        final exportedUris = await _exportCueSplitOutputsToSaf(
          outputPaths: finalOutputPaths,
          treeUri: treeUri,
          relativeDir: relativeDir,
        );
        finalOutputPaths = exportedUris;
      }

      if (coverPath != null) {
        try {
          await File(coverPath).delete();
        } catch (_) {}
      }

      final complete =
          finalOutputPaths != null && finalOutputPaths.length == tracks.length;
      if (complete) {
        await CueSplitLibraryService().publish(
          cuePath: cuePath,
          audioPath: audioPath,
          tracks: tracks,
          outputPaths: finalOutputPaths,
          sourceId: _isLocalItem && (!isSafSource || writeBackToSaf)
              ? _localLibraryItem?.sourceId ?? LocalLibraryItem.legacySourceId
              : LocalLibraryItem.legacySourceId,
          sourceItemId: _isLocalItem && (!isSafSource || writeBackToSaf)
              ? _localLibraryItem?.id
              : null,
        );
        if (mounted) {
          await ref.read(localLibraryProvider.notifier).reloadFromStorage();
        }
      }

      if (mounted) {
        if (complete) {
          _showSnackBarMessage(
            context.l10n.cueSplitSuccess(finalOutputPaths.length),
          );
        } else {
          _showSnackBarMessage(context.l10n.cueSplitFailed);
        }
      }
    } catch (e) {
      _log.e('CUE split failed: $e');
      if (mounted) {
        _showSnackBarMessage(context.l10n.cueSplitFailed);
      }
    } finally {
      if (safTempAudioPath != null) {
        try {
          await File(safTempAudioPath).delete();
        } catch (_) {}
      }
      if (tempSplitDir != null) {
        try {
          await tempSplitDir.delete(recursive: true);
        } catch (_) {}
      }
      if (mounted) {
        _setState(() => _isSplittingCue = false);
      }
    }
  }
}

/// The tracks a CUE sheet splits into, with the button that starts it.
@visibleForTesting
class CueSplitSheet extends StatelessWidget {
  const CueSplitSheet({
    super.key,
    required this.album,
    required this.artist,
    required this.tracks,
    required this.onSplit,
  });

  final String album;
  final String artist;
  final List<CueSplitTrackInfo> tracks;
  final VoidCallback onSplit;

  static String _duration(CueSplitTrackInfo track) {
    final duration = track.endSec > 0 ? track.endSec - track.startSec : 0.0;
    return duration > 0
        ? '${(duration ~/ 60).toString().padLeft(2, '0')}:${(duration.toInt() % 60).toString().padLeft(2, '0')}'
        : '';
  }

  @override
  Widget build(BuildContext context) {
    if (context.isMornye && isDesktopPlatform) return _desktop(context);
    if (materialPhoneLayout(context) || SheetPageScope.isIn(context)) {
      return _phone(context);
    }
    final colorScheme = Theme.of(context).colorScheme;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const AppSheetHandle(),
            const SizedBox(height: 16),
            Text(
              context.l10n.cueSplitTitle,
              style: Theme.of(
                context,
              ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 12),
            Text(
              context.l10n.cueSplitAlbum(album),
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              context.l10n.cueSplitArtist(artist),
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              context.l10n.cueSplitTrackCount(tracks.length),
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: colorScheme.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 16),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 200),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: tracks.length,
                itemBuilder: (context, index) {
                  final track = tracks[index];
                  final durationStr = _duration(track);
                  return ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: CircleAvatar(
                      radius: 14,
                      backgroundColor: colorScheme.primaryContainer,
                      child: Text(
                        '${track.number}',
                        style: TextStyle(
                          fontSize: 11,
                          color: colorScheme.onPrimaryContainer,
                        ),
                      ),
                    ),
                    title: Text(
                      track.title,
                      style: const TextStyle(fontSize: 13),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: track.artist.isNotEmpty
                        ? Text(
                            track.artist,
                            style: TextStyle(
                              fontSize: 11,
                              color: colorScheme.onSurfaceVariant,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          )
                        : null,
                    trailing: durationStr.isNotEmpty
                        ? Text(
                            durationStr,
                            style: TextStyle(
                              fontSize: 12,
                              color: colorScheme.onSurfaceVariant,
                            ),
                          )
                        : null,
                  );
                },
              ),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: ExpressiveButton(
                onPressed: onSplit,
                icon: const Icon(Icons.call_split),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: Text(context.l10n.cueSplitButton),
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  /// A phone: the shared sheet title, the album as gray lines, the tracks as
  /// one connected run with plain numbers and Split at the bottom.
  Widget _phone(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final gray = textTheme.bodyMedium?.copyWith(
      color: colorScheme.onSurfaceVariant,
    );
    return SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const AppSheetHandle(),
          SheetPageHeader(title: context.l10n.cueSplitTitle),
          Padding(
            padding: EdgeInsets.fromLTRB(
              tokens.gapXl,
              0,
              tokens.gapXl,
              tokens.gapMd,
            ),
            child: Text(
              [
                context.l10n.cueSplitAlbum(album),
                context.l10n.cueSplitArtist(artist),
                context.l10n.cueSplitTrackCount(tracks.length),
              ].join('\n'),
              style: gray,
            ),
          ),
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.45,
            ),
            child: ListView.builder(
              shrinkWrap: true,
              padding: EdgeInsets.zero,
              itemCount: tracks.length,
              itemBuilder: (context, index) {
                final track = tracks[index];
                final durationStr = _duration(track);
                return ConnectedGroupRow(
                  index: index,
                  count: tracks.length,
                  child: ListTile(
                    leading: SizedBox(
                      width: 28,
                      child: Text(
                        '${track.number}',
                        textAlign: TextAlign.center,
                        style: gray?.copyWith(
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    title: Text(
                      track.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: track.artist.isNotEmpty
                        ? Text(
                            track.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          )
                        : null,
                    trailing: durationStr.isNotEmpty
                        ? Text(durationStr, style: gray)
                        : null,
                  ),
                );
              },
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(
              tokens.gapLg,
              tokens.gapLg,
              tokens.gapLg,
              tokens.gapLg,
            ),
            child: ExpressiveButton(
              onPressed: onSplit,
              icon: const Icon(Icons.call_split),
              child: Text(context.l10n.cueSplitButton),
            ),
          ),
        ],
      ),
    );
  }

  /// A computer's panel: the album as a note, the tracks as plain ruled rows
  /// like a song table, and Cancel with an accent Split capsule at the end.
  Widget _desktop(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final note = desktopInfoNoteStyle(context);
    final gray = TextStyle(
      fontSize: 11,
      height: 14 / 11,
      color: colors.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final edge = context.tokens.gapXl;
    return AppBottomSheet(
      title: context.l10n.cueSplitTitle,
      child: Padding(
        key: const ValueKey('cue-split-desktop'),
        padding: EdgeInsets.symmetric(horizontal: edge),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(context.l10n.cueSplitAlbum(album), style: note),
            Text(context.l10n.cueSplitArtist(artist), style: note),
            Text(context.l10n.cueSplitTrackCount(tracks.length), style: note),
            const SizedBox(height: 10),
            const DesktopHairline(),
            Flexible(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 280),
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: EdgeInsets.zero,
                  itemCount: tracks.length,
                  separatorBuilder: (_, _) => const DesktopHairline(),
                  itemBuilder: (context, index) {
                    final track = tracks[index];
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 22,
                            child: Text(
                              '${track.number}',
                              textAlign: TextAlign.end,
                              style: gray,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  track.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    height: 16 / 13,
                                    color: colors.onSurface,
                                  ),
                                ),
                                if (track.artist.isNotEmpty)
                                  Text(
                                    track.artist,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: gray,
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 12),
                          Text(_duration(track), style: gray),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ),
            const DesktopHairline(),
            DesktopSheetButtons(
              children: [
                DesktopPushButton(
                  label: context.l10n.dialogCancel,
                  onPressed: () => Navigator.pop(context),
                ),
                DesktopPushButton(
                  label: context.l10n.cueSplitButton,
                  onPressed: onSplit,
                  accent: true,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
