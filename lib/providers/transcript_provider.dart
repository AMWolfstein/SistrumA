import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:mornye/providers/podcast_provider.dart';
import 'package:mornye/services/local_transcription.dart';
import 'package:mornye/services/spoken_transcript.dart';
import 'package:mornye/utils/lyrics_parser.dart';

typedef TranscriptItem = ({String id, String source, bool episode});
final transcriptStoreProvider = Provider((ref) => TranscriptStore());
final localSpeechModelProvider = Provider((ref) => LocalSpeechModel());
final speechModelInstalledProvider = FutureProvider(
  (ref) => ref.watch(localSpeechModelProvider).installed,
);

final transcriptProvider = FutureProvider.autoDispose
    .family<ParsedLyrics?, TranscriptItem>((ref, item) async {
      final store = ref.watch(transcriptStoreProvider);
      final client = http.Client();
      ref.onDispose(client.close);
      final episode = item.episode
          ? await ref.watch(podcastRepositoryProvider).findEpisode(item.id)
          : null;
      return store.load(
        item.id,
        item.source,
        feeds: episode?.transcripts ?? const {},
        client: client,
      );
    });

enum TranscriptTask { download, transcribe, remove }

typedef TranscriptProgress = ({TranscriptTask task, String title, int percent});

/// Lets the transcript job stop its download or local transcription.
class _CancelToken {
  bool _cancelled = false;
  final _listeners = <void Function()>[];

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final listener in List.of(_listeners)) {
      listener();
    }
    _listeners.clear();
  }

  void onCancel(void Function() listener) {
    if (_cancelled) {
      listener();
    } else {
      _listeners.add(listener);
    }
  }
}

final transcriptJobsProvider =
    NotifierProvider<TranscriptJobs, TranscriptProgress?>(TranscriptJobs.new);

/// Keep lengthy work alive if the reader closes or playback advances.
class TranscriptJobs extends Notifier<TranscriptProgress?> {
  _CancelToken? _cancel;

  @override
  TranscriptProgress? build() {
    ref.onDispose(() => _cancel?.cancel());
    return null;
  }

  void cancel() => _cancel?.cancel();

  Future<void> _run(
    TranscriptTask task,
    String title,
    Future<void> Function(_CancelToken, void Function(double)) action,
  ) async {
    if (_cancel != null) return;
    final token = _CancelToken();
    _cancel = token;
    void progress(double fraction) {
      final percent = (fraction * 100).round().clamp(0, 100);
      if (!ref.mounted || token.isCancelled || state?.percent == percent) {
        return;
      }
      state = (task: task, title: title, percent: percent);
    }

    try {
      progress(0);
      await action(token, progress);
    } on Object {
      if (!token.isCancelled) rethrow;
    } finally {
      _cancel = null;
      if (ref.mounted) state = null;
    }
  }

  Future<void> download() =>
      _run(TranscriptTask.download, '', (token, progress) async {
        final client = http.Client();
        token.onCancel(client.close);
        try {
          await ref
              .read(localSpeechModelProvider)
              .download(client, progress, cancelled: () => token.isCancelled);
        } finally {
          client.close();
          if (ref.mounted) ref.invalidate(speechModelInstalledProvider);
        }
      });

  Future<void> remove() =>
      _run(TranscriptTask.remove, '', (token, progress) async {
        await ref.read(localSpeechModelProvider).remove();
        if (ref.mounted) ref.invalidate(speechModelInstalledProvider);
      });

  Future<void> transcribe(
    TranscriptItem item,
    String title,
    Duration? duration,
  ) => _run(TranscriptTask.transcribe, title, (token, progress) async {
    final job = LocalTranscription(
      model: ref.read(localSpeechModelProvider),
      store: ref.read(transcriptStoreProvider),
    );
    token.onCancel(job.cancel);
    // An episode downloaded while it streams still plays its link.
    final downloaded = item.episode
        ? await ref.read(podcastActionsProvider).downloadedPath(item.id)
        : null;
    final result = await job.run(
      id: item.id,
      source: downloaded ?? item.source,
      duration: duration,
      progress: progress,
    );
    if (ref.mounted && result != null) ref.invalidate(transcriptProvider(item));
  });
}
