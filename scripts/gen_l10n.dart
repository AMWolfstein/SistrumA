import 'dart:convert';
import 'dart:io';

/// Generates compact `lib/l10n/app_localizations*.dart` from every
/// `lib/l10n/arb/app_*.arb` file:
///
/// 1. Every ARB in `lib/l10n/arb/` is generated; there is no locale filter.
///    A missing or empty string falls back to English.
/// 2. Non-English classes extend `AppLocalizationsEn` and omit every override
///    whose generated body is identical to English, letting Dart AOT drop
///    thousands of duplicate fallback getters and methods.
/// 3. A translated literal has one getter backed by a constant row. Each
///    language selects its own column. Simple interpolations use that same
///    column to select Flutter's original expression.
///
/// Usage:
/// ```sh
/// dart scripts/gen_l10n.dart
/// ```
Future<void> main(List<String> args) async {
  if (args.isNotEmpty) {
    stderr.writeln('Usage: dart scripts/gen_l10n.dart');
    exitCode = 64;
    return;
  }
  final projectRoot = File.fromUri(Platform.script).parent.parent;
  await generateCompactL10n(projectRoot: projectRoot);
}

/// [translation] without the spaces and line breaks translators left around
/// a text, and without empty texts, which fall back to English.
Map<String, dynamic> cleanTranslation(
  Map<String, dynamic> english,
  Map<String, dynamic> translation,
) {
  bool padded(Object? text) => text is String && text != text.trim();
  return {
    for (final MapEntry(:key, :value) in translation.entries)
      if (key.startsWith('@') || value is! String)
        key: value
      else if (value.trim().isNotEmpty)
        key: padded(english[key]) ? value : value.trim(),
  };
}

Map<String, dynamic> _readArb(File file) =>
    jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;

