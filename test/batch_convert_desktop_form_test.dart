import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/models/selection_action_id.dart';
import 'package:mornye/services/device_transfer.dart';
import 'package:mornye/services/link/link_library_jobs.dart';
import 'package:mornye/utils/audio_conversion_utils.dart';
import 'package:mornye/widgets/song_menu/menu_kind.dart';

/// Retained contracts around the removed Convert Format sheet.
void main() {
  test('selection and menu actions expose no convert action', () {
    expect(
      SelectionActionId.values.map((id) => id.name),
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

  test('shared lossless conversion helpers remain for downloads', () {
    expect(isLosslessConversionTarget('FLAC'), isTrue);
    expect(isLosslessConversionTarget('MP3'), isFalse);
    expect(
      convertedOutputFileName(
        originalFileName: 'Track.flac',
        targetFormat: 'MP3',
      ),
      'Track.mp3',
    );
  });

  test(
    'device transfer path validation stays available for original files',
    () {
      expect(transferablePath('/music/song.flac'), isTrue);
      expect(transferablePath('file:///music/song.flac'), isFalse);
      expect(transferablePath('content://provider/document/song.flac'), isTrue);
      expect(transferablePath('/music/Album.cue#track01'), isFalse);
    },
  );
}
