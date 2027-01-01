import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/models/ffmpeg_models.dart';

void main() {
  test('CUE split track info keeps sheet fields and defaults', () {
    final track = CueSplitTrackInfo.fromJson({
      'number': 2,
      'title': 'Second Part',
      'artist': 'Band',
      'isrc': 'US123',
      'composer': 'Writer',
      'start_sec': 120,
      'end_sec': 185.5,
    });
    expect(track.number, 2);
    expect(track.title, 'Second Part');
    expect(track.artist, 'Band');
    expect(track.isrc, 'US123');
    expect(track.composer, 'Writer');
    expect(track.startSec, 120.0);
    expect(track.endSec, 185.5);

    final empty = CueSplitTrackInfo.fromJson(const {});
    expect(empty.number, 0);
    expect(empty.title, '');
    expect(empty.artist, '');
    expect(empty.startSec, 0.0);
    expect(empty.endSec, -1.0);
  });
}
