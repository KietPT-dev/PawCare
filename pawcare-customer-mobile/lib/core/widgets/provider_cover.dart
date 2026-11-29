import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// Brand-safe cover with loading and error fallbacks for Provider discovery.
class ProviderCoverBanner extends StatelessWidget {
  const ProviderCoverBanner({super.key, required this.url, this.height = 150});

  final String? url;
  final double height;

  @override
  Widget build(BuildContext context) {
    final fallback = _CoverFallback(height: height);
    if (url == null) return fallback;
    return ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: SizedBox(
        height: height,
        width: double.infinity,
        child: Image.network(
          url!,
          fit: BoxFit.cover,
          loadingBuilder: (context, child, progress) => progress == null
              ? child
              : Stack(fit: StackFit.expand, children: [
                  fallback,
                  const Center(
                      child: SizedBox(
                          width: 24,
                          height: 24,
                          child: CircularProgressIndicator(strokeWidth: 2)))
                ]),
          errorBuilder: (_, __, ___) => fallback,
        ),
      ),
    );
  }
}

class _CoverFallback extends StatelessWidget {
  const _CoverFallback({required this.height});
  final double height;

  @override
  Widget build(BuildContext context) => Container(
        height: height,
        width: double.infinity,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              AppColors.teal.withValues(alpha: .75),
              AppColors.cyan.withValues(alpha: .55)
            ],
          ),
        ),
        child: const Center(
            child: Icon(Icons.pets_rounded, size: 42, color: Colors.white)),
      );
}
