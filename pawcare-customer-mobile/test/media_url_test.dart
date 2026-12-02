import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pawcare_customer_mobile/core/network/pawcare_api.dart';
import 'package:pawcare_customer_mobile/core/widgets/provider_cover.dart';
import 'package:pawcare_customer_mobile/core/widgets/ui.dart';

void main() {
  group('resolveMediaUrl', () {
    const apiBase = 'https://api.pawcare.test/api/v1';

    test('resolves public relative cover paths against the API origin', () {
      expect(
        resolveMediaUrl('/api/v1/media/provider-covers/cover.webp', apiBase),
        'https://api.pawcare.test/api/v1/media/provider-covers/cover.webp',
      );
    });

    test('keeps absolute URLs and returns null for absent media', () {
      expect(resolveMediaUrl('https://cdn.pawcare.test/cover.jpg', apiBase),
          'https://cdn.pawcare.test/cover.jpg');
      expect(resolveMediaUrl(null, apiBase), isNull);
      expect(resolveMediaUrl('', apiBase), isNull);
    });

    test('adds a safe version without duplicating the API path', () {
      expect(
        resolveMediaUrl('/api/v1/media/provider-covers/cover.webp', apiBase,
            version: '123'),
        'https://api.pawcare.test/api/v1/media/provider-covers/cover.webp?v=123',
      );
    });
  });

  group('resolveProviderCoverUrl & alignment', () {
    final api = PawCareApi(baseUrl: 'https://api.pawcare.test/api/v1');

    test('uses cover_image_url/coverImageUrl and stable version fields', () {
      final first = resolveProviderCoverUrl(api, {
        'cover_image_url': '/api/v1/media/provider-covers/shop-1.webp',
        'updated_at': '2026-12-01T10:00:00Z',
      });
      final second = resolveProviderCoverUrl(api, {
        'coverImageUrl': '/api/v1/media/provider-covers/shop-1.webp',
        'updatedAt': '2026-12-01T10:00:00Z',
      });
      expect(
        first,
        'https://api.pawcare.test/api/v1/media/provider-covers/shop-1.webp?v=2026-12-01T10%3A00%3A00Z',
      );
      expect(second, first);
    });

    test('omits empty/null version and never appends dynamic timestamps', () {
      final a = resolveProviderCoverUrl(api, {
        'cover_image_url': '/api/v1/media/provider-covers/shop-2.webp',
        'updated_at': '',
      });
      final b = resolveProviderCoverUrl(api, {
        'cover_image_url': '/api/v1/media/provider-covers/shop-2.webp',
      });
      expect(
        a,
        'https://api.pawcare.test/api/v1/media/provider-covers/shop-2.webp',
      );
      expect(b, a);
    });

    test('resolves optional focal point or defaults to Alignment.center', () {
      expect(resolveProviderCoverAlignment({}), Alignment.center);
      expect(
        resolveProviderCoverAlignment({'focal_x': 0.5, 'focal_y': 0.25}),
        const Alignment(0.0, -0.5),
      );
      expect(
        resolveProviderCoverAlignment({'focalX': -0.4, 'focalY': 0.8}),
        const Alignment(-0.4, 0.8),
      );
    });
  });

  group('formatUnreadBadge', () {
    test('hides zero/negative counts and caps large counts at 99+', () {
      expect(formatUnreadBadge(-3), '');
      expect(formatUnreadBadge(0), '');
      expect(formatUnreadBadge(7), '7');
      expect(formatUnreadBadge(99), '99');
      expect(formatUnreadBadge(100), '99+');
      expect(formatUnreadBadge(450), '99+');
    });
  });
}
