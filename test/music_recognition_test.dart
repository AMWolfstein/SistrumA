import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/providers/home_unfinished_provider.dart';
import 'package:mornye/services/app_actions.dart';

/// Music Recognition was removed in M001-T014: its entry points stay gone.
void main() {
  test('recognition entry points are absent', () {
    expect(
      AppAction.values.map((action) => action.name),
      isNot(contains('recognize')),
    );
    expect(AppAction.parse('recognize'), isNull);
    expect(() => AppAction.values.byName('recognize'), throwsArgumentError);
    expect(
      HomeUnfinishedRow.values.map((row) => row.name),
      isNot(contains('recognized')),
    );
    expect(
      () => HomeUnfinishedRow.values.byName('recognized'),
      throwsArgumentError,
    );
  });
}