Future<void> generateCompactL10n({required Directory projectRoot}) async {
  final arbSourceDir = Directory('${projectRoot.path}/lib/l10n/arb');
  final activeCodes =
      arbSourceDir
          .listSync()
          .whereType<File>()
          .map((file) => file.uri.pathSegments.last)
          .where(
            (name) =>
                name.startsWith('app_') &&
                name.endsWith('.arb') &&
                name.length > 'app_.arb'.length,
          )
          .map(
            (name) =>
                name.substring('app_'.length, name.length - '.arb'.length),
          )
          .toList()
        ..sort();
  if (!activeCodes.contains('en')) {
    throw StateError('lib/l10n/arb must include app_en.arb.');
  }

  final outputDir = Directory('${projectRoot.path}/lib/l10n');
  final flutterBin = _findFlutterExecutable();
  final dartBin = Platform.resolvedExecutable;

  final tempRoot = await Directory.systemTemp.createTemp('mornye_l10n_');
  try {
    final tempArb = Directory('${tempRoot.path}/arb')..createSync();
    final tempOut = Directory('${tempRoot.path}/out')..createSync();

    // Minimal staging project so `flutter gen-l10n` runs cleanly without
    // requiring `generate: true` in the root pubspec.yaml.
    File('${tempRoot.path}/pubspec.yaml').writeAsStringSync(
      'name: mornye_l10n_gen\n'
      'environment:\n'
      '  sdk: ^3.10.0\n'
      'flutter:\n'
      '  generate: true\n',
    );
    File('${tempRoot.path}/l10n.yaml').writeAsStringSync(
      'arb-dir: arb\n'
      'template-arb-file: app_en.arb\n'
      'output-dir: out\n'
      'output-localization-file: app_localizations.dart\n'
      'output-class: AppLocalizations\n'
      'nullable-getter: false\n'
      'format: false\n',
    );

    final english = _readArb(File('${arbSourceDir.path}/app_en.arb'));
    for (final code in activeCodes) {
      final src = File('${arbSourceDir.path}/app_$code.arb');
      final copy = File('${tempArb.path}/app_$code.arb');
      if (code == 'en') {
        src.copySync(copy.path);
      } else {
        copy.writeAsStringSync(
          jsonEncode(cleanTranslation(english, _readArb(src))),
        );
      }
    }

    final genResult = await Process.run(flutterBin, [
      'gen-l10n',
    ], workingDirectory: tempRoot.path);
    if (genResult.exitCode != 0) {
      throw StateError(
        'flutter gen-l10n failed (${genResult.exitCode}):\n'
        '${genResult.stdout}\n${genResult.stderr}',
      );
    }

    final enSource = File(
      '${tempOut.path}/app_localizations_en.dart',
    ).readAsStringSync();
    final enClasses = _parseGeneratedClasses(enSource);
    final enClass = enClasses.single;
    final enMembers = <String, String>{
      for (final member in enClass.members) member.name: member.normalized,
    };

    var totalMembersBefore = 0;
    var totalMembersKept = 0;
    final writtenFiles = <String>{};

    // The public import paths stay the same. Keep the concrete classes in
    // one library so the column and the indexing constructor are private.
    final byFile = <String, List<_GeneratedClass>>{
      'app_localizations_en.dart': [enClass],
    };

    final generatedFiles =
        tempOut
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.dart'))
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));

    for (final file in generatedFiles) {
      final name = file.uri.pathSegments.last;
      if (name == 'app_localizations.dart' ||
          name == 'app_localizations_en.dart') {
        continue;
      }
      final source = file.readAsStringSync();
      byFile[name] = _parseGeneratedClasses(source);
    }

    final locales = byFile.values.expand((items) => items).toList();
    final rows = _translationRows(locales);
    final out = StringBuffer()
      ..writeln('// ignore: unused_import')
      ..writeln("import 'package:intl/intl.dart' as intl;")
      ..writeln("import 'app_localizations.dart';")
      ..writeln()
      ..writeln('// ignore_for_file: type=lint');
    for (final (column, cls) in locales.indexed) {
      final base = column == 0;
      final parent = base ? 'AppLocalizations' : enClass.className;
      final redirect = base ? 'this' : 'super';
      out
        ..writeln()
        ..writeln(cls.docComment)
        ..writeln('class ${cls.className} extends $parent {')
        ..writeln(
          '  ${cls.constructor} : $redirect._(${cls.locale}, $column);',
        );
      if (base) {
        out
          ..writeln(
            '  ${cls.className}._(String locale, this._column) : super(locale);',
          )
          ..writeln('  final int _column;');
      }
      for (final member in cls.members) {
        final row = rows[member.name];
        if (!base) {
          totalMembersBefore++;
          if (row != null || enMembers[member.name] == member.normalized) {
            continue;
          }
          totalMembersKept++;
        }
        out.writeln();
        if (row == null) {
          out.writeln(member.raw);
        } else if (row.signature case final String signature) {
          out
            ..writeln('  @override')
            ..writeln('  String $signature => switch (this._column) {');
          for (final (index, expression) in row.values.indexed) {
            if (expression != row.values.first) {
              out.writeln('    $index => $expression,');
            }
          }
          out
            ..writeln('    _ => ${row.values.first},')
            ..writeln('  };');
        } else {
          out
            ..writeln('  @override')
            ..writeln(
              '  String get ${member.name} => const <String>[${row.values.join(', ')}][_column];',
            );
        }
      }
      out.writeln('}');
    }

    const implementation = 'app_localizations_impl.dart';
    File('${outputDir.path}/$implementation').writeAsStringSync(out.toString());
    writtenFiles.add(implementation);
    for (final entry in byFile.entries) {
      final names = entry.value.map((cls) => cls.className).join(', ');
      File(
        '${outputDir.path}/${entry.key}',
      ).writeAsStringSync("export '$implementation' show $names;\n");
      writtenFiles.add(entry.key);
    }

    // Keep English first in app_localizations.dart so Flutter's default
    // locale resolution falls back to it for an unsupported device language.
    final mainSource = File(
      '${tempOut.path}/app_localizations.dart',
    ).readAsStringSync();
    final rewrittenMain = _rewriteMainLocalizations(
      mainSource,
      activeCodes: activeCodes,
    );
    final mainDest = File('${outputDir.path}/app_localizations.dart');
    mainDest.writeAsStringSync(rewrittenMain);
    writtenFiles.add('app_localizations.dart');

    // Remove any stale generated localization files (e.g. disabled locales).
    for (final entity in outputDir.listSync().whereType<File>()) {
      final name = entity.uri.pathSegments.last;
      if (name.startsWith('app_localizations') &&
          name.endsWith('.dart') &&
          !writtenFiles.contains(name)) {
        entity.deleteSync();
      }
    }

    _forgetFlutterL10nOutputs(projectRoot);

    // Format generated files so CI `dart format --set-exit-if-changed lib` passes.
    final toFormat =
        writtenFiles.map((name) => '${outputDir.path}/$name').toList()..sort();
    final formatResult = await Process.run(dartBin, [
      'format',
      ...toFormat,
    ], workingDirectory: projectRoot.path);
    if (formatResult.exitCode != 0) {
      throw StateError(
        'dart format failed (${formatResult.exitCode}):\n'
        '${formatResult.stderr}',
      );
    }

    final omitted = totalMembersBefore - totalMembersKept;
    stdout.writeln(
      'Generated ${writtenFiles.length} l10n files for '
      '${activeCodes.length} locales '
      '(kept $totalMembersKept/$totalMembersBefore non-English overrides, '
      'shared ${rows.length} translations, omitted $omitted overrides).',
    );
  } finally {
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
  }
}

