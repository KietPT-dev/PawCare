import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/network/api_messages.dart';
import '../../../core/network/pawcare_api.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/app_formatters.dart';
import '../../../core/utils/vietnam_time.dart';
import '../../../core/widgets/provider_cover.dart';
import '../../../core/widgets/ui.dart';
import '../../booking/presentation/booking_screen.dart';
import '../../chat/presentation/conversation_screen.dart';
import '../provider_availability_meta.dart';
import 'discovery_state.dart';

class ProviderDetailScreen extends StatefulWidget {
  const ProviderDetailScreen({
    super.key,
    required this.provider,
    required this.api,
  });
  final Map<String, String> provider;
  final PawCareApi api;

  @override
  State<ProviderDetailScreen> createState() => _ProviderDetailScreenState();
}

class _ProviderDetailPayload {
  const _ProviderDetailPayload({
    required this.services,
    required this.availabilityMeta,
    required this.statusLoadError,
  });

  final List<Map<String, dynamic>> services;
  final ProviderAvailabilityMeta availabilityMeta;
  final String? statusLoadError;
}

class _ProviderDetailScreenState extends State<ProviderDetailScreen> {
  late Future<_ProviderDetailPayload> _detailFuture;
  Map<String, dynamic>? selected;
  bool _viewRecorded = false;

  int get id => int.tryParse(widget.provider['id'] ?? '') ?? 0;
  ProviderRating get _rating => ProviderRating.fromMap(widget.provider);

  @override
  void initState() {
    super.initState();
    _reload();
    _recordProviderViewOnce();
  }

  void _reload() {
    _detailFuture = _loadDetail();
  }

  Future<_ProviderDetailPayload> _loadDetail() async {
    final services = await widget.api.list('/services?providerId=$id');
    final initialMeta = ProviderAvailabilityMeta.fromMap(widget.provider);
    String resolvedType = initialMeta.providerType;
    ProviderAcceptingStatus resolvedAccepting = initialMeta.acceptingStatus;
    String? statusError;

    if (id > 0 && services.isNotEmpty) {
      final firstServiceId = int.tryParse('${services.first['id']}') ?? 0;
      if (firstServiceId > 0) {
        try {
          final today = VietnamTime.formatYmd(VietnamTime.now());
          final avail = await widget.api.bookingAvailability(
            providerId: id,
            serviceId: firstServiceId,
            date: today,
          );
          final liveMeta = ProviderAvailabilityMeta.fromMap(avail);
          if (liveMeta.providerType.isNotEmpty) {
            resolvedType = liveMeta.providerType;
          }
          if (liveMeta.isStatusKnown) {
            resolvedAccepting = liveMeta.acceptingStatus;
          }
        } catch (err) {
          if (resolvedAccepting == ProviderAcceptingStatus.unknown) {
            statusError = ApiMessages.friendly(
              err,
              fallback: 'Chưa thể kiểm tra trạng thái nhận khách của đối tác.',
            );
          }
        }
      }
    } else if (id > 0 && resolvedAccepting == ProviderAcceptingStatus.unknown) {
      try {
        final catalogue = await widget.api.list('/providers?size=100');
        final matched = catalogue.cast<Map<String, dynamic>?>().firstWhere(
              (row) => '${row?['id']}' == '$id',
              orElse: () => null,
            );
        if (matched != null) {
          final catMeta = ProviderAvailabilityMeta.fromMap(matched);
          if (catMeta.providerType.isNotEmpty) {
            resolvedType = catMeta.providerType;
          }
          resolvedAccepting = catMeta.acceptingStatus;
        }
      } catch (err) {
        statusError = ApiMessages.friendly(
          err,
          fallback: 'Chưa thể kiểm tra trạng thái nhận khách của đối tác.',
        );
      }
    }

    return _ProviderDetailPayload(
      services: services,
      availabilityMeta: ProviderAvailabilityMeta(
        providerType: resolvedType,
        acceptingStatus: resolvedAccepting,
      ),
      statusLoadError: statusError,
    );
  }

