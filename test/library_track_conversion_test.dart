import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/models/ffmpeg_models.dart';
import 'package:mornye/models/selection_action_id.dart';
import 'package:mornye/services/link/link_library_jobs.dart';
import 'package:mornye/utils/audio_conversion_utils.dart';

/// Retained CUE/audio helpers after removing Convert Format.
void main() {
  test('library action sets no longer expose conversion', () {
    expect(
      SelectionActionId.values.map((action) => action.name),
      isNot(contains('convert')),
    );
    expect(
      LinkLibraryAction.values.map((action) => action.name),
      isNot(contains('convert')),
    );
  });

  test('CUE split track info keeps parsed track fields', () {
    final track = CueSplitTrackInfo.fromJson({
      'number': 1,
      'title': 'First Part',
      'artist': 'Artist',
      'start_sec': 0,
      'end_sec': 60.5,
    });
    expect(track.number, 1);
    expect(track.title, 'First Part');
    expect(track.startSec, 0.0);
    expect(track.endSec, 60.5);
  });

  test('download auto-convert keeps its output naming helper', () {
    expect(
      convertedOutputFileName(
        originalFileName: 'Artist - Song.flac',
        targetFormat: 'alac',
      ),
      'Artist - Song.m4a',
    );
    expect(convertTargetExtAndMime('flac'), (ext: '.flac', mime: 'audio/flac'));
  });
}