/// Builds made while Flutter generated these files recorded them as build
/// outputs, and the next build would delete them as stale. Drop those records.
void _forgetFlutterL10nOutputs(Directory projectRoot) {
  final builds = Directory('${projectRoot.path}/.dart_tool/flutter_build');
  if (!builds.existsSync()) return;
  for (final build in builds.listSync().whereType<Directory>()) {
    for (final name in const ['gen_localizations.stamp', 'outputs.json']) {
      final record = File('${build.path}/$name');
      if (record.existsSync() &&
          record.readAsStringSync().contains('app_localizations')) {
        record.deleteSync();
      }
    }
  }
}

String _findFlutterExecutable() {
  final dartFile = File(Platform.resolvedExecutable);
  // Standard layout: <flutter>/bin/cache/dart-sdk/bin/dart
  final candidate = File(
    '${dartFile.parent.parent.parent.parent.path}/'
    '${Platform.isWindows ? 'flutter.bat' : 'flutter'}',
  );
  if (candidate.existsSync()) return candidate.path;
  return Platform.isWindows ? 'flutter.bat' : 'flutter';
}

typedef _TranslationRow = ({String? signature, List<String> values});

// Keep Flutter's escaping and argument order. Fall back to ordinary overrides
// for the whole key on any mismatch, plural or locale-dependent formatting.
Map<String, _TranslationRow> _translationRows(List<_GeneratedClass> locales) {
  final literal = RegExp(
    r"^@override\s+String get \w+\s*=>\s*('(?:[^'\\$\r\n]|\\.)*');$",
  );
  final method = RegExp(
    r"^@override\s+String (\w+\([^)]*\))\s*\{\s*return ('(?:[^'\\\r\n]|\\.)*');\s*\}$",
  );
  final rows = <String, _TranslationRow>{};
  for (final (column, cls) in locales.indexed) {
    for (final member in cls.members) {
      final name = member.name;
      final match = method.firstMatch(member.normalized);
      final signature = match?.group(1);
      final text =
          match?.group(2) ?? literal.firstMatch(member.normalized)?.group(1);
      if (text == null) {
        rows.remove(name);
      } else if (column == 0) {
        rows[name] = (
          signature: signature,
          values: List.filled(locales.length, text),
        );
      } else if (rows[name]?.signature != signature) {
        rows.remove(name);
      } else {
        rows[name]?.values[column] = text;
      }
    }
  }
  rows.removeWhere(
    (_, row) => row.values.every((text) => text == row.values.first),
  );
  return rows;
}

