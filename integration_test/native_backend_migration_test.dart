import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mornye/services/native_file_hash.dart';
import 'package:mornye/services/platform_bridge.dart';
import 'package:path_provider/path_provider.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('saved translation reaches the native lyrics parser', (
    tester,
  ) async {
    const raw = '[00:01.00]Hola\n[x-translated:1000:Hello]';
    final native = await PlatformBridge.runNativeDataJob({
      'operation': 'parse_lyrics',
    }, bytes: utf8.encode(raw));
    final line = (native['lines'] as List).single as Map;
    expect(line['text'], 'Hola');
    expect(line['translation'], 'Hello');
    expect(native['synced'], isTrue);
  });

  testWidgets('file hashing reaches the native worker', (tester) async {
    final root = await (await getTemporaryDirectory()).createTemp(
      'native-hash-',
    );
    try {
      final bytes = List<int>.generate(200000, (index) => index % 251);
      final file = await File('${root.path}/input.bin').writeAsBytes(bytes);
      final native = await PlatformBridge.runNativeDataJob({
        'operation': 'hash_file',
        'path': file.path,
      });
      expect(native['sha256'], sha256.convert(bytes).toString());
      expect(await hashFileSha256(file.path), native['sha256']);
    } finally {
      await root.delete(recursive: true);
    }
  });
}
