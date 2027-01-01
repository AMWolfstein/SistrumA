const List<int> losslessConversionSampleRateOptions = [
  192000,
  96000,
  48000,
  44100,
];

const List<int> losslessConversionBitDepthOptions = [16, 24];

const List<String> losslessDitherOptions = [
  'auto',
  'none',
  'triangular',
  'triangular_hp',
];

const List<String> losslessResamplerOptions = ['swr', 'soxr'];

/// The levels [resampler] offers, lowest first. SoXR starts at Medium, as
/// FFmpeg does not reach its two quickest recipes. Only SoXR offers Ultra.
List<String> losslessResamplerQualityOptionsFor(String resampler) =>
    resampler == 'soxr'
    ? const ['medium', 'high', 'very_high', 'ultra', 'best']
    : const ['fast', 'medium', 'high', 'very_high', 'best'];

/// What a conversion used before the level could be chosen: the library's
/// own SWR filter, and the most SoXR offers.
String defaultLosslessResamplerQuality(String resampler) =>
    resampler == 'soxr' ? 'best' : 'medium';

// The most SoXR offers: its highest precision (33 bits, above the 28 of its
// Very High Quality preset), a passband without ripple and exact handling of
// rate pairs that are not a simple ratio. Slower, for a conversion that runs
// once per file.
const int soxrPrecisionBits = 33;
const double soxrPassbandEndRatio = 0.95;

/// SoXR precision in bits per level. 20 is SoX's High Quality recipe, 28
/// its Very High Quality one and 32 its highest named recipe. FFmpeg takes
/// no more than 33 bits.
int soxrPrecisionBitsFor(String quality) => switch (quality) {
  'medium' => 16,
  'high' => 20,
  'very_high' => 28,
  'ultra' => 32,
  _ => soxrPrecisionBits,
};

/// The stopband rejection [bits] of SoXR precision reach, about 6.02 dB a
/// bit, rounded down.
int soxrRejectionDecibels(int bits) => (bits * 6.0206).floor();

/// SWR filter length in taps per level; 32 is the library's own.
int swrFilterSizeFor(String quality) => switch (quality) {
  'fast' => 16,
  'high' => 64,
  'very_high' => 128,
  'best' => 256,
  _ => 32,
};

class LosslessConversionProcessing {
  final String dither;
  final String resampler;

  /// One of [losslessResamplerQualityOptionsFor] or null for the default.
  final String? resamplerQuality;

  /// Smart dither ('auto') applies high-pass TPDF instead of plain TPDF.
  final bool highPass;

  const LosslessConversionProcessing({
    this.dither = 'auto',
    this.resampler = 'swr',
    this.resamplerQuality,
    this.highPass = false,
  });

  String get normalizedDither {
    final normalized = dither.trim().toLowerCase();
    return losslessDitherOptions.contains(normalized) ? normalized : 'none';
  }

  String get normalizedResampler {
    final normalized = resampler.trim().toLowerCase();
    return losslessResamplerOptions.contains(normalized) ? normalized : 'swr';
  }

  /// A level the resampler offers, its default when none or another was
  /// given.
  String get normalizedResamplerQuality {
    final resampler = normalizedResampler;
    final normalized = resamplerQuality?.trim().toLowerCase();
    return losslessResamplerQualityOptionsFor(resampler).contains(normalized)
        ? normalized!
        : defaultLosslessResamplerQuality(resampler);
  }

  bool get hasDefaultResamplerQuality =>
      normalizedResamplerQuality ==
      defaultLosslessResamplerQuality(normalizedResampler);

  bool get hasDither =>
      normalizedDither == 'triangular' || normalizedDither == 'triangular_hp';

  LosslessConversionProcessing resolveDither({
    required int? sourceBitDepth,
    required int? targetBitDepth,
  }) {
    if (normalizedDither != 'auto') return this;
    final reducesDepth =
        sourceBitDepth != null &&
        targetBitDepth != null &&
        targetBitDepth > 0 &&
        sourceBitDepth > targetBitDepth;
    return LosslessConversionProcessing(
      dither: !reducesDepth
          ? 'none'
          : highPass
          ? 'triangular_hp'
          : 'triangular',
      resampler: resampler,
      resamplerQuality: resamplerQuality,
    );
  }
}

