import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/utils/audio_conversion_utils.dart';

/// Retained resampler configuration used by automatic download conversion.
void main() {
  test('lossless resampler settings normalize and build filters', () {
    const processing = LosslessConversionProcessing(
      resampler: 'soxr',
      resamplerQuality: 'very_high',
    );
    expect(processing.normalizedResampler, 'soxr');
    expect(processing.normalizedResamplerQuality, 'very_high');
    expect(losslessResamplerFilterOptions(processing), [
      'resampler=soxr',
      'precision=28',
    ]);
    expect(losslessConversionBitDepthOptions, [16, 24]);
    expect(losslessConversionSampleRateOptions, [192000, 96000, 48000, 44100]);
  });
}
