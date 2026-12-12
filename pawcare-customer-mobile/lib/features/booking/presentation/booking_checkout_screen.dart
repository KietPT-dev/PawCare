import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/network/api_messages.dart';
import '../../../core/network/pawcare_api.dart';
import '../../../core/state/customer_data_refresh.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/app_formatters.dart';
import '../../../core/utils/booking_wallet_events.dart';
import '../../../core/utils/vietnam_time.dart';
import '../../../core/widgets/ui.dart';

enum BookingCheckoutAction {
  completedAwaitingApproval,
  rechooseSlot,
  dismissed,
}

class BookingCheckoutOutcome {
  const BookingCheckoutOutcome({
    required this.action,
    this.bookingId,
    this.conflictCode,
    this.message,
  });

  final BookingCheckoutAction action;
  final int? bookingId;
  final String? conflictCode;
  final String? message;

  bool get isCompleted =>
      action == BookingCheckoutAction.completedAwaitingApproval;
}

class BookingCheckoutScreen extends StatefulWidget {
  const BookingCheckoutScreen({
    super.key,
    required this.api,
    required this.booking,
  });

  final PawCareApi api;
  final Map<String, dynamic> booking;

  @override
  State<BookingCheckoutScreen> createState() => _BookingCheckoutScreenState();
}

