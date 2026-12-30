import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/utils/file_access.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('local files report existence, stat and guarded delete', () async {
    final directory = await Directory.systemTemp.createTemp('file-access-');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/song.flac');
    await file.writeAsBytes([1, 2, 3, 4]);

    expect(await fileExists(file.path), isTrue);
    final stat = await fileStat(file.path);
    expect(stat, isNotNull);
    expect(stat!.size, 4);
    expect(await deleteFile(file.path), isTrue);
    expect(await fileExists(file.path), isFalse);
  });

  test('a CUE virtual track never deletes its album file', () async {
    const path = '/music/album.cue#track02';
    expect(isCueVirtualPath(path), isTrue);
    expect(stripCueTrackSuffix(path), '/music/album.cue');
    expect(cueTrackNumber(path), 2);
    expect(await deleteFile(path), isFalse);
  });

  for (final location in [
    'content://provider/music/song.m4a#track01',
    'content://provider/music/song.m4a',
  ]) {
    test('content URI helpers keep identity: $location', () async {
      expect(isContentUri(location), isTrue);
      expect(
        stripCueTrackSuffix(location),
        'content://provider/music/song.m4a',
      );
      expect(
        isSameContentUri(
          stripCueTrackSuffix(location),
          'content://provider/music/song.m4a',
        ),
        isTrue,
      );
      expect(
        isSameContentUri(location, 'content://provider/music/other.m4a'),
        isFalse,
      );
    });
  }
}
