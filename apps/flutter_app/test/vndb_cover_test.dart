import 'package:aether_player/vndb_cover.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('parses current VNDB image fields and preserves the original title', () {
    final covers = parseVndbCovers({
      'results': [
        {
          'id': 'v33',
          'title': 'Romanized',
          'alttitle': '原題',
          'image': {
            'url': 'https://t.vndb.org/cv/21/81221.jpg',
            'thumbnail': 'https://t.vndb.org/cv.t/21/81221.jpg',
          },
        },
        {
          'id': 'v34',
          'title': 'Other title',
          'image': {
            'url': 'https://s.vndb.org/cv/01/2.jpg',
            'thumbnail': 'https://example.com/preview.jpg',
          },
        },
      ],
    });
    expect(covers.map((cover) => cover.title), ['原題', 'Other title']);
    expect(covers.first.thumbnail.path, '/cv.t/21/81221.jpg');
    expect(covers.last.thumbnail, covers.last.image);
  });

  test('discards entries that would send image requests outside VNDB', () {
    final covers = parseVndbCovers({
      'results': [
        for (final (i, url) in [
          (1, 'http://t.vndb.org/cv/1.png'),
          (2, 'https://s.vndb.org.example.org/image.jpg'),
          (3, 'https://t.vndb.org:8443/image.jpg'),
          (4, 'https://person@t.vndb.org/image.jpg'),
          (5, 'https://t.vndb.org/'),
        ])
          {
            'id': 'v$i',
            'image': {'url': url},
          },
        {'id': 'v6', 'image': null},
        {
          'id': 'v0',
          'image': {'url': 'https://t.vndb.org/cv/image.jpg'},
        },
      ],
    });
    expect(covers, isEmpty);
    expect(() => parseVndbCovers({'results': null}), throwsFormatException);
  });
}
