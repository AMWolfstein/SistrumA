import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/screens/onboarding/onboarding_shapes.dart';

/// Retained soft-shape geometry used across the Mornye UI. The recognition-only
/// SongShape and SongBeats were removed in M001-T014.
void main() {
  test('every soft shape has a bounded, positive outline', () {
    for (final shape in SoftShape.values) {
      final radii = shape.radii;
      expect(radii, hasLength(96), reason: shape.name);
      expect(radii.every((radius) => radius > 0.2), isTrue, reason: shape.name);
      expect(
        radii.every((radius) => radius <= 1.2),
        isTrue,
        reason: shape.name,
      );
    }
  });

  test('a circle has one radius at every angle', () {
    final radii = SoftShape.circle.radii;
    for (final radius in radii) {
      expect(radius, closeTo(radii.first, 1e-9));
    }
  });

  test('regular shapes repeat after a quarter turn', () {
    for (final shape in [
      SoftShape.square,
      SoftShape.roundSquare,
      SoftShape.diamond,
    ]) {
      final radii = shape.radii;
      for (var i = 0; i < radii.length; i++) {
        expect(
          radii[i],
          closeTo(radii[(i + 24) % radii.length], 1e-9),
          reason: '${shape.name} at $i',
        );
      }
    }
  });

  test('softPath closes every shape around the origin', () {
    for (final shape in SoftShape.values) {
      final path = softPath(shape.radii);
      expect(path.computeMetrics().single.isClosed, isTrue, reason: shape.name);
      expect(path.contains(Offset.zero), isTrue, reason: shape.name);
      expect(path.getBounds().width, greaterThan(0), reason: shape.name);
      expect(path.getBounds().height, greaterThan(0), reason: shape.name);
    }
  });

  test('SoftRadii exposes the same radii and path', () {
    final shape = SoftShape.heart;
    final outline = SoftRadii(shape.radii);
    expect(outline.radii, same(shape.radii));
    expect(outline.path.getBounds(), shape.path.getBounds());
  });

  test('an empty outline draws no path', () {
    final path = softPath(const <double>[]);
    expect(path.computeMetrics(), isEmpty);
  });

  test('placePath centres and scales a shape at the given radius', () {
    final placed = placePath(SoftShape.circle.path, 120, 80, 30);
    final bounds = placed.getBounds();
    expect(bounds.center.dx, closeTo(120, 1e-4));
    expect(bounds.center.dy, closeTo(80, 1e-4));
    expect(bounds.width / 2, closeTo(30 * .94, 1e-4));
    expect(bounds.height / 2, closeTo(30 * .94, 1e-4));
  });

  test('ShapeMorph moves from its first outline and rests on the target', () {
    final morph = ShapeMorph(SoftShape.circle);
    expect(morph.isResting, isTrue);
    expect(morph.radii, SoftShape.circle.radii);
    morph.to(SoftShape.heart);
    expect(morph.isResting, isFalse);
    morph.step(10);
    expect(morph.isResting, isTrue);
    expect(morph.shape, SoftShape.heart);
    expect(morph.radii, SoftShape.heart.radii);
    expect(morph.path.getBounds(), SoftShape.heart.path.getBounds());
  });

  test('SoftShapeClipper clips to the centred shortest side', () {
    final clipper = SoftShapeClipper(SoftShape.circle);
    final path = clipper.getClip(const Size(200, 120));
    expect(clipper.shouldReclip(clipper), isFalse);
    final bounds = path.getBounds();
    expect(bounds.center.dx, closeTo(100, 1e-4));
    expect(bounds.center.dy, closeTo(60, 1e-4));
    expect(bounds.width / 2, closeTo(60 * .94, 1e-4));
    expect(bounds.height / 2, closeTo(60 * .94, 1e-4));
  });
}
