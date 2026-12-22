import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:igdl/extract.dart';
import 'package:igdl/models.dart';
import 'package:igdl/profile.dart';
import 'package:igdl/surfaces.dart';

void main() {
  test('shortcode to media id', () {
    expect(shortcodeToMediaId('A').toString(), '0');
    expect(shortcodeToMediaId('BA').toString(), '64');
    expect(validShortcode('DeP9J6rFQID'), isTrue);
    expect(validShortcode('bad code!'), isFalse);
  });

  test('classify links', () {
    expect(
      classifyLink('https://www.instagram.com/p/DeP9J6rFQID/').kind,
      LinkKind.post,
    );
    expect(
      classifyLink('https://www.instagram.com/reel/ABC123_-x/').kind,
      LinkKind.post,
    );
    expect(classifyLink('@some.user').kind, LinkKind.profile);
    expect(
      classifyLink('https://www.instagram.com/some.user/').value,
      'some.user',
    );
    expect(
      classifyLink('https://www.instagram.com/stories/some.user/').kind,
      LinkKind.story,
    );
    expect(
      classifyLink(
        'https://www.instagram.com/stories/highlights/18113425445191386/',
      ).kind,
      LinkKind.highlight,
    );
    expect(classifyLink('hello world').kind, LinkKind.unknown);
    expect(parseUsername('https://www.instagram.com/p/DeP9J6rFQID/'), isNull);
  });

  test('collectMedia carousel + video versions', () {
    final node = {
      '__typename': 'GraphSidecar',
      'shortcode': 'ABC123',
      'edge_sidecar_to_children': {
        'edges': [
          {
            'node': {
              '__typename': 'GraphImage',
              'display_url': 'https://scontent.cdninstagram.com/a.jpg',
            },
          },
          {
            'node': {
              '__typename': 'GraphVideo',
              'video_versions': [
                {
                  'url': 'https://scontent.cdninstagram.com/small.mp4',
                  'width': 360,
                  'height': 640,
                },
                {
                  'url': 'https://scontent.cdninstagram.com/big.mp4',
                  'width': 720,
                  'height': 1280,
                },
              ],
            },
          },
        ],
      },
    };
    final items = <MediaItem>[];
    collectMedia(node, items, <String>{});
    expect(items.length, 2);
    expect(items[0].kind, MediaKind.picture);
    expect(items[1].kind, MediaKind.video);
    expect(items[1].url, contains('big.mp4'));
  });

  test('collectMedia poster-only reel yields nothing', () {
    final node = {
      'media_type': 2,
      'product_type': 'clips',
      'code': 'XYZ123',
      'display_uri': 'https://scontent.cdninstagram.com/poster.jpg',
    };
    final items = <MediaItem>[];
    collectMedia(node, items, <String>{});
    expect(items, isEmpty);
  });

  test('itemsFromHtml raw video mining', () {
    const page =
        r'{"video_url":"https:\/\/scontent.cdninstagram.com\/v.mp4?x=1"}';
    final items = itemsFromHtml(page, targetCode: 'ABC123');
    expect(items.length, 1);
    expect(items.first.isVideo, isTrue);
  });

  test('expected carousel count', () {
    expect(expectedCarouselCount('{"carousel_media_count":6}'), 6);
    expect(expectedCarouselCount('{}'), 0);
  });

  test('jwt media url decode', () {
    final payload = base64Url
        .encode(
          utf8.encode(
            '{"url":"https://scontent.cdninstagram.com/pic.jpg?stp=dst-jpg"}',
          ),
        )
        .replaceAll('=', '');
    final engine = Engine();
    expect(
      engine.jwtMediaUrl('header.$payload.sig'),
      'https://scontent.cdninstagram.com/pic.jpg?stp=dst-jpg',
    );
  });

  test('profile picture full size', () {
    final engine = Engine();
    expect(
      engine.fullSizePic(
        'https://scontent.cdninstagram.com/v/t51.2885-19/s320x320/pic.jpg?stp=dst-jpg_s320x320',
      ),
      'https://scontent.cdninstagram.com/v/t51.2885-19/pic.jpg?stp=dst-jpg',
    );
  });

  test('bulk mode filtering', () {
    expect(BulkMode.pictures.accepts(MediaKind.picture), isTrue);
    expect(BulkMode.pictures.accepts(MediaKind.video), isFalse);
    expect(
      BulkMode.videos.acceptsPost(
        GridPost(shortcode: 'ABC123', isCarousel: true),
      ),
      isTrue,
    );
  });
}
