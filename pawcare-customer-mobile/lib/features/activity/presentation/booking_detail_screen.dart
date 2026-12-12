import 'package:flutter/material.dart';

import '../../../core/network/api_messages.dart';
import '../../../core/state/customer_data_refresh.dart';
import '../../../core/network/pawcare_api.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/app_formatters.dart';
import '../../../core/utils/vietnam_time.dart';
import '../../../core/widgets/ui.dart';
import '../../booking/presentation/booking_checkout_screen.dart';
import '../../booking/presentation/booking_screen.dart';
import '../../chat/presentation/conversation_screen.dart';
import '../../disputes/presentation/dispute_correspondence_screen.dart';

class BookingDetailScreen extends StatefulWidget {
  const BookingDetailScreen({
    super.key,
    required this.api,
    required this.bookingId,
    this.fallbackNotification,
  });
  final PawCareApi api;
  final int bookingId;
  final Map<String, dynamic>? fallbackNotification;

  @override
  State<BookingDetailScreen> createState() => _BookingDetailScreenState();
}

class _BookingDetailScreenState extends State<BookingDetailScreen>
    with WidgetsBindingObserver {
  late Future<Map<String, dynamic>?> _booking;
  Map<String, dynamic>? _disputeDossier;
  num? _lateWalletCreditAmount;
  num? _escrowRefundAmount;
  late int _bookingsVersion;
  late int _complaintsVersion;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bookingsVersion =
        CustomerDataRefresh.instance.version(CustomerResource.bookings);
    _complaintsVersion =
        CustomerDataRefresh.instance.version(CustomerResource.complaints);
    CustomerDataRefresh.instance.addListener(_onDataInvalidated);
    _reload();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    CustomerDataRefresh.instance.removeListener(_onDataInvalidated);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      setState(_reload);
    }
  }

  void _onDataInvalidated() {
    final nextB =
        CustomerDataRefresh.instance.version(CustomerResource.bookings);
    final nextC =
        CustomerDataRefresh.instance.version(CustomerResource.complaints);
    if (nextB != _bookingsVersion || nextC != _complaintsVersion) {
      _bookingsVersion = nextB;
      _complaintsVersion = nextC;
      if (mounted) {
        setState(_reload);
      }
    }
  }

  void _reload() {
    _booking = _load();
  }

  Future<Map<String, dynamic>?> _load() async {
    final bookings = await widget.api.list('/bookings');
    Map<String, dynamic>? found;
    for (final booking in bookings) {
      if ('${booking['id']}' == '${widget.bookingId}') {
        found = booking;
        break;
      }
    }
    if (found == null) {
      _disputeDossier = null;
      _lateWalletCreditAmount = null;
      _escrowRefundAmount = null;
      return null;
    }
    final status = '${found['status'] ?? ''}';
    _lateWalletCreditAmount = null;
    _escrowRefundAmount = null;
    if ({'EXPIRED', 'CANCELLED', 'REJECTED'}.contains(status)) {
      try {
        final txs = await widget.api.walletTransactions();
        for (final tx in txs) {
          if ('${tx['booking_id'] ?? tx['bookingId']}' !=
              '${widget.bookingId}') {
            continue;
          }
          final txType = '${tx['type'] ?? ''}'.toUpperCase();
          final desc = '${tx['description'] ?? ''}'.toLowerCase();
          final rawAmt = tx['amount'];
          final amt = (rawAmt is num
                  ? rawAmt
                  : num.tryParse('${rawAmt ?? 0}') ?? 0)
              .abs();
          if (txType == 'DEPOSIT' &&
              (desc.contains('late vietqr') ||
                  desc.contains('additional vietqr') ||
                  status == 'EXPIRED')) {
            _lateWalletCreditAmount = amt;
          } else if (txType == 'ESCROW_RELEASE') {
            _escrowRefundAmount = amt;
          }
        }
      } catch (_) {}
    }
    if ({'DISPUTED', 'SYSTEM_REVIEW', 'COMPLETED', 'CANCELLED'}
        .contains(status)) {
      try {
        _disputeDossier = await widget.api.disputeByBooking(widget.bookingId);
      } catch (_) {
        _disputeDossier = null;
      }
    } else {
      _disputeDossier = null;
    }
    return found;
  }

  void _showWorking(String message) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        child: Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
            decoration: BoxDecoration(
              color: Theme.of(ctx).brightness == Brightness.dark
                  ? const Color(0xFF1E293B)
                  : Colors.white,
              borderRadius: BorderRadius.circular(18),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: .15),
                  blurRadius: 20,
                )
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2.5),
                ),
                const SizedBox(width: 16),
                Text(message,
                    style: const TextStyle(fontWeight: FontWeight.w600)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _confirmCompletion(Map<String, dynamic> b) async {
    _showWorking('Đang xác nhận hoàn tất...');
    try {
      await widget.api.post('/bookings/${b['id']}/confirm-completion', {});
      CustomerDataRefresh.instance.invalidate(const [
        CustomerResource.bookings,
        CustomerResource.wallet,
        CustomerResource.walletTransactions,
        CustomerResource.notifications,
      ]);
      if (!mounted) return;
      Navigator.of(context, rootNavigator: true).pop();
      setState(_reload);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Đã xác nhận hoàn tất. Bạn có thể đánh giá dịch vụ.'),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      Navigator.of(context, rootNavigator: true).pop();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(ApiMessages.friendly(e))),
      );
    }
  }

  Future<void> _disputeBooking(Map<String, dynamic> b) async {
    final text = TextEditingController();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final yes = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: isDark ? AppColors.darkCanvas : AppColors.canvas,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (s) {
        return Padding(
          padding: EdgeInsets.fromLTRB(
              24, 20, 24, 24 + MediaQuery.of(s).viewInsets.bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey.withValues(alpha: .4),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'Gửi khiếu nại',
                style: Theme.of(s).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
              ),
              const SizedBox(height: 6),
              Text(
                'Mô tả chi tiết vấn đề bạn gặp phải để PawCare hỗ trợ xử lý tranh chấp và bảo vệ tiền Escrow.',
                style: TextStyle(
                  fontSize: 13,
                  color: isDark
                      ? const Color(0xFF94A3B8)
                      : const Color(0xFF64748B),
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: text,
                maxLines: 4,
                decoration: const InputDecoration(
                  labelText: 'Nội dung khiếu nại *',
                  hintText: 'Nhập lý do hoặc vấn đề của dịch vụ...',
                ),
              ),
              const SizedBox(height: 18),
              FilledButton(
                onPressed: () {
                  if (text.text.trim().isEmpty) {
                    ScaffoldMessenger.of(s).showSnackBar(const SnackBar(
                        content: Text('Nội dung khiếu nại là bắt buộc.')));
                    return;
                  }
                  Navigator.pop(s, true);
                },
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.coral,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14)),
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
                child: const Text('Gửi khiếu nại',
                    style:
                        TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
              ),
            ],
          ),
        );
      },
    );

    if (yes == true) {
      if (!mounted) return;
      _showWorking('Đang gửi khiếu nại...');
      try {
        final res = await widget.api.post(
            '/bookings/${b['id']}/disputes', {'content': text.text.trim()});
        final createdComplaintId =
            res is Map ? int.tryParse('${res['complaintId']}') : null;
        CustomerDataRefresh.instance.invalidate(const [
          CustomerResource.bookings,
          CustomerResource.complaints,
          CustomerResource.notifications,
        ]);
        if (!mounted) return;
        Navigator.of(context, rootNavigator: true).pop();
        setState(_reload);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text(
              'Đã mở tranh chấp. Tiền escrow vẫn được tạm giữ.',
            ),
            action: SnackBarAction(
              label: 'Mở hồ sơ',
              onPressed: () {
                if (!mounted) return;
                _openDisputeCorrespondence(
                  b,
                  complaintId: createdComplaintId,
                );
              },
            ),
          ),
        );
      } catch (e) {
        if (!mounted) return;
        Navigator.of(context, rootNavigator: true).pop();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ApiMessages.friendly(e))),
        );
      }
    }
  }

  Future<void> _cancelBooking(Map<String, dynamic> b) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Hủy lịch hẹn',
            style: TextStyle(fontWeight: FontWeight.w800)),
        content: Text(
            'Bạn có chắc chắn muốn hủy lịch hẹn #${b['id']} (${b['service_name'] ?? 'dịch vụ'}) không?'),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Quay lại'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.coral,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
            child: const Text('Hủy lịch'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      if (!mounted) return;
      _showWorking('Đang hủy lịch hẹn...');
      try {
        await widget.api
            .put('/bookings/${b['id']}/status', {'status': 'CANCELLED'});
        CustomerDataRefresh.instance.invalidate(const [
          CustomerResource.bookings,
          CustomerResource.wallet,
          CustomerResource.walletTransactions,
          CustomerResource.notifications,
        ]);
        if (!mounted) return;
        Navigator.of(context, rootNavigator: true).pop();
        setState(_reload);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Đã hủy lịch hẹn thành công.')),
        );
      } catch (e) {
        if (!mounted) return;
        Navigator.of(context, rootNavigator: true).pop();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ApiMessages.friendly(e))),
        );
      }
    }
  }

  Future<void> _openDisputeCorrespondence(
    Map<String, dynamic> booking, {
    int? complaintId,
  }) async {
    final resolvedComplaintId =
        complaintId ?? int.tryParse('${_disputeDossier?['id'] ?? ''}');
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => DisputeCorrespondenceScreen(
          api: widget.api,
          complaintId: resolvedComplaintId,
          bookingId: widget.bookingId,
          bookingSummary: booking,
        ),
      ),
    );
    if (mounted) {
      setState(_reload);
    }
  }

  bool _hasBookingDisputeRecord(Map<String, dynamic> b, String status) {
    if (status == 'DISPUTED') {
      return true;
    }
    final d = _disputeDossier;
    if (d == null) {
      return false;
    }
    final dStatus = '${d['status'] ?? ''}'.toUpperCase();
    final hasThread = d['messages'] is List && (d['messages'] as List).isNotEmpty;
    if (status == 'SYSTEM_REVIEW') {
      return true;
    }
    if ({'COMPLETED', 'CANCELLED'}.contains(status)) {
      return dStatus == 'RESOLVED' ||
          '${b['cancel_reason'] ?? ''}' == 'Admin refunded disputed booking' ||
          hasThread;
    }
    return false;
  }

  bool get _isAwaitingCustomerEvidence {
    final states = _disputeDossier?['responseStates'];
    if (states is! List) {
      return false;
    }
    for (final raw in states) {
      if (raw is Map &&
          '${raw['audience'] ?? ''}'.toUpperCase() == 'CUSTOMER') {
        final flag = raw['awaitingResponse'];
        if (flag == true || flag == 1 || flag == '1' || flag == 'true') {
          return true;
        }
      }
    }
    return false;
  }

  Future<void> _openChat(Map<String, dynamic> booking) async {
    try {
      final raw =
          await widget.api.post('/bookings/${booking['id']}/conversation', {});
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => ConversationScreen(
              api: widget.api,
              conversation: Map<String, dynamic>.from(raw as Map))));
    } catch (error) {
      if (!mounted) return;
      final message = error is PawCareApiException && error.statusCode == 409
          ? 'Chưa thể nhắn tin: cuộc trò chuyện chỉ mở khi lịch hẹn đã được thanh toán và chưa bị hủy.'
          : ApiMessages.friendly(error);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final canPop = Navigator.canPop(context);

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
          'Chi tiết lịch hẹn',
          style: TextStyle(
            fontWeight: FontWeight.w800,
            fontSize: 20,
            letterSpacing: -0.3,
            color: onSurface,
          ),
        ),
      ),
      body: LiquidAmbientBackground(
        child: FutureBuilder<Map<String, dynamic>?>(
          future: _booking,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snapshot.hasError) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.cloud_off_outlined,
                          size: 48, color: AppColors.coral),
                      const SizedBox(height: 12),
                      Text(
                        ApiMessages.friendly(snapshot.error),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 12),
                      FilledButton(
                        onPressed: () => setState(_reload),
                        child: const Text('Tải lại'),
                      ),
                    ],
                  ),
                ),
              );
            }
            if (snapshot.data == null) {
              final fallback = widget.fallbackNotification;
              if (fallback != null) {
                final title = '${fallback['title'] ?? 'Thông báo'}';
                final rawContent =
                    '${fallback['content'] ?? fallback['message'] ?? ''}';
                final content =
                    AppFormatters.replaceRawStatusInNotification(rawContent);
                final time = AppFormatters.relativeTime(
                    fallback['created_at'] ?? fallback['createdAt']);
                return ListView(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 40),
                  children: [
                    LiquidGlassCard(
                      radius: 22,
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                              color: onSurface,
                            ),
                          ),
                          if (time.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              time,
                              style: TextStyle(
                                fontSize: 12,
                                color: isDark
                                    ? const Color(0xFF94A3B8)
                                    : const Color(0xFF64748B),
                              ),
                            ),
                          ],
                          if (content.isNotEmpty) ...[
                            const SizedBox(height: 12),
                            Text(
                              content,
                              style: TextStyle(
                                fontSize: 14,
                                height: 1.45,
                                color: onSurface,
                              ),
                            ),
                          ],
                          const SizedBox(height: 16),
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: AppColors.coral.withValues(alpha: .10),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: AppColors.coral.withValues(alpha: .28),
                              ),
                            ),
                            child: const Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(Icons.info_outline_rounded,
                                    size: 18, color: AppColors.coral),
                                SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    'Lịch hẹn liên kết với thông báo này không còn tồn tại hoặc đã bị xóa.',
                                    style: TextStyle(
                                      fontSize: 13,
                                      height: 1.35,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                );
              }
              return Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.error_outline_rounded,
                        size: 48, color: AppColors.coral),
                    const SizedBox(height: 12),
                    const Text('Không tìm thấy thông tin lịch hẹn.'),
                    const SizedBox(height: 12),
                    FilledButton(
                      onPressed: () => setState(_reload),
                      child: const Text('Tải lại'),
                    ),
                  ],
                ),
              );
            }
            final b = snapshot.data!;
            final status = '${b['status'] ?? 'PENDING'}';
            final canCancel = {
              'PENDING_APPROVAL',
              'PENDING',
              'PENDING_PAYMENT',
              'CONFIRMED',
              'CHECKED_IN'
            }.contains(status);
            final canChat = {
              'PENDING_APPROVAL',
              'CONFIRMED',
              'CHECKED_IN',
              'IN_SERVICE',
              'SERVICE_DONE',
              'COMPLETED',
              'DISPUTED'
            }.contains(status);

            return RefreshIndicator(
              onRefresh: () async {
                setState(_reload);
                await _booking;
              },
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 40),
                children: [
                  // Thẻ thông tin chi tiết chính
                  LiquidGlassCard(
                    radius: 24,
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 4),
                              decoration: BoxDecoration(
                                color: AppColors.teal.withValues(alpha: .12),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                '#${b['id'] ?? ''}',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w800,
                                  color: AppColors.teal,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Flexible(child: BookingStatusChip(status)),
                          ],
                        ),
                        const SizedBox(height: 16),
                        Text(
                          '${b['service_name'] ?? 'Dịch vụ'}',
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.4,
                            color: onSurface,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            const Icon(Icons.calendar_today_rounded,
                                size: 16, color: AppColors.teal),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                AppFormatters.dateTime(b['booking_start']),
                                style: TextStyle(
                                  fontSize: 13.5,
                                  color: isDark
                                      ? const Color(0xFFCBD5E1)
                                      : const Color(0xFF334155),
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            const Icon(Icons.storefront_rounded,
                                size: 16, color: AppColors.cyan),
                            const SizedBox(width: 6),
                            Expanded(
                                child: Text(
                              'Provider: ${b['provider_name'] ?? 'PawCare'}',
                              style: TextStyle(
                                fontSize: 13.5,
                                color: isDark
                                    ? const Color(0xFF94A3B8)
                                    : const Color(0xFF64748B),
                              ),
                            )),
                            if (canChat)
                              TextButton.icon(
                                onPressed: () => _openChat(b),
                                icon: const Icon(
                                    Icons.chat_bubble_outline_rounded,
                                    size: 16),
                                label: const Text('Nhắn tin'),
                              ),
                          ],
                        ),
                        const Divider(height: 28),
                        Wrap(
                          alignment: WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 8,
                          runSpacing: 4,
                          children: [
                            const Text(
                              'Tổng chi phí:',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              AppFormatters.money(b['estimated_price']),
                              style: const TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.w900,
                                color: AppColors.teal,
                              ),
                            ),
                          ],
                        ),
                        if (status == 'PENDING_PAYMENT') ...[
                          const SizedBox(height: 12),
                          Builder(
                            builder: (_) {
                              final rawExpires = b['payment_hold_expires_at'] ??
                                  b['paymentHoldExpiresAt'];
                              final holdExpired =
                                  VietnamTime.isHoldExpired(rawExpires);
                              final deadlineLabel =
                                  VietnamTime.formatServerDeadlineVi(
                                      rawExpires);
                              return Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 10),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFF59E0B).withValues(
                                      alpha: isDark ? .18 : .10),
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: const Color(0xFFF59E0B)
                                        .withValues(alpha: .35),
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      holdExpired
                                          ? Icons.timer_off_outlined
                                          : Icons.timer_outlined,
                                      size: 18,
                                      color: const Color(0xFFD97706),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        holdExpired
                                            ? 'Đã hết thời hạn giữ chỗ 15 phút — máy chủ đang cập nhật trạng thái Hết hạn và mở lại khung giờ.'
                                            : deadlineLabel.isNotEmpty
                                                ? 'Đang giữ chỗ chờ thanh toán đến $deadlineLabel (Giờ VN).'
                                                : 'Đơn đang chờ thanh toán để giữ tiền vào Escrow.',
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          color: isDark
                                              ? const Color(0xFFFDE68A)
                                              : const Color(0xFF92400E),
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                        ] else if ({
                          'PENDING_APPROVAL',
                          'PENDING',
                          'CONFIRMED',
                          'CHECKED_IN',
                          'IN_SERVICE',
                          'SERVICE_DONE',
                          'DISPUTED',
                          'SYSTEM_REVIEW'
                        }.contains(status)) ...[
                          const SizedBox(height: 12),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 8),
                            decoration: BoxDecoration(
                              color: AppColors.teal
                                  .withValues(alpha: isDark ? .16 : .08),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                  color: AppColors.teal.withValues(alpha: .25)),
                            ),
                            child: Row(
                              children: [
                                const Icon(Icons.shield_outlined,
                                    size: 16, color: AppColors.teal),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    status == 'PENDING_APPROVAL' ||
                                            status == 'PENDING'
                                        ? 'Đã giữ tiền qua PawCare Escrow · Đang chờ Provider duyệt lịch hẹn.'
                                        : 'Tiền dịch vụ đang được giữ an toàn trong PawCare Escrow.',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: isDark
                                          ? const Color(0xFF94A3B8)
                                          : const Color(0xFF0F766E),
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        if (_lateWalletCreditAmount != null) ...[
                          const SizedBox(height: 12),
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: AppColors.teal
                                  .withValues(alpha: isDark ? .18 : .10),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                  color: AppColors.teal.withValues(alpha: .35)),
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Icon(
                                    Icons.account_balance_wallet_rounded,
                                    size: 18,
                                    color: AppColors.teal),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    'Khoản chuyển khoản đến muộn (${AppFormatters.money(_lateWalletCreditAmount)}) đã được cộng vào số dư Ví PawCare của bạn. Đơn cũ không tự khôi phục.',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      height: 1.4,
                                      fontWeight: FontWeight.w600,
                                      color: isDark
                                          ? const Color(0xFFE2E8F0)
                                          : const Color(0xFF0F766E),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ] else if (status == 'EXPIRED') ...[
                          const SizedBox(height: 12),
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? const Color(0xFF334155).withValues(alpha: .45)
                                  : const Color(0xFFF1F5F9),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: const Text(
                              'Đơn đặt lịch đã hết hạn giữ chỗ 15 phút và khung giờ đã được mở lại. Nếu tiền chuyển khoản đến sau hạn, hệ thống sẽ tự cộng vào Ví PawCare.',
                              style: TextStyle(fontSize: 12.5, height: 1.4),
                            ),
                          ),
                        ],
                        if (_escrowRefundAmount != null &&
                            {'REJECTED', 'CANCELLED'}.contains(status)) ...[
                          const SizedBox(height: 12),
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: const Color(0xFF7C3AED)
                                  .withValues(alpha: isDark ? .18 : .09),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: const Color(0xFF7C3AED)
                                    .withValues(alpha: .32),
                              ),
                            ),
                            child: Row(
                              children: [
                                const Icon(Icons.replay_rounded,
                                    size: 18, color: Color(0xFF7C3AED)),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    status == 'REJECTED'
                                        ? 'Đối tác đã từ chối lịch hẹn · Đã hoàn ${AppFormatters.money(_escrowRefundAmount)} về số dư Ví PawCare.'
                                        : 'Đã hoàn ${AppFormatters.money(_escrowRefundAmount)} từ Escrow về số dư Ví PawCare.',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                      color: isDark
                                          ? const Color(0xFFE9D5FF)
                                          : const Color(0xFF5B21B6),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        if ('${b['customer_note'] ?? ''}'.isNotEmpty) ...[
                          const SizedBox(height: 16),
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? const Color(0xFF334155)
                                      .withValues(alpha: .5)
                                  : const Color(0xFFF1F5F9),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Icon(Icons.notes_rounded,
                                    size: 16, color: AppColors.teal),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    'Ghi chú của bạn: ${b['customer_note']}',
                                    style: const TextStyle(fontSize: 13),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        if ('${b['provider_note'] ?? ''}'.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: AppColors.mint,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Icon(Icons.store_rounded,
                                    size: 16, color: AppColors.teal),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    'Lời nhắn từ tiệm: ${b['provider_note']}',
                                    style: const TextStyle(
                                        fontSize: 13, color: AppColors.navy),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),

                  // Khối tác vụ cho trạng thái SERVICE_DONE (Xác nhận hoàn tất & Có vấn đề / Khiếu nại)
                  if (status == 'SERVICE_DONE') ...[
                    const SizedBox(height: 16),
                    LiquidGlassCard(
                      radius: 20,
                      padding: const EdgeInsets.all(18),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.all(8),
                                decoration: BoxDecoration(
                                  color: AppColors.teal.withValues(alpha: .15),
                                  shape: BoxShape.circle,
                                ),
                                child: const Icon(Icons.task_alt_rounded,
                                    color: AppColors.teal, size: 20),
                              ),
                              const SizedBox(width: 12),
                              const Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Provider báo đã hoàn tất',
                                      style: TextStyle(
                                        fontWeight: FontWeight.w800,
                                        fontSize: 15,
                                        color: AppColors.teal,
                                      ),
                                    ),
                                    SizedBox(height: 2),
                                    Text(
                                      'Vui lòng xác nhận dịch vụ để giải ngân hoặc gửi khiếu nại nếu có vấn đề.',
                                      style: TextStyle(
                                          fontSize: 12,
                                          color: Color(0xFF94A3B8)),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          SizedBox(
                            height: 48,
                            child: FilledButton.icon(
                              onPressed: () => _confirmCompletion(b),
                              icon: const Icon(Icons.check_circle_rounded,
                                  size: 20),
                              label: const Text('Xác nhận hoàn tất',
                                  style: TextStyle(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 15)),
                              style: FilledButton.styleFrom(
                                backgroundColor: AppColors.teal,
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(14)),
                              ),
                            ),
                          ),
                          const SizedBox(height: 10),
                          SizedBox(
                            height: 48,
                            child: OutlinedButton.icon(
                              onPressed: () => _disputeBooking(b),
                              icon: const Icon(Icons.report_problem_outlined,
                                  size: 18),
                              label: const Text('Có vấn đề / Khiếu nại',
                                  style: TextStyle(
                                      fontWeight: FontWeight.w600,
                                      fontSize: 14)),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: AppColors.coral,
                                side: BorderSide(
                                    color:
                                        AppColors.coral.withValues(alpha: .5)),
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(14)),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],

                  // Khối hồ sơ tranh chấp làm việc riêng với Admin
                  if (_hasBookingDisputeRecord(b, status)) ...[
                    const SizedBox(height: 16),
                    LiquidGlassCard(
                      radius: 20,
                      padding: const EdgeInsets.all(18),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.all(8),
                                decoration: BoxDecoration(
                                  color: AppColors.coral.withValues(alpha: .14),
                                  shape: BoxShape.circle,
                                ),
                                child: const Icon(
                                  Icons.fact_check_outlined,
                                  color: AppColors.coral,
                                  size: 20,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      status == 'DISPUTED'
                                          ? 'Hồ sơ tranh chấp với Admin'
                                          : 'Hồ sơ tranh chấp đã lưu',
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w800,
                                        fontSize: 15,
                                        color: AppColors.coral,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      status == 'DISPUTED'
                                          ? 'Gửi giải trình, hình ảnh hoặc PDF riêng cho Admin PawCare xử lý.'
                                          : 'Xem lại lịch sử trao đổi riêng và bằng chứng đã gửi.',
                                      style: const TextStyle(
                                        fontSize: 12,
                                        color: Color(0xFF94A3B8),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          if (_isAwaitingCustomerEvidence) ...[
                            const SizedBox(height: 12),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: AppColors.coral.withValues(alpha: .12),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: AppColors.coral.withValues(alpha: .32),
                                ),
                              ),
                              child: const Row(
                                children: [
                                  Icon(
                                    Icons.campaign_outlined,
                                    size: 16,
                                    color: AppColors.coral,
                                  ),
                                  SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      'Admin đang yêu cầu bạn bổ sung giải trình hoặc bằng chứng.',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w700,
                                        color: AppColors.coral,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                          const SizedBox(height: 14),
                          SizedBox(
                            height: 46,
                            child: FilledButton.icon(
                              key: const ValueKey<String>(
                                'open-dispute-correspondence',
                              ),
                              onPressed: () => _openDisputeCorrespondence(b),
                              icon: const Icon(
                                Icons.upload_file_rounded,
                                size: 19,
                              ),
                              label: Text(
                                status == 'DISPUTED'
                                    ? 'Trao đổi & gửi bằng chứng'
                                    : 'Xem hồ sơ tranh chấp',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 14.5,
                                ),
                              ),
                              style: FilledButton.styleFrom(
                                backgroundColor: AppColors.teal,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(14),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],

                  // Nút Đổi lịch hẹn cho đơn CONFIRMED / PENDING
                  if ({'CONFIRMED', 'PENDING'}.contains(status)) ...[
                    const SizedBox(height: 16),
                    SizedBox(
                      height: 48,
                      child: OutlinedButton.icon(
                        key: const ValueKey('reschedule-booking-btn'),
                        onPressed: () => _openRescheduleSheet(b),
                        icon: const Icon(Icons.edit_calendar_rounded, size: 19),
                        label: const Text(
                          'Đổi lịch hẹn',
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 14.5,
                          ),
                        ),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppColors.teal,
                          side: BorderSide(
                            color: AppColors.teal.withValues(alpha: .45),
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                      ),
                    ),
                  ],

                  // Nút Xem trạng thái thanh toán VietQR nếu đang PENDING_PAYMENT
                  if (status == 'PENDING_PAYMENT') ...[
                    const SizedBox(height: 16),
                    SizedBox(
                      height: 50,
                      child: FilledButton.icon(
                        onPressed: () async {
                          final outcome = await Navigator.of(context)
                              .push<BookingCheckoutOutcome>(
                            MaterialPageRoute(
                              builder: (_) => BookingCheckoutScreen(
                                api: widget.api,
                                booking: b,
                              ),
                            ),
                          );
                          if (!mounted) return;
                          setState(_reload);
                          if (outcome?.action ==
                              BookingCheckoutAction.rechooseSlot) {
                            _openRebookAtProvider(b);
                          }
                        },
                        icon: const Icon(Icons.qr_code_rounded, size: 20),
                        label: Text(
                          VietnamTime.isHoldExpired(
                                  b['payment_hold_expires_at'] ??
                                      b['paymentHoldExpiresAt'])
                              ? 'Kiểm tra kết quả giữ chỗ & Ví'
                              : 'Xem mã VietQR & hạn giữ chỗ',
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                          ),
                        ),
                        style: FilledButton.styleFrom(
                          backgroundColor: AppColors.teal,
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14)),
                        ),
                      ),
                    ),
                  ],

                  // Nút Đặt lại khung giờ khác khi đơn EXPIRED / REJECTED / CANCELLED
                  if ({'EXPIRED', 'REJECTED', 'CANCELLED'}.contains(status)) ...[
                    const SizedBox(height: 16),
                    SizedBox(
                      height: 50,
                      child: FilledButton.icon(
                        key: const ValueKey('rebook-provider-btn'),
                        onPressed: () => _openRebookAtProvider(b),
                        icon: const Icon(Icons.event_repeat_rounded, size: 20),
                        label: const Text(
                          'Chọn lịch mới tại đối tác này',
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                          ),
                        ),
                        style: FilledButton.styleFrom(
                          backgroundColor: AppColors.teal,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                      ),
                    ),
                  ],

                  // Nút Hủy lịch hẹn trong trang chi tiết nếu đơn có thể hủy
                  if (canCancel) ...[
                    const SizedBox(height: 16),
                    SizedBox(
                      height: 48,
                      child: OutlinedButton.icon(
                        onPressed: () => _cancelBooking(b),
                        icon: const Icon(Icons.cancel_outlined, size: 18),
                        label: const Text('Hủy lịch hẹn',
                            style: TextStyle(
                                fontWeight: FontWeight.w600, fontSize: 14)),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppColors.coral,
                          side: BorderSide(
                              color: AppColors.coral.withValues(alpha: .4)),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14)),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Future<void> _openRebookAtProvider(Map<String, dynamic> b) async {
    final providerId =
        int.tryParse('${b['provider_id'] ?? b['providerId'] ?? ''}') ?? 0;
    final serviceId =
        int.tryParse('${b['service_id'] ?? b['serviceId'] ?? ''}');
    if (providerId <= 0) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => BookingScreen(
          api: widget.api,
          providerId: providerId,
          providerName: '${b['provider_name'] ?? 'Đối tác PawCare'}',
          initialServiceId: serviceId,
        ),
      ),
    );
    if (mounted) {
      setState(_reload);
    }
  }

  Future<void> _openRescheduleSheet(Map<String, dynamic> b) async {
    final changed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _RescheduleSlotSheet(
        api: widget.api,
        booking: b,
      ),
    );
    if (changed == true && mounted) {
      CustomerDataRefresh.instance.invalidate(const [
        CustomerResource.bookings,
        CustomerResource.notifications,
      ]);
      setState(_reload);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Đã gửi yêu cầu đổi lịch hẹn — chờ đối tác xác nhận.'),
        ),
      );
    }
  }
}

class _RescheduleSlotSheet extends StatefulWidget {
  const _RescheduleSlotSheet({
    required this.api,
    required this.booking,
  });

  final PawCareApi api;
  final Map<String, dynamic> booking;

  @override
  State<_RescheduleSlotSheet> createState() => _RescheduleSlotSheetState();
}

class _RescheduleSlotSheetState extends State<_RescheduleSlotSheet> {
  late DateTime _date;
  List<String> _slots = const [];
  String? _selectedSlot;
  bool _loading = true;
  bool _submitting = false;
  bool _providerClosed = false;
  String? _error;

  int get _bookingId => int.tryParse('${widget.booking['id']}') ?? 0;
  int get _providerId =>
      int.tryParse(
          '${widget.booking['provider_id'] ?? widget.booking['providerId'] ?? ''}') ??
      0;
  int get _serviceId =>
      int.tryParse(
          '${widget.booking['service_id'] ?? widget.booking['serviceId'] ?? ''}') ??
      0;
  int? get _staffId => int.tryParse(
      '${widget.booking['staff_id'] ?? widget.booking['staffId'] ?? ''}');

  @override
  void initState() {
    super.initState();
    _date = VietnamTime.defaultBookingDate();
    _loadSlots();
  }

  Future<void> _loadSlots() async {
    if (_providerId <= 0 || _serviceId <= 0) {
      setState(() {
        _loading = false;
        _error = 'Thiếu thông tin dịch vụ để tải khung giờ mới.';
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
      _selectedSlot = null;
    });
    try {
      final res = await widget.api.bookingAvailability(
        providerId: _providerId,
        serviceId: _serviceId,
        date: VietnamTime.formatYmd(_date),
        staffId: _staffId,
      );
      if (!mounted) return;
      final accepting = res['acceptingBookings'];
      final isClosed = accepting == false || accepting == 0 || '$accepting' == '0';
      final rawSlots = res['slots'];
      final list = rawSlots is List
          ? rawSlots.map((e) => '$e'.trim()).where((s) => s.isNotEmpty).toList()
          : <String>[];
      setState(() {
        _providerClosed = isClosed;
        _slots = list;
        _loading = false;
      });
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _slots = const [];
        _error = ApiMessages.friendly(err);
      });
    }
  }

  Future<void> _pickDate() async {
    final vnNow = VietnamTime.now();
    final first = DateTime(vnNow.year, vnNow.month, vnNow.day);
    final picked = await showDatePicker(
      context: context,
      firstDate: first,
      lastDate: first.add(const Duration(days: 180)),
      initialDate: _date.isBefore(first) ? first : _date,
    );
    if (picked != null) {
      setState(() => _date = picked);
      await _loadSlots();
    }
  }

  Future<void> _submitReschedule() async {
    if (_selectedSlot == null || _submitting) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await widget.api.rescheduleBooking(
        bookingId: _bookingId,
        bookingStart: _selectedSlot!,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = ApiMessages.friendly(err);
        _selectedSlot = null;
      });
      if (ApiMessages.bookingConflictCode(err) != null) {
        await _loadSlots();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return LiquidModalSheet(
      title: 'Đổi lịch hẹn #$_bookingId',
      subtitle: 'Chọn ngày và khung giờ trống thực tế (Giờ Việt Nam)',
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            OutlinedButton.icon(
              onPressed: _submitting ? null : _pickDate,
              icon: const Icon(Icons.calendar_today_rounded, size: 18),
              label: Text(
                '${VietnamTime.weekdayVi(_date)}, ${VietnamTime.formatDmy(_date)}',
              ),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(46),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
            const SizedBox(height: 14),
            if (_error != null) ...[
              Container(
                padding: const EdgeInsets.all(12),
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: AppColors.coral.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  _error!,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.coral,
                  ),
                ),
              ),
            ],
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 28),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_providerClosed)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Text(
                  'Đối tác hiện đang tạm đóng nhận lịch mới nên chưa thể đổi sang giờ khác.',
                  textAlign: TextAlign.center,
                ),
              )
            else if (_slots.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Text(
                  'Không còn khung giờ trống nào trong ngày đã chọn. Hãy chọn một ngày khác.',
                  textAlign: TextAlign.center,
                ),
              )
            else
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: _slots.map((slotIso) {
                  final selected = _selectedSlot == slotIso;
                  final label = VietnamTime.formatSlotTime(slotIso);
                  return ChoiceChip(
                    label: Text(
                      label,
                      style: const TextStyle(
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                    selected: selected,
                    selectedColor: AppColors.teal,
                    labelStyle: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: selected
                          ? Colors.white
                          : (isDark ? Colors.white : AppColors.navy),
                    ),
                    onSelected: _submitting
                        ? null
                        : (_) => setState(() => _selectedSlot = slotIso),
                  );
                }).toList(),
              ),
            const SizedBox(height: 20),
            SizedBox(
              height: 48,
              child: FilledButton(
                onPressed: (_selectedSlot == null || _submitting || _loading)
                    ? null
                    : _submitReschedule,
                child: Text(
                  _submitting ? 'Đang lưu giờ mới...' : 'Xác nhận đổi lịch',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
