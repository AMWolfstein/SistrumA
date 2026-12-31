import 'package:material_ui/material_ui.dart';

/// The colors that tell songs apart on a shared chart, in a fixed order and
/// checked for color-blind separation on the app's light and dark surfaces.
abstract final class SongPalette {
  static const light = [
    Color(0xFF2A78D6),
    Color(0xFFEB6834),
    Color(0xFF1BAF7A),
    Color(0xFFEDA100),
    Color(0xFFE87BA4),
    Color(0xFF008300),
    Color(0xFF6250D6),
    Color(0xFFE34948),
  ];
  static const dark = [
    Color(0xFF3987E5),
    Color(0xFFD95926),
    Color(0xFF199E70),
    Color(0xFFC98500),
    Color(0xFFD55181),
    Color(0xFF0CA30C),
    Color(0xFF9085E9),
    Color(0xFFE66767),
  ];

  /// How many songs get a color of their own.
  static const count = 8;

  /// The color of the song in [slot]. Songs past [count] share the theme's
  /// outline color: more hues than that cannot be told apart.
  static Color of(BuildContext context, int slot) {
    final theme = Theme.of(context);
    if (slot >= count) return theme.colorScheme.outline;
    return on(theme.brightness, slot);
  }

  /// The color in [slot] (below [count]) on a [brightness] surface, for
  /// drawings that do not follow the theme.
  static Color on(Brightness brightness, int slot) =>
      (brightness == Brightness.dark ? dark : light)[slot % count];
}