  void _recordProviderViewOnce() {
    if (_viewRecorded || id <= 0) {
      return;
    }
    final token = widget.api.currentAccessToken;
    if (token == null || token.trim().isEmpty) {
      return;
    }
    _viewRecorded = true;
    unawaited(_sendProviderView());
  }

  Future<void> _sendProviderView() async {
    try {
      await widget.api.post('/providers/$id/views', const <String, dynamic>{});
    } catch (_) {
      // Best-effort tracking: never disrupt viewing provider details.
    }
  }

  Future<void> _openBooking(_ProviderDetailPayload payload) async {
    final chosenId = int.tryParse('${selected?['id'] ?? ''}');
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => BookingScreen(
          api: widget.api,
          providerId: id,
          providerName: widget.provider['name'] ?? 'Đối tác PawCare',
          initialServiceId: chosenId,
          initialProviderType: payload.availabilityMeta.providerType,
        ),
      ),
    );
    if (mounted) {
      setState(_reload);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final canPop = Navigator.canPop(context);
    final cover = widget.api.mediaUrl(
      widget.provider['cover_image_url'] ?? widget.provider['coverImageUrl'],
      version: widget.provider['updated_at'] ?? widget.provider['updatedAt'],
    );

    return FutureBuilder<_ProviderDetailPayload>(
      future: _detailFuture,
      builder: (context, snapshot) {
        final isLoading = snapshot.connectionState != ConnectionState.done;
        final hasLoadError = snapshot.hasError;
        final payload = snapshot.data;
        final services = payload?.services ?? const <Map<String, dynamic>>[];
        final meta = payload?.availabilityMeta ??
            ProviderAvailabilityMeta.fromMap(widget.provider);
        final statusError = payload?.statusLoadError;

        final hasStatusProblem =
            !isLoading && (hasLoadError || statusError != null || !meta.isStatusKnown);
        final canBook = !isLoading &&
            !hasStatusProblem &&
            meta.isAccepting &&
            services.isNotEmpty;

        String bookingButtonLabel = 'Đặt lịch ngay';
        IconData bookingButtonIcon = Icons.calendar_month_rounded;
        VoidCallback? bookingButtonAction =
            canBook && payload != null ? () => _openBooking(payload) : null;
        if (isLoading) {
          bookingButtonLabel = 'Đang kiểm tra trạng thái…';
          bookingButtonIcon = Icons.hourglass_top_rounded;
        } else if (hasStatusProblem) {
          bookingButtonLabel = 'Kiểm tra lại trạng thái nhận lịch';
          bookingButtonIcon = Icons.refresh_rounded;
          bookingButtonAction = () => setState(_reload);
        } else if (meta.isClosed) {
          bookingButtonLabel = 'Tạm đóng nhận lịch mới';
          bookingButtonIcon = Icons.pause_circle_outline_rounded;
        } else if (services.isEmpty) {
          bookingButtonLabel = 'Chưa có dịch vụ khả dụng';
          bookingButtonIcon = Icons.storefront_outlined;
        }

        return Scaffold(
          backgroundColor: isDark ? AppColors.darkCanvas : AppColors.canvas,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            leading: canPop
                ? Center(
                    child: GlassIconButton(
                      size: 38,
                      icon: const Icon(Icons.arrow_back_rounded, size: 20),
                      tooltip: 'Quay lại',
                      onPressed: () => Navigator.pop(context),
                    ),
                  )
                : null,
            title: Text(
              widget.provider['name'] ?? 'Chi tiết đối tác',
              style: TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 18,
                letterSpacing: -0.3,
                color: onSurface,
              ),
            ),
          ),
          body: LiquidAmbientBackground(
            child: isLoading
                ? const Center(child: CircularProgressIndicator())
                : hasLoadError
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.cloud_off_outlined,
                                size: 48,
                                color: AppColors.coral,
                              ),
                              const SizedBox(height: 12),
                              Text(
                                ApiMessages.friendly(snapshot.error),
                                textAlign: TextAlign.center,
                              ),
                              const SizedBox(height: 14),
                              FilledButton.icon(
                                onPressed: () => setState(_reload),
                                icon: const Icon(Icons.refresh_rounded, size: 18),
                                label: const Text('Thử lại'),
                              ),
                            ],
                          ),
                        ),
                      )
                    : RefreshIndicator(
                        onRefresh: () async {
                          setState(_reload);
                          try {
                            await _detailFuture;
                          } catch (_) {}
                        },
                        child: ListView(
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: const EdgeInsets.fromLTRB(20, 12, 20, 96),
                          children: [
                            LiquidGlassCard(
                              radius: 24,
                              padding: const EdgeInsets.all(20),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  ProviderCoverBanner(url: cover),
                                  const SizedBox(height: 18),
                                  Row(
                                    children: [
                                      Container(
                                        width: 58,
                                        height: 58,
                                        decoration: BoxDecoration(
                                          gradient: LinearGradient(
                                            begin: Alignment.topLeft,
                                            end: Alignment.bottomRight,
                                            colors: [
                                              AppColors.teal.withValues(
                                                alpha: isDark ? .28 : .14,
                                              ),
                                              AppColors.cyan.withValues(
                                                alpha: isDark ? .14 : .06,
                                              ),
                                            ],
                                          ),
                                          borderRadius:
                                              BorderRadius.circular(18),
                                          border: Border.all(
                                            color: AppColors.teal
                                                .withValues(alpha: .24),
                                            width: 1.2,
                                          ),
                                        ),
                                        child: Icon(
                                          meta.isIndividual
                                              ? Icons.person_pin_rounded
                                              : Icons.storefront_rounded,
                                          color: AppColors.teal,
                                          size: 28,
                                        ),
                                      ),
                                      const SizedBox(width: 14),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              widget.provider['name'] ??
                                                  'Đối tác PawCare',
                                              style: TextStyle(
                                                fontSize: 20,
                                                fontWeight: FontWeight.w800,
                                                letterSpacing: -0.4,
                                                color: onSurface,
                                              ),
                                            ),
                                            const SizedBox(height: 3),
                                            Row(
                                              children: [
                                                const Icon(
                                                  Icons.location_on_outlined,
                                                  size: 14,
                                                  color: AppColors.coral,
                                                ),
                                                const SizedBox(width: 3),
                                                Expanded(
                                                  child: Text(
                                                    widget.provider[
                                                            'address'] ??
                                                        widget.provider[
                                                            'service_area'] ??
                                                        'Đang cập nhật địa chỉ',
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                      fontSize: 13,
                                                      fontWeight:
                                                          FontWeight.w500,
                                                      color: isDark
                                                          ? const Color(
                                                              0xFF94A3B8)
                                                          : const Color(
                                                              0xFF64748B),
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                  const Divider(height: 22),
                                  Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceAround,
                                    children: [
                                      _Metric(
                                        _rating.label,
                                        'Đánh giá',
                                        icon: Icons.star_rounded,
                                        iconColor: const Color(0xFFF59E0B),
                                      ),
                                      if (meta.typeBadgeLabel != null)
                                        _Metric(
                                          meta.typeBadgeLabel!,
                                          meta.isAccepting
                                              ? 'Đang nhận khách'
                                              : meta.isClosed
                                                  ? 'Tạm đóng'
                                                  : 'Loại hình',
                                          icon: meta.isClosed
                                              ? Icons.pause_circle_outline_rounded
                                              : Icons.verified_user_outlined,
                                          iconColor: meta.isClosed
                                              ? const Color(0xFFD97706)
                                              : AppColors.teal,
                                        )
                                      else
                                        const _Metric(
                                          '100%',
                                          'Bảo vệ Escrow',
                                          icon: Icons.shield_rounded,
                                          iconColor: AppColors.teal,
                                        ),
                                      if (meta.typeBadgeLabel != null)
                                        const _Metric(
                                          '100%',
                                          'Bảo vệ Escrow',
                                          icon: Icons.shield_rounded,
                                          iconColor: AppColors.teal,
                                        ),
                                    ],
                                  ),
                                ],
                              ),
                            ),

                            const SectionTitle('Dịch vụ khả dụng'),
                            if (services.isEmpty)
                              Center(
                                child: Padding(
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 40),
                                  child: Text(
                                    'Chưa có dịch vụ nào được niêm yết.',
                                    style: TextStyle(
                                      color: isDark
                                          ? const Color(0xFF94A3B8)
                                          : const Color(0xFF64748B),
                                    ),
                                  ),
                                ),
                              )
                            else
                              ...services
                                  .map((x) => _service(x, isDark, onSurface)),
                          ],
                        ),
                      ),
          ),
          bottomNavigationBar: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 16),
              child: Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 52,
                      child: FilledButton.icon(
                        key: const ValueKey('provider-detail-book-btn'),
                        onPressed: bookingButtonAction,
                        icon: Icon(bookingButtonIcon, size: 20),
                        label: Text(bookingButtonLabel),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  SizedBox(
                    height: 52,
                    child: OutlinedButton(
                      onPressed: () =>
                          openDirectConversation(context, widget.api, id),
                      child: const Icon(Icons.chat_bubble_outline_rounded),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _service(Map<String, dynamic> x, bool isDark, Color onSurface) {
    final isSelected = '${selected?['id']}' == '${x['id']}';
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: LiquidGlassCard(
        radius: 20,
        padding: const EdgeInsets.all(16),
        borderWidth: isSelected ? 2 : 1.2,
        gradient: isSelected
            ? LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  AppColors.teal.withValues(alpha: isDark ? .30 : .16),
                  AppColors.cyan.withValues(alpha: isDark ? .16 : .08),
                ],
              )
            : null,
        onTap: () => setState(() => selected = x),
        child: Row(
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: isSelected
                    ? AppColors.teal.withValues(alpha: .22)
                    : AppColors.teal.withValues(alpha: .12),
                borderRadius: BorderRadius.circular(14),
              ),
              child: const Icon(
                Icons.pets_rounded,
                color: AppColors.teal,
                size: 24,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${x['name']}',
                    style: TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w800,
                      color: onSurface,
                      letterSpacing: -0.2,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Row(
                    children: [
                      Icon(
                        Icons.schedule_rounded,
                        size: 14,
                        color: isDark
                            ? const Color(0xFF94A3B8)
                            : const Color(0xFF64748B),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '${x['duration_minutes']} phút',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                          color: isDark
                              ? const Color(0xFF94A3B8)
                              : const Color(0xFF64748B),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            Text(
              AppFormatters.money(x['price']),
              style: const TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 15,
                color: AppColors.teal,
              ),
            ),
            const SizedBox(width: 8),
            Container(
              width: 22,
              height: 22,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: isSelected ? AppColors.teal : Colors.transparent,
                border: Border.all(
                  color: isSelected
                      ? AppColors.teal
                      : (isDark
                          ? const Color(0xFF475569)
                          : const Color(0xFFCBD5E1)),
                  width: 2,
                ),
              ),
              child: isSelected
                  ? const Icon(
                      Icons.check_rounded,
                      size: 14,
                      color: Colors.white,
                    )
                  : null,
            ),
          ],
        ),
      ),
    );
  }
}

class _Metric extends StatelessWidget {
  const _Metric(this.a, this.b, {this.icon, this.iconColor});
  final String a, b;
  final IconData? icon;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;

    return Column(
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 16, color: iconColor ?? AppColors.teal),
              const SizedBox(width: 4),
            ],
            Text(
              a,
              style: TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 16,
                color: onSurface,
              ),
            ),
          ],
        ),
        const SizedBox(height: 2),
        Text(
          b,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
          ),
        ),
      ],
    );
  }
}