class _Member {
  const _Member({
    required this.name,
    required this.raw,
    required this.normalized,
  });

  final String name;
  final String raw;
  final String normalized;
}

class _GeneratedClass {
  const _GeneratedClass({
    required this.docComment,
    required this.className,
    required this.constructor,
    required this.locale,
    required this.members,
  });

  final String docComment;
  final String className;
  final String constructor;
  final String locale;
  final List<_Member> members;
}

List<_GeneratedClass> _parseGeneratedClasses(String source) {
  final normalized = source.replaceAll('\r\n', '\n');
  final headerRe = RegExp(
    r'(///[^\n]*\n)class\s+(\w+)\s+extends\s+\w+\s*\{\n'
    r'\s*(\w+\([^)]*\))\s*:\s*super\(([^)]*)\);\n',
    multiLine: true,
  );
  final matches = headerRe.allMatches(normalized).toList();
  if (matches.isEmpty) {
    throw StateError('No generated AppLocalizations class found.');
  }

  final classes = <_GeneratedClass>[];
  for (var i = 0; i < matches.length; i++) {
    final m = matches[i];
    final bodyStart = m.end;
    final nextStart = i + 1 < matches.length
        ? matches[i + 1].start
        : normalized.length;
    final slice = normalized.substring(bodyStart, nextStart);
    final closingBrace = slice.lastIndexOf('\n}');
    if (closingBrace < 0) {
      throw StateError('Malformed class body for ${m.group(2)}.');
    }
    final body = slice.substring(0, closingBrace);
    final members = _parseMembers(body);
    classes.add(
      _GeneratedClass(
        docComment: m.group(1)!.trimRight(),
        className: m.group(2)!,
        constructor: m.group(3)!,
        locale: m.group(4)!,
        members: members,
      ),
    );
  }
  return classes;
}

List<_Member> _parseMembers(String body) {
  final starts = RegExp(
    r'^  @override$',
    multiLine: true,
  ).allMatches(body).map((m) => m.start).toList();
  final members = <_Member>[];
  final nameRe = RegExp(
    r'^\s*String\s+(?:get\s+)?([A-Za-z_][A-Za-z0-9_]*)',
    multiLine: true,
  );
  for (var i = 0; i < starts.length; i++) {
    final start = starts[i];
    final end = i + 1 < starts.length ? starts[i + 1] : body.length;
    final raw = body.substring(start, end).trimRight();
    final nameMatch = nameRe.firstMatch(raw);
    if (nameMatch == null) {
      throw StateError('Could not parse member name in:\n$raw');
    }
    // Strip trailing/leading blank lines for exact comparison across locales.
    final normalized = raw.trim();
    members.add(
      _Member(name: nameMatch.group(1)!, raw: raw, normalized: normalized),
    );
  }
  return members;
}

String _rewriteMainLocalizations(
  String source, {
  required List<String> activeCodes,
}) {
  var result = source.replaceAll('\r\n', '\n');

  // Rewrite supportedLocales to the generated locales, English first.
  final sortedCodes = [
    'en',
    ...activeCodes.where((code) => code != 'en').toList()..sort(),
  ];
  final localeEntries = sortedCodes
      .map((code) {
        final parts = code.split('_');
        return parts.length == 2
            ? "    Locale('${parts[0]}', '${parts[1]}')"
            : "    Locale('${parts[0]}')";
      })
      .join(',\n');

  result = result.replaceFirstMapped(
    RegExp(
      r'static const List<Locale> supportedLocales = <Locale>\[\n.*?\n  \];',
      dotAll: true,
    ),
    (_) =>
        'static const List<Locale> supportedLocales = <Locale>[\n'
        '$localeEntries,\n'
        '  ];',
  );

  return result;
}
