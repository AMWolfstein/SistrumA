import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/models/selection_action_id.dart';
import 'package:mornye/services/link/link_library_jobs.dart';
import 'package:mornye/utils/audio_conversion_utils.dart';

/// Smart Dither and removed Convert Format action coverage.
void main() {
  test('Smart dither resolves only for a known bit-depth reduction', () {
    const smart = LosslessConversionProcessing(highPass: true);
    expect(
      smart
          .resolveDither(sourceBitDepth: 24, targetBitDepth: 16)
          .normalizedDither,
      'triangular_hp',
    );
    expect(
      smart
          .resolveDither(sourceBitDepth: 16, targetBitDepth: 16)
          .normalizedDither,
      'none',
    );
    expect(losslessDitherOptions, containsAll(['auto', 'none', 'triangular']));
  });

  test('removed conversion is outside the retained action sets', () {
    expect(
      LinkLibraryAction.values.map((action) => action.name),
      isNot(contains('convert')),
    );
    expect(
      SelectionActionId.values.map((action) => action.name),
      isNot(contains('convert')),
    );
  });
}
