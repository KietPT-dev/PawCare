import 'package:flutter/material.dart';

import '../network/pawcare_api.dart';
import '../theme/app_theme.dart';

/// Resolves a provider's cover image URL using existing model fields without
/// generating a fresh timestamp per build (so image caching stays stable while
/// still busting cache whenever backend updates `updated_at` / `cover_version`).
String? resolveProviderCoverUrl(
  PawCareApi api,
  Map<dynamic, dynamic> provider,
) {
  final rawUrl = provider['cover_image_url'] ?? provider['coverImageUrl'];
  final rawVersion = provider['cover_version'] ??
      provider['coverVersion'] ??
      provider['cover_updated_at'] ??
      provider['coverUpdatedAt'] ??
      provider['updated_at'] ??
      provider['updatedAt'];
  final versionStr = rawVersion?.toString().trim();
  final cleanVersion =
      (versionStr == null || versionStr.isEmpty || versionStr == 'null')
          ? null
          : versionStr;
  return api.mediaUrl(rawUrl, version: cleanVersion);
}

/// Resolves an optional focal point from provider metadata, defaulting to
/// [Alignment.center] when no focal coordinates are supplied.
Alignment resolveProviderCoverAlignment(Map<dynamic, dynamic> provider) {
  double? parseCoord(dynamic raw) {
    if (raw == null) return null;
    final value = raw is num ? raw.toDouble() : double.tryParse('$raw');
    if (value == null || !value.isFinite) return null;
    return value;
  }

  final nested = provider['focal_point'] ?? provider['focalPoint'];
  final nestedMap = nested is Map ? nested : null;
  final rawX = parseCoord(
    provider['cover_focal_x'] ??
        provider['coverFocalX'] ??
        provider['focal_x'] ??
        provider['focalX'] ??
        nestedMap?['x'],
  );
  final rawY = parseCoord(
    provider['cover_focal_y'] ??
        provider['coverFocalY'] ??
        provider['focal_y'] ??
        provider['focalY'] ??
        nestedMap?['y'],
  );
  if (rawX == null && rawY == null) {
    return Alignment.center;
  }

  // Normalized [0..1] focal points map 0.5 -> 0.0; signed [-1..1] stay clamped.
  final normalizedZeroToOne = (rawX == null || (rawX >= 0.0 && rawX <= 1.0)) &&
      (rawY == null || (rawY >= 0.0 && rawY <= 1.0)) &&
      ((rawX != null && rawX > 0.0) || (rawY != null && rawY > 0.0));

  double toAlignmentAxis(double? v) {
    if (v == null) return 0.0;
    final mapped = normalizedZeroToOne ? (v * 2.0 - 1.0) : v;
    return mapped.clamp(-1.0, 1.0);
  }

  return Alignment(toAlignmentAxis(rawX), toAlignmentAxis(rawY));
}

/// Brand-safe cover with fixed frame geometry, aspect-preserving crop, optional
/// focal alignment, and identical-size loading/error placeholders.
class ProviderCoverBanner extends StatelessWidget {
  const ProviderCoverBanner({
    super.key,
    required this.url,
    this.height = 150,
    this.width = double.infinity,
    this.borderRadius = const BorderRadius.all(Radius.circular(18)),
    this.alignment = Alignment.center,
  });

  final String? url;
  final double height;
  final double width;
  final BorderRadius borderRadius;
  final Alignment alignment;

  @override
  Widget build(BuildContext context) {
    final trimmed = url?.trim();
    final hasUrl = trimmed != null && trimmed.isNotEmpty && trimmed != 'null';
    final fallback = _CoverFallback(height: height, width: width);

    return SizedBox(
      height: height,
      width: width,
      child: ClipRRect(
        borderRadius: borderRadius,
        child: !hasUrl
            ? fallback
            : Image.network(
                trimmed,
                key: ValueKey<String>(trimmed),
                width: width,
                height: height,
                fit: BoxFit.cover,
                alignment: alignment,
                loadingBuilder: (context, child, progress) => progress == null
                    ? child
                    : Stack(
                        fit: StackFit.expand,
                        children: [
                          fallback,
                          const Center(
                            child: SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          ),
                        ],
                      ),
                errorBuilder: (_, __, ___) => fallback,
              ),
      ),
    );
  }
}

class _CoverFallback extends StatelessWidget {
  const _CoverFallback({required this.height, required this.width});

  final double height;
  final double width;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: isDark
              ? [
                  const Color(0xFF134E4A),
                  const Color(0xFF0F3B57),
                ]
              : [
                  AppColors.teal.withValues(alpha: .78),
                  AppColors.cyan.withValues(alpha: .58),
                ],
        ),
      ),
      child: SizedBox(
        height: height,
        width: width,
        child: Stack(
          alignment: Alignment.center,
          children: [
            Positioned(
              right: -18,
              top: -22,
              child: Container(
                width: 92,
                height: 92,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white.withValues(alpha: isDark ? 0.06 : 0.14),
                ),
              ),
            ),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.white.withValues(alpha: isDark ? 0.12 : 0.2),
              ),
              child: const Icon(
                Icons.pets_rounded,
                size: 30,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