List<String> losslessResamplerFilterOptions(
  LosslessConversionProcessing processing,
) {
  final resampler = processing.normalizedResampler;
  final quality = processing.normalizedResamplerQuality;
  if (resampler == 'soxr') {
    return [
      'resampler=soxr',
      'precision=${soxrPrecisionBitsFor(quality)}',
      if (quality == 'best') ...['cutoff=$soxrPassbandEndRatio', 'cheby=1'],
    ];
  }
  return [
    'resampler=swr',
    // Medium is the library's own filter and names no option. A longer
    // filter narrows the band between what is kept and what is removed;
    // the two highest levels also raise the Kaiser window's rejection (its
    // default 9 reaches about 100 dB), which only a long filter can afford.
    if (quality != 'medium') 'filter_size=${swrFilterSizeFor(quality)}',
    if (quality == 'very_high') 'kaiser_beta=12',
    if (quality == 'best') 'kaiser_beta=16',
  ];
}

int normalizeAutoConvertBitDepth(int value) =>
    value == 0 || losslessConversionBitDepthOptions.contains(value)
    ? value
    : 16;

int normalizeAutoConvertSampleRate(int value) =>
    value == 0 || losslessConversionSampleRateOptions.contains(value)
    ? value
    : 48000;

class LosslessConversionQuality {
  final int? maxBitDepth;
  final int? maxSampleRate;

  const LosslessConversionQuality({this.maxBitDepth, this.maxSampleRate});

  int? effectiveBitDepth(int? sourceBitDepth) {
    if (maxBitDepth == null) return sourceBitDepth;
    if (sourceBitDepth == null || sourceBitDepth <= 0) return maxBitDepth;
    return sourceBitDepth > maxBitDepth! ? maxBitDepth : sourceBitDepth;
  }

  int? effectiveSampleRate(int? sourceSampleRate) {
    if (maxSampleRate == null) return sourceSampleRate;
    if (sourceSampleRate == null || sourceSampleRate <= 0) {
      return maxSampleRate;
    }
    return sourceSampleRate > maxSampleRate! ? maxSampleRate : sourceSampleRate;
  }
}

bool isLosslessConversionTarget(String targetFormat) {
  final normalized = targetFormat.trim().toLowerCase();
  return normalized == 'alac' ||
      normalized == 'flac' ||
      normalized == 'wav' ||
      normalized == 'aiff' ||
      normalized == 'aif';
}

String losslessBitDepthLabel(int? bitDepth, {required String originalLabel}) {
  return bitDepth == null ? originalLabel : '$bitDepth-bit';
}

String losslessSampleRateLabel(
  int? sampleRate, {
  required String originalLabel,
}) {
  if (sampleRate == null) return originalLabel;
  final khz = sampleRate / 1000;
  final precision = sampleRate % 1000 == 0 ? 0 : 1;
  return '${khz.toStringAsFixed(precision)} kHz';
}

/// Returns the output file extension (with dot) and MIME type for an audio
/// format target. Auto-convert download naming uses the extension.
({String ext, String mime}) convertTargetExtAndMime(String targetFormat) =>
    switch (targetFormat.trim().toLowerCase()) {
      'opus' => (ext: '.opus', mime: 'audio/opus'),
      'alac' || 'aac' => (ext: '.m4a', mime: 'audio/mp4'),
      'flac' => (ext: '.flac', mime: 'audio/flac'),
      'wav' => (ext: '.wav', mime: 'audio/wav'),
      'aiff' || 'aif' => (ext: '.aiff', mime: 'audio/aiff'),
      _ => (ext: '.mp3', mime: 'audio/mpeg'),
    };

String convertedOutputFileName({
  required String originalFileName,
  required String targetFormat,
}) {
  final dotIndex = originalFileName.lastIndexOf('.');
  final baseName = dotIndex > 0
      ? originalFileName.substring(0, dotIndex)
      : originalFileName;
  return '$baseName${convertTargetExtAndMime(targetFormat).ext}';
}
