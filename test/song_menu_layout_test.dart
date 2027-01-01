import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Icons;
import 'package:mornye/widgets/desktop/context_menu.dart';
import 'package:mornye/widgets/song_menu/menu_kind.dart';

ContextMenuAction _action(String label, [MenuKind? kind, bool gone = false]) =>
    ContextMenuAction(
      icon: Icons.circle,
      label: label,
      kind: kind,
      destructive: gone,
      onSelected: () {},
    );

List<String> _labels(Iterable<ContextMenuAction> actions) => [
  for (final action in actions) action.label,
];

List<List<String>> _lines(MenuLayout layout) => [
  for (final group in layout.lines)
    [
      for (final line in group)
        switch (line) {
          MenuActionLine(:final action) => action.label,
          MenuPageLine(:final page) => '> ${page.name}',
        },
    ],
];

/// Every action of [layout], wherever it stands.
List<String> _all(MenuLayout layout) => [
  ..._labels([?layout.play, ?layout.strong]),
  ..._labels(layout.buttons),
  ..._labels(layout.tiles),
  for (final page in layout.pages.values) ..._labels(page),
  for (final group in layout.lines)
    for (final line in group)
      if (line case MenuActionLine(:final action)) action.label,
];

void main() {
  final song = [
    [
      _action('Play', MenuKind.play),
      _action('Play next', MenuKind.playNext),
      _action('Queue', MenuKind.addToQueue),
      _action('Playlist', MenuKind.addToPlaylist),
      _action('Love', MenuKind.love),
    ],
    [
      _action('Album', MenuKind.album),
      _action('Artist', MenuKind.artist),
      _action('Edit', MenuKind.editDetails),
      _action('Find lyrics', MenuKind.findLyrics),
      _action('Share', MenuKind.share),
      _action('Send', MenuKind.send),
      _action('Details'),
      _action('Copy title', MenuKind.copy),
    ],
    [_action('Delete', MenuKind.asks, true)],
  ];

  test('each action of a song has one place, removal last', () {
    final layout = MenuLayout.of(song, pictured: true);
    expect(layout.play?.label, 'Play');
    expect(_labels(layout.buttons), ['Play next', 'Queue', 'Love', 'Playlist']);
    expect(_labels(layout.tiles), ['Album', 'Artist']);
    expect(_labels(layout.pages[MenuSpot.tools]!), ['Edit', 'Find lyrics']);
    // Share found no room among the buttons.
    expect(_labels(layout.pages[MenuSpot.send]!), ['Share', 'Send']);
    // A page for one action would only be a detour.
    expect(layout.pages.containsKey(MenuSpot.copy), isFalse);
    expect(_lines(layout), [
      ['> tools', '> send', 'Details', 'Copy title'],
      ['Delete'],
    ]);
    expect(
      _all(layout)..sort(),
      [
        for (final group in song)
          for (final action in group) action.label,
      ]..sort(),
    );
  });

  test('Play is a row where the menu shows no cover', () {
    final layout = MenuLayout.of(song);
    expect(layout.play, isNull);
    expect(_lines(layout).first.first, 'Play');
  });

  test('a download leads in the colours of the cover, love beside it', () {
    final layout = MenuLayout.of([
      [
        _action('Download', MenuKind.download),
        _action('Play next', MenuKind.playNext),
        _action('Queue', MenuKind.addToQueue),
        _action('Wishlist', MenuKind.wishlist),
        _action('Playlist', MenuKind.addToPlaylist),
        _action('Love', MenuKind.love),
      ],
    ]);
    expect(layout.strong?.label, 'Download');
    expect(_labels(layout.buttons), ['Love', 'Playlist', 'Wishlist']);
    expect(_lines(layout), [
      ['Play next', 'Queue'],
    ]);
  });

  test('a menu of plain rows keeps its groups', () {
    final layout = MenuLayout.of([
      [_action('A'), _action('B')],
      [_action('C')],
      [_action('Remove', null, true)],
    ]);
    expect(layout.buttons, isEmpty);
    expect(_lines(layout), [
      ['A', 'B'],
      ['C'],
      ['Remove'],
    ]);
  });

  test('one button and one tile alone stay rows', () {
    final layout = MenuLayout.of([
      [_action('Rename', MenuKind.rename), _action('Album', MenuKind.album)],
    ]);
    expect(layout.buttons, isEmpty);
    expect(layout.tiles, isEmpty);
    expect(_lines(layout), [
      ['Rename', 'Album'],
    ]);
  });

  test('the menu of several songs keeps its tools in sight', () {
    final layout = MenuLayout.of([
      [
        _action('Play next', MenuKind.playNext),
        _action('Queue', MenuKind.addToQueue),
      ],
      [
        _action('Edit', MenuKind.editDetails),
        _action('Find lyrics', MenuKind.findLyrics),
      ],
    ], flat: true);
    expect(layout.pages, isEmpty);
    expect(_labels(layout.tiles), ['Edit', 'Find lyrics']);
  });

  test('roomy tools go on their page and keep the menu compact', () {
    final layout = MenuLayout.of([
      [
        _action('Edit', MenuKind.editDetails),
        _action('Find details', MenuKind.findDetails),
        _action('Tool', MenuKind.hostedTool),
      ],
    ], pictured: true);
    expect(_labels(layout.pages[MenuSpot.tools]!), [
      'Edit',
      'Find details',
      'Tool',
    ]);
    expect(_lines(layout), [
      ['> tools'],
    ]);
  });

  test('rows that ask in place stay on the menu', () {
    final layout = MenuLayout.of([
      [_action('Delete', MenuKind.asks, true), _action('Tags', MenuKind.asks)],
    ]);
    expect(_lines(layout), [
      ['Tags'],
      ['Delete'],
    ]);
    expect(layout.pages, isEmpty);
  });

  test('copy actions share a page only when there are two or more', () {
    expect(
      MenuLayout.of([
        [_action('Copy title', MenuKind.copy)],
      ]).pages.containsKey(MenuSpot.copy),
      isFalse,
    );
    final layout = MenuLayout.of([
      [
        _action('Copy title', MenuKind.copy),
        _action('Copy path', MenuKind.copy),
      ],
    ]);
    expect(_labels(layout.pages[MenuSpot.copy]!), ['Copy title', 'Copy path']);
  });
}