class _BookingCheckoutScreenState extends State<BookingCheckoutScreen>
    with WidgetsBindingObserver {
  late Future<Map<String, dynamic>> _walletFuture;
  String _method = 'WALLET';
  bool _paying = false;

  int? _bookingId;
  Map<String, dynamic>? _payment;
  String? _paymentHoldExpiresAt;
  String _serverBookingStatus = 'PENDING_PAYMENT';

  Timer? _timer;
  Duration _remaining = Duration.zero;
  bool _checking = false;
  bool _loadingExisting = false;
  bool _completedDialogShown = false;

  bool _lateCreditDetected = false;
  num? _lateCreditAmount;
  bool _refundDetected = false;
  num? _refundAmount;
  num? _latestWalletAvailable;
  String? _syncError;

  bool get _isExistingBooking => widget.booking['id'] != null;

  num get _amount =>
      _num(widget.booking['amount'] ?? widget.booking['estimated_price']);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _walletFuture = widget.api.wallet();
    if (_isExistingBooking) {
      _bookingId = int.tryParse('${widget.booking['id']}');
      _serverBookingStatus =
          '${widget.booking['status'] ?? 'PENDING_PAYMENT'}'.toUpperCase();
      _paymentHoldExpiresAt = (widget.booking['payment_hold_expires_at'] ??
              widget.booking['paymentHoldExpiresAt'])
          ?.toString();
      _bootstrapExistingPendingBooking();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted && _payment != null) {
      _recomputeRemainingFromServerDeadline();
      unawaited(_syncServerBookingAndLedger());
    }
  }

  Future<void> _bootstrapExistingPendingBooking() async {
    final id = _bookingId;
    if (id == null || id <= 0) return;
    setState(() => _loadingExisting = true);
    try {
      final cached = await PendingVietQrStore.load(id);
      Map<String, dynamic> hydrated = <String, dynamic>{
        'bookingId': id,
        'paymentMethod': 'VIETQR',
        'amount': _amount,
        if (cached != null) ...cached,
      };

      final depId = int.tryParse('${hydrated['paymentDepositId'] ?? ''}');
      if (depId != null && depId > 0) {
        try {
          final liveDep = await widget.api.walletTopUpStatus(depId);
          hydrated = <String, dynamic>{
            ...hydrated,
            ...liveDep,
            'bookingId': id,
          };
        } catch (_) {}
      }

      if (hydrated['paymentHoldExpiresAt'] != null &&
          (_paymentHoldExpiresAt == null || _paymentHoldExpiresAt!.isEmpty)) {
        _paymentHoldExpiresAt = '${hydrated['paymentHoldExpiresAt']}';
      }

      if (!mounted) return;
      setState(() {
        _payment = hydrated;
        _loadingExisting = false;
      });
      _recomputeRemainingFromServerDeadline();
      _startTicker();
      await _syncServerBookingAndLedger();
    } finally {
      if (mounted && _loadingExisting) {
        setState(() => _loadingExisting = false);
      }
    }
  }

  void _recomputeRemainingFromServerDeadline() {
    if (_paymentHoldExpiresAt == null || _paymentHoldExpiresAt!.isEmpty) {
      return;
    }
    final next = VietnamTime.remainingHold(_paymentHoldExpiresAt);
    if (mounted) {
      setState(() => _remaining = next);
    } else {
      _remaining = next;
    }
  }

  void _startTicker() {
    _timer?.cancel();
    var ticks = 0;
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      ticks++;
      _recomputeRemainingFromServerDeadline();

      final terminal = {
        'PENDING_APPROVAL',
        'CONFIRMED',
        'REJECTED',
        'COMPLETED',
      }.contains(_serverBookingStatus);
      if (terminal) {
        _timer?.cancel();
        return;
      }

      final expiredLocal = _paymentHoldExpiresAt != null &&
          VietnamTime.isHoldExpired(_paymentHoldExpiresAt);
      // Poll every 3s right around/after expiry transition, or every 4s while waiting.
      final interval = expiredLocal ? 3 : 4;
      if (ticks % interval == 0) {
        unawaited(_syncServerBookingAndLedger());
      }
    });
  }

  Future<void> _startPayment() async {
    setState(() => _paying = true);
    try {
      final payload = <String, dynamic>{
        'petId': widget.booking['petId'],
        'providerId': widget.booking['providerId'],
        'serviceId': widget.booking['serviceId'],
        if (widget.booking['staffId'] != null)
          'staffId': widget.booking['staffId'],
        'bookingStart': widget.booking['bookingStart'],
        'customerNote': widget.booking['customerNote'] ?? '',
        'paymentMethod': _method,
      };
      final created = Map<String, dynamic>.from(
        await widget.api.post('/bookings', payload) as Map,
      );
      final createdId = int.tryParse('${created['id']}') ?? 0;
      final payment = Map<String, dynamic>.from(created['payment'] as Map);
      final holdExpires = (created['paymentHoldExpiresAt'] ??
              created['payment_hold_expires_at'])
          ?.toString();

      CustomerDataRefresh.instance.invalidate(const [
        CustomerResource.bookings,
        CustomerResource.wallet,
        CustomerResource.walletTransactions,
        CustomerResource.notifications,
      ]);

      if (!mounted) return;
      _bookingId = createdId;

      if (_method == 'WALLET' || '${payment['status']}' == 'ESCROW_HELD') {
        _serverBookingStatus = 'PENDING_APPROVAL';
        _showPaidAwaitingApprovalDialog();
        return;
      }

      if (createdId > 0) {
        await PendingVietQrStore.save(createdId, {
          ...payment,
          if (holdExpires != null) 'paymentHoldExpiresAt': holdExpires,
        });
      }

      if (!mounted) return;
      setState(() {
        _payment = payment;
        _paymentHoldExpiresAt = holdExpires;
        _serverBookingStatus = 'PENDING_PAYMENT';
      });
      _recomputeRemainingFromServerDeadline();
      _startTicker();
    } catch (error) {
      if (!mounted) return;
      final conflict = ApiMessages.bookingConflictCode(error);
      final friendly = ApiMessages.friendly(error);
      if (conflict != null) {
        Navigator.pop(
          context,
          BookingCheckoutOutcome(
            action: BookingCheckoutAction.rechooseSlot,
            conflictCode: conflict,
            message: friendly,
          ),
        );
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(friendly)),
      );
    } finally {
      if (mounted) setState(() => _paying = false);
    }
  }

  Future<void> _syncServerBookingAndLedger() async {
    final id = _bookingId ?? int.tryParse('${_payment?['bookingId'] ?? ''}');
    if (_checking || id == null || id <= 0) return;
    setState(() {
      _checking = true;
      _syncError = null;
    });
    try {
      final bookings = await widget.api.list('/bookings');
      final row = bookings.cast<Map<String, dynamic>?>().firstWhere(
            (b) => '${b?['id']}' == '$id',
            orElse: () => null,
          );
      if (row == null) return;

      final liveStatus = '${row['status'] ?? 'PENDING_PAYMENT'}'.toUpperCase();
      final liveExpires =
          (row['payment_hold_expires_at'] ?? row['paymentHoldExpiresAt'])
              ?.toString();

      var lateCredited = _lateCreditDetected;
      num? lateAmt = _lateCreditAmount;
      var refunded = _refundDetected;
      num? refundAmt = _refundAmount;
      num? walletAvail = _latestWalletAvailable;

      if ({'EXPIRED', 'CANCELLED', 'REJECTED'}.contains(liveStatus)) {
        try {
          final results = await Future.wait([
            widget.api.walletTransactions(),
            widget.api.wallet(),
          ]);
          final txs = results[0] as List<Map<String, dynamic>>;
          final w = results[1] as Map<String, dynamic>;
          walletAvail = _num(w['availableBalance'] ?? w['available_balance']);

          for (final tx in txs) {
            if ('${tx['booking_id'] ?? tx['bookingId']}' != '$id') continue;
            if (BookingWalletEvents.isLateCredit(tx)) {
              lateCredited = true;
              lateAmt = _num(tx['amount']).abs();
            }
            if (BookingWalletEvents.isEscrowRefund(tx)) {
              refunded = true;
              refundAmt = _num(tx['amount']).abs();
            }
          }
        } catch (_) {}
      }

      if ({'PENDING_APPROVAL', 'CONFIRMED', 'COMPLETED'}.contains(liveStatus)) {
        await PendingVietQrStore.remove(id);
        CustomerDataRefresh.instance.invalidate(const [
          CustomerResource.bookings,
          CustomerResource.wallet,
          CustomerResource.walletTransactions,
          CustomerResource.notifications,
        ]);
      }

      if (!mounted) return;
      setState(() {
        _serverBookingStatus = liveStatus;
        if (liveExpires != null && liveExpires.isNotEmpty) {
          _paymentHoldExpiresAt = liveExpires;
        }
        _lateCreditDetected = lateCredited;
        _lateCreditAmount = lateAmt;
        _refundDetected = refunded;
        _refundAmount = refundAmt;
        _latestWalletAvailable = walletAvail;
      });
      _recomputeRemainingFromServerDeadline();

      if (liveStatus == 'PENDING_APPROVAL' || liveStatus == 'CONFIRMED') {
        _showPaidAwaitingApprovalDialog();
      }
    } catch (err) {
      if (mounted) {
        setState(() {
          _syncError = ApiMessages.friendly(
            err,
            fallback: 'Chưa thể đồng bộ trạng thái thanh toán từ máy chủ.',
          );
        });
      }
    } finally {
      if (mounted) {
        setState(() => _checking = false);
      } else {
        _checking = false;
      }
    }
  }

  void _showPaidAwaitingApprovalDialog() {
    if (_completedDialogShown || !mounted) return;
    _completedDialogShown = true;
    _timer?.cancel();
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 24),
        child: LiquidGlassCard(
          radius: 28,
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 72,
                height: 72,
                decoration: BoxDecoration(
                  color: AppColors.success.withValues(alpha: .14),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: AppColors.success.withValues(alpha: .32),
                    width: 2,
                  ),
                ),
                child: const Icon(
                  Icons.check_circle_rounded,
                  color: AppColors.success,
                  size: 44,
                ),
              ),
              const SizedBox(height: 18),
              Text(
                'Đã thanh toán · Chờ Provider duyệt',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.3,
                  color: Theme.of(dialogCtx).colorScheme.onSurface,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Tiền dịch vụ đã được tạm giữ an toàn qua PawCare Escrow. Đối tác sẽ sớm xác nhận lịch hẹn của bé (nếu đối tác từ chối, 100% tiền sẽ hoàn về Ví PawCare).',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13.5,
                  height: 1.4,
                  color: Theme.of(dialogCtx).brightness == Brightness.dark
                      ? const Color(0xFF94A3B8)
                      : const Color(0xFF64748B),
                ),
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: AppColors.teal.withValues(alpha: .08),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      'Trạng thái đơn:',
                      style:
                          TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                    ),
                    Text(
                      'Chờ Provider duyệt · ${AppFormatters.money(_amount)}',
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: AppColors.teal,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 22),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () {
                    Navigator.pop(dialogCtx);
                    Navigator.pop(
                      context,
                      BookingCheckoutOutcome(
                        action: BookingCheckoutAction.completedAwaitingApproval,
                        bookingId: _bookingId,
                      ),
                    );
                  },
                  child: const Text('Hoàn tất'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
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
                  onPressed: () => Navigator.pop(
                    context,
                    BookingCheckoutOutcome(
                      action: BookingCheckoutAction.dismissed,
                      bookingId: _bookingId,
                    ),
                  ),
                ),
              )
            : null,
        title: Text(
          'Thanh toán đặt lịch',
          style: TextStyle(
            fontWeight: FontWeight.w800,
            fontSize: 18,
            letterSpacing: -0.3,
            color: onSurface,
          ),
        ),
      ),
      body: LiquidAmbientBackground(
        child: _loadingExisting
            ? const Center(child: CircularProgressIndicator())
            : _payment == null
                ? _methodChooser(isDark, onSurface)
                : _vietQrHoldView(isDark, onSurface),
      ),
    );
  }

  Widget _methodChooser(bool isDark, Color onSurface) =>
      FutureBuilder<Map<String, dynamic>>(
        future: _walletFuture,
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
                    Text(
                      ApiMessages.friendly(snapshot.error),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 12),
                    FilledButton(
                      onPressed: () =>
                          setState(() => _walletFuture = widget.api.wallet()),
                      child: const Text('Tải lại số dư'),
                    ),
                  ],
                ),
              ),
            );
          }
          final balance = _num(
            snapshot.data?['availableBalance'] ??
                snapshot.data?['available_balance'],
          );
          final enough = balance >= _amount;
          if (!enough && _method == 'WALLET') {
            _method = 'VIETQR';
          }

          return ListView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 40),
            children: [
              _summary(isDark, onSurface),
              const SizedBox(height: 18),
              const SectionTitle('Chọn phương thức'),
              _MethodCard(
                selected: _method == 'WALLET',
                enabled: enough,
                icon: Icons.account_balance_wallet_outlined,
                iconColor: const Color(0xFF0284C7),
                title: 'Thanh toán bằng Ví PawCare',
                subtitle: enough
                    ? 'Số dư khả dụng: ${AppFormatters.money(balance)}'
                    : 'Số dư ${AppFormatters.money(balance)} chưa đủ để thanh toán',
                onTap: () => setState(() => _method = 'WALLET'),
              ),
              const SizedBox(height: 12),
              _MethodCard(
                selected: _method == 'VIETQR',
                enabled: true,
                icon: Icons.qr_code_2_rounded,
                iconColor: AppColors.teal,
                title: 'Chuyển khoản ngân hàng (VietQR)',
                subtitle: 'Giữ chỗ trong 15 phút chờ xác nhận chuyển khoản',
                onTap: () => setState(() => _method = 'VIETQR'),
              ),
              const SizedBox(height: 24),
              SizedBox(
                height: 50,
                child: FilledButton.icon(
                  key: const ValueKey('checkout-submit-btn'),
                  onPressed: _paying || (_method == 'WALLET' && !enough)
                      ? null
                      : _startPayment,
                  icon: Icon(
                    _method == 'WALLET'
                        ? Icons.lock_outline_rounded
                        : Icons.qr_code_rounded,
                    size: 20,
                  ),
                  label: Text(
                    _paying
                        ? 'Đang xác nhận chỗ trống...'
                        : _method == 'WALLET'
                            ? 'Thanh toán ${AppFormatters.money(_amount)}'
                            : 'Tạo mã VietQR & giữ chỗ 15 phút',
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.teal.withValues(alpha: .10),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: AppColors.teal.withValues(alpha: .2),
                  ),
                ),
                child: const Row(
                  children: [
                    Icon(Icons.shield_outlined,
                        size: 20, color: AppColors.teal),
                    SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Máy chủ kiểm tra khóa chống đặt trùng ngay khi tạo đơn. Tiền được bảo vệ qua PawCare Escrow.',
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.35,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      );

  Widget _summary(bool isDark, Color onSurface) => LiquidGlassCard(
        radius: 24,
        padding: const EdgeInsets.all(22),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            AppColors.teal.withValues(alpha: isDark ? .28 : .14),
            AppColors.cyan.withValues(alpha: isDark ? .12 : .06),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: AppColors.teal.withValues(alpha: .14),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Text(
                'TỔNG THANH TOÁN',
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 11,
                  letterSpacing: 0.5,
                  color: AppColors.teal,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              AppFormatters.money(_amount),
              style: TextStyle(
                fontWeight: FontWeight.w900,
                fontSize: 28,
                letterSpacing: -0.5,
                color: onSurface,
              ),
            ),
            if (widget.booking['providerName'] != null ||
                widget.booking['provider_name'] != null) ...[
              const SizedBox(height: 4),
              Text(
                '${widget.booking['providerName'] ?? widget.booking['provider_name']} · ${widget.booking['serviceName'] ?? widget.booking['service_name'] ?? ''}',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: isDark
                      ? const Color(0xFF94A3B8)
                      : const Color(0xFF64748B),
                ),
              ),
            ],
            if (widget.booking['staffName'] != null) ...[
              const SizedBox(height: 3),
              Text(
                'Nhân viên: ${widget.booking['staffName']}',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: isDark
                      ? const Color(0xFFCBD5E1)
                      : const Color(0xFF475569),
                ),
              ),
            ],
          ],
        ),
      );

  Widget _vietQrHoldView(bool isDark, Color onSurface) {
    final payment = _payment!;
    final code = '${payment['paymentCode'] ?? payment['payment_code'] ?? ''}';
    final qr = '${payment['qrUrl'] ?? payment['qr_url'] ?? ''}';
    final deadlineLabel =
        VietnamTime.formatServerDeadlineVi(_paymentHoldExpiresAt);
    final clockReachedZero = _paymentHoldExpiresAt != null &&
        _paymentHoldExpiresAt!.isNotEmpty &&
        VietnamTime.isHoldExpired(_paymentHoldExpiresAt);

    final isExpiredOrCancelled = _serverBookingStatus == 'EXPIRED' ||
        _serverBookingStatus == 'CANCELLED';
    final isRejected = _serverBookingStatus == 'REJECTED';
    final isTransitionSyncing =
        _serverBookingStatus == 'PENDING_PAYMENT' && clockReachedZero;

    if (isRejected) {
      return _buildRejectedRefundView(isDark, onSurface);
    }

    if (isExpiredOrCancelled || isTransitionSyncing) {
      return _buildExpiredOrTransitionView(
        isDark: isDark,
        onSurface: onSurface,
        isTransitionSyncing: isTransitionSyncing,
        deadlineLabel: deadlineLabel,
      );
    }

    return RefreshIndicator(
      onRefresh: _syncServerBookingAndLedger,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 40),
        children: [
          LiquidGlassCard(
            radius: 20,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppColors.coral.withValues(alpha: .14),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.timer_outlined,
                    color: AppColors.coral,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _paymentHoldExpiresAt != null &&
                                _paymentHoldExpiresAt!.isNotEmpty
                            ? _clock(_remaining)
                            : 'Đang giữ chỗ',
                        style: const TextStyle(
                          fontSize: 24,
                          fontWeight: FontWeight.w900,
                          color: AppColors.coral,
                          letterSpacing: 0.5,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                      Text(
                        deadlineLabel.isNotEmpty
                            ? 'Hạn giữ chỗ: $deadlineLabel (Giờ VN)'
                            : 'Đang chờ xác nhận chuyển khoản từ máy chủ',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: isDark
                              ? const Color(0xFF94A3B8)
                              : const Color(0xFF64748B),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(24),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? .4 : .1),
                  blurRadius: 24,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: qr.isEmpty
                ? Column(
                    children: [
                      const Icon(Icons.qr_code_2,
                          size: 140, color: AppColors.navy),
                      const SizedBox(height: 10),
                      Text(
                        code.isNotEmpty
                            ? 'Chuyển khoản theo đúng mã nội dung $code bên dưới.'
                            : 'Đang tải thông tin mã chuyển khoản từ máy chủ…',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: AppColors.navy,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  )
                : ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Image.network(
                      qr,
                      height: 236,
                      errorBuilder: (_, __, ___) => const SizedBox(
                        height: 170,
                        child: Center(
                          child: Text(
                            'Không thể tải ảnh mã QR. Hãy chuyển khoản theo đúng số tiền và nội dung bên dưới.',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: AppColors.navy),
                          ),
                        ),
                      ),
                    ),
                  ),
          ),
          const SizedBox(height: 16),
          LiquidGlassCard(
            radius: 20,
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                _TransferLine(
                  label: 'Số tiền chuyển khoản',
                  value: AppFormatters.money(payment['amount'] ?? _amount),
                  isAmount: true,
                  copy: false,
                ),
                if (code.isNotEmpty) ...[
                  const Divider(height: 18),
                  _TransferLine(
                    label: 'Nội dung chuyển khoản (bắt buộc đúng)',
                    value: code,
                    isAmount: false,
                    copy: true,
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 14),
          if (_syncError != null) ...[
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.coral.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                _syncError!,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.coral,
                ),
              ),
            ),
            const SizedBox(height: 10),
          ],
          Text(
            'Sau khi máy chủ xác nhận thanh toán đúng hạn, đơn sẽ chuyển sang trạng thái Chờ Provider duyệt. Nếu tiền đến sau khi đơn đã hết hạn 15 phút, khoản tiền sẽ được cộng vào Ví PawCare và đơn cũ không tự khôi phục.',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12,
              height: 1.4,
              color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
            ),
          ),
          const SizedBox(height: 12),
          Center(
            child: TextButton.icon(
              onPressed: _checking ? null : _syncServerBookingAndLedger,
              icon: _checking
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh_rounded, size: 18),
              label: Text(
                _checking ? 'Đang kiểm tra máy chủ...' : 'Làm mới trạng thái',
              ),
              style: TextButton.styleFrom(
                foregroundColor: AppColors.teal,
                textStyle: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildExpiredOrTransitionView({
    required bool isDark,
    required Color onSurface,
    required bool isTransitionSyncing,
    required String deadlineLabel,
  }) {
    final isCancelled = _serverBookingStatus == 'CANCELLED';
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 40),
      children: [
        LiquidGlassCard(
          radius: 24,
          padding: const EdgeInsets.all(22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: (isTransitionSyncing
                              ? const Color(0xFFD97706)
                              : AppColors.coral)
                          .withValues(alpha: 0.14),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      isTransitionSyncing
                          ? Icons.sync_rounded
                          : Icons.timer_off_outlined,
                      color: isTransitionSyncing
                          ? const Color(0xFFD97706)
                          : AppColors.coral,
                      size: 26,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          isTransitionSyncing
                              ? 'Đã qua hạn giữ chỗ 15 phút'
                              : isCancelled
                                  ? 'Đơn đặt lịch đã bị hủy'
                                  : 'Hết hạn giữ chỗ · Lịch đã mở lại',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                            color: onSurface,
                          ),
                        ),
                        if (deadlineLabel.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            'Mốc hết hạn: $deadlineLabel (Giờ VN)',
                            style: TextStyle(
                              fontSize: 12,
                              color: isDark
                                  ? const Color(0xFF94A3B8)
                                  : const Color(0xFF64748B),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Text(
                isTransitionSyncing
                    ? 'Đồng hồ giữ chỗ đã kết thúc và máy chủ đang đồng bộ trạng thái cuối cùng (hoặc webhook ngân hàng đang xử lý). Khung giờ này không còn được giữ — vui lòng không chuyển khoản thêm theo mã cũ.'
                    : 'Đơn #${_bookingId ?? ''} không còn giữ chỗ và khung giờ đã được mở lại trên hệ thống. Đơn cũ không tự khôi phục.',
                style: TextStyle(
                  fontSize: 13.5,
                  height: 1.45,
                  color: isDark
                      ? const Color(0xFFCBD5E1)
                      : const Color(0xFF334155),
                ),
              ),
              if (_lateCreditDetected) ...[
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color:
                        AppColors.teal.withValues(alpha: isDark ? 0.18 : 0.10),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: AppColors.teal.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(
                        Icons.account_balance_wallet_rounded,
                        color: AppColors.teal,
                        size: 22,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Tiền chuyển đến muộn đã cộng vào Ví PawCare',
                              style: TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 13.5,
                                color: AppColors.teal,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Khoản chuyển ${AppFormatters.money(_lateCreditAmount ?? _amount)} đến sau khi đơn hết hạn/hủy đã được cộng vào số dư Ví PawCare'
                              '${_latestWalletAvailable != null ? ' (Số dư khả dụng hiện tại: ${AppFormatters.money(_latestWalletAvailable)})' : ''}. '
                              'Đơn cũ không tự khôi phục; bạn có thể chọn lại lịch mới và dùng ngay số dư ví này.',
                              style: TextStyle(
                                fontSize: 12.5,
                                height: 1.4,
                                color: isDark
                                    ? const Color(0xFFE2E8F0)
                                    : const Color(0xFF0F172A),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ] else ...[
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: isDark
                        ? const Color(0xFF1E293B).withValues(alpha: 0.6)
                        : const Color(0xFFF1F5F9),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Text(
                    'Lưu ý: Nếu bạn đã lỡ chuyển khoản sát thời điểm hết hạn, khoản tiền khi đến hệ thống sẽ được cộng vào Ví PawCare (không mất tiền và không tự khôi phục đơn cũ). Bấm "Kiểm tra lại trạng thái & Ví" bên dưới để cập nhật.',
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.4,
                      color: isDark
                          ? const Color(0xFF94A3B8)
                          : const Color(0xFF475569),
                    ),
                  ),
                ),
              ],
              if (_refundDetected) ...[
                const SizedBox(height: 16),
                Text(
                  'Đã hoàn ${AppFormatters.money(_refundAmount ?? _amount)} từ Escrow về Ví PawCare.',
                  style: const TextStyle(
                      color: AppColors.teal, fontWeight: FontWeight.w700),
                ),
              ],
              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                height: 48,
                child: FilledButton.icon(
                  key: const ValueKey('expired-rechoose-slot-btn'),
                  onPressed: () => Navigator.pop(
                    context,
                    BookingCheckoutOutcome(
                      action: BookingCheckoutAction.rechooseSlot,
                      bookingId: _bookingId,
                      message:
                          'Đơn trước đã hết hạn giữ chỗ. Hãy chọn lại khung giờ trống mới.',
                    ),
                  ),
                  icon: const Icon(Icons.event_repeat_rounded, size: 19),
                  label: const Text('Quay lại chọn lịch khác'),
                ),
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                height: 46,
                child: OutlinedButton.icon(
                  onPressed: _checking ? null : _syncServerBookingAndLedger,
                  icon: _checking
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh_rounded, size: 18),
                  label: Text(
                    _checking
                        ? 'Đang kiểm tra...'
                        : 'Kiểm tra lại trạng thái & Ví',
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildRejectedRefundView(bool isDark, Color onSurface) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 40),
      children: [
        LiquidGlassCard(
          radius: 24,
          padding: const EdgeInsets.all(22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: AppColors.coral.withValues(alpha: 0.14),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.replay_circle_filled_rounded,
                      color: AppColors.coral,
                      size: 26,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Đối tác từ chối đơn · Đã hoàn tiền về Ví',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        color: onSurface,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Text(
                _refundDetected
                    ? 'Khoản tạm giữ ${AppFormatters.money(_refundAmount ?? _amount)} đã được hoàn đầy đủ về số dư Ví PawCare của bạn'
                        '${_latestWalletAvailable != null ? ' (Số dư khả dụng: ${AppFormatters.money(_latestWalletAvailable)})' : ''}.'
                    : 'Đơn đặt lịch đã bị đối tác từ chối. Bạn có thể kiểm tra số dư hoàn lại trong mục Ví PawCare.',
                style: const TextStyle(fontSize: 13.5, height: 1.45),
              ),
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                height: 48,
                child: FilledButton(
                  onPressed: () => Navigator.pop(
                    context,
                    BookingCheckoutOutcome(
                      action: BookingCheckoutAction.rechooseSlot,
                      bookingId: _bookingId,
                    ),
                  ),
                  child: const Text('Quay lại chọn lịch khác'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _MethodCard extends StatelessWidget {
  const _MethodCard({
    required this.selected,
    required this.enabled,
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final bool selected, enabled;
  final IconData icon;
  final Color iconColor;
  final String title, subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;

    return Opacity(
      opacity: enabled ? 1 : .55,
      child: LiquidGlassCard(
        radius: 20,
        padding: const EdgeInsets.all(16),
        borderWidth: selected ? 2 : 1.2,
        gradient: selected
            ? LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  AppColors.teal.withValues(alpha: isDark ? .28 : .14),
                  AppColors.cyan.withValues(alpha: isDark ? .12 : .06),
                ],
              )
            : null,
        onTap: enabled ? onTap : null,
        child: Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: selected
                    ? AppColors.teal.withValues(alpha: .22)
                    : iconColor.withValues(alpha: .12),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Icon(
                icon,
                color: selected ? AppColors.teal : iconColor,
                size: 22,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 15,
                      color: onSurface,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: isDark
                          ? const Color(0xFF94A3B8)
                          : const Color(0xFF64748B),
                    ),
                  ),
                ],
              ),
            ),
            Container(
              width: 22,
              height: 22,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: selected ? AppColors.teal : Colors.transparent,
                border: Border.all(
                  color: selected
                      ? AppColors.teal
                      : (isDark
                          ? const Color(0xFF475569)
                          : const Color(0xFFCBD5E1)),
                  width: 2,
                ),
              ),
              child: selected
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

class _TransferLine extends StatelessWidget {
  const _TransferLine({
    required this.label,
    required this.value,
    required this.copy,
    this.isAmount = false,
  });

  final String label, value;
  final bool copy;
  final bool isAmount;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;

    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: isDark
                      ? const Color(0xFF94A3B8)
                      : const Color(0xFF64748B),
                ),
              ),
              const SizedBox(height: 3),
              Text(
                value,
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: isAmount ? 18 : 16,
                  color: isAmount ? AppColors.teal : onSurface,
                  letterSpacing: isAmount ? 0 : 0.5,
                ),
              ),
            ],
          ),
        ),
        if (copy)
          IconButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: value));
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('Đã sao chép nội dung chuyển khoản.'),
                ),
              );
            },
            icon: const Icon(Icons.copy_rounded, color: AppColors.teal),
            tooltip: 'Sao chép',
          ),
      ],
    );
  }
}

num _num(dynamic value) => value is num ? value : num.tryParse('$value') ?? 0;

String _clock(Duration value) {
  final totalMinutes = value.inMinutes;
  final seconds = value.inSeconds.remainder(60);
  return '${totalMinutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
}
