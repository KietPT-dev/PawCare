import 'package:flutter_test/flutter_test.dart';
import 'package:pawcare_customer_mobile/core/network/pawcare_api.dart';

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
}
