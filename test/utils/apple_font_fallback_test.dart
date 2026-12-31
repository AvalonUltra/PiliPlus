import 'package:PiliPlus/utils/theme_utils.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // The bundled BabelStone Han has black-and-white glyphs for more than a
  // hundred emoji; whichever font comes first in the list draws them.
  test('colour emoji come before the bundled fallback font', () {
    const fonts = ThemeUtils.appleFontFallback;
    expect(
      fonts.indexOf('Apple Color Emoji'),
      allOf(greaterThan(-1), lessThan(fonts.indexOf('BabelStone Han'))),
    );
    // CJK text stays with the system font
    expect(fonts.first, 'PingFang SC');
  });
}
