import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/providers/podcast_provider.dart';
import 'package:mornye/services/spoken_transcript.dart';
import 'package:mornye/utils/lyrics_parser.dart';

typedef TranscriptItem = ({String id, String source, bool episode});
final transcriptStoreProvider = Provider((ref) => TranscriptStore());

final transcriptProvider = FutureProvider.autoDispose
    .family<ParsedLyrics?, TranscriptItem>((ref, item) async {
      final store = ref.watch(transcriptStoreProvider);
      final cancel = Completer<void>();
      ref.onDispose(() {
        if (!cancel.isCompleted) cancel.complete();
      });
      final episode = item.episode
          ? await ref.watch(podcastRepositoryProvider).findEpisode(item.id)
          : null;
      if (cancel.isCompleted) return null;
      return store.load(
        item.id,
        item.source,
        feeds: episode?.transcripts ?? const {},
        cancelled: cancel.future,
      );
    });
