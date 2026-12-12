import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/network/api_messages.dart';
import '../../../core/network/pawcare_api.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/app_formatters.dart';
import '../../../core/utils/vietnam_time.dart';
import '../../../core/widgets/ui.dart';
import '../../discovery/provider_availability_meta.dart';
import '../../pets/presentation/pets_screen.dart';
import 'booking_checkout_screen.dart';

class BookingScreen extends StatefulWidget {
  const BookingScreen({
    super.key,
    required this.api,
    required this.providerId,
    required this.providerName,
    this.initialServiceId,
    this.initialProviderType,
  });

  final PawCareApi api;
  final int providerId;
  final String providerName;
  final int? initialServiceId;
  final String? initialProviderType;

  @override
  State<BookingScreen> createState() => _BookingScreenState();
}

class _BookingScreenState extends State<BookingScreen> {
  int step = 0;
  late Future<_BookingData> _data;
  Map<String, dynamic>? service;
  Map<String, dynamic>? pet;

  late DateTime date;
  String _providerType = '';
  ProviderAcceptingStatus _acceptingStatus = ProviderAcceptingStatus.unknown;
  int _durationMinutes = 60;
  List<Map<String, dynamic>> _availableStaff = const [];
  int? _selectedStaffId;
  List<String> _slots = const [];
  String? _selectedSlotIso;

  bool _loadingAvailability = false;
  String? _availabilityError;
  String? _conflictBannerMessage;
  int _availReqNonce = 0;

  final note = TextEditingController();
  bool saving = false;

  @override
  void initState() {
    super.initState();
    date = VietnamTime.defaultBookingDate();
    _providerType = (widget.initialProviderType ?? '').trim().toUpperCase();
    _load();
  }

  void _load() => _data = _loadBookingData();

  Future<_BookingData> _loadBookingData() async {
    final results = await Future.wait<List<Map<String, dynamic>>>([
      widget.api.list('/services?providerId=${widget.providerId}'),
      widget.api.list('/pets'),
    ]);
    final services = results[0];
    final pets = results[1];
    if (services.isNotEmpty) {
      Map<String, dynamic>? initialSvc;
      if (widget.initialServiceId != null) {
        for (final s in services) {
          if ('${s['id']}' == '${widget.initialServiceId}') {
            initialSvc = s;
            break;
          }
        }
      }
      service ??= initialSvc ?? services.first;
      pet ??= pets.isNotEmpty ? pets.first : null;
      if (service != null) {
        unawaited(_fetchAvailability());
      }
    }
    return _BookingData(services: services, pets: pets);
  }

  void _retry() {
    setState(() {
      service = null;
      _selectedSlotIso = null;
      _load();
    });
  }

  bool get _isShop => _providerType == 'SHOP';

  Map<String, dynamic>? get _selectedStaffRow {
    if (_selectedStaffId == null) return null;
    for (final s in _availableStaff) {
      if ('${s['id']}' == '$_selectedStaffId') return s;
    }
    return null;
  }

  Future<void> _fetchAvailability({int? overrideStaffId, bool clearSlot = true}) async {
    final svc = service;
    final serviceId = int.tryParse('${svc?['id'] ?? ''}') ?? 0;
    if (serviceId <= 0) return;

    final nonce = ++_availReqNonce;
    final targetStaffId = overrideStaffId ?? _selectedStaffId;
    if (mounted) {
      setState(() {
        _loadingAvailability = true;
        _availabilityError = null;
        if (clearSlot) {
          _selectedSlotIso = null;
        }
      });
    }

    try {
      final ymd = VietnamTime.formatYmd(date);
      // Only send staffId when provider is not known to be INDIVIDUAL
      final sendStaff = _providerType == 'INDIVIDUAL' ? null : targetStaffId;
      final res = await widget.api.bookingAvailability(
        providerId: widget.providerId,
        serviceId: serviceId,
        date: ymd,
        staffId: sendStaff,
      );
      if (!mounted || nonce != _availReqNonce) return;

      final meta = ProviderAvailabilityMeta.fromMap(res);
      final nextType =
          meta.providerType.isNotEmpty ? meta.providerType : _providerType;
      final duration = int.tryParse(
              '${res['durationMinutes'] ?? svc?['duration_minutes'] ?? 60}') ??
          60;
      final rawStaff = res['availableStaff'];
      final staffRows = rawStaff is List
          ? rawStaff
              .whereType<Map>()
              .map((m) => Map<String, dynamic>.from(m))
              .toList()
          : <Map<String, dynamic>>[];
      final rawSlots = res['slots'];
      final slotList = rawSlots is List
          ? rawSlots.map((e) => '$e'.trim()).where((s) => s.isNotEmpty).toList()
          : <String>[];

      int? validStaffId = targetStaffId;
      if (nextType == 'INDIVIDUAL') {
        validStaffId = null;
      } else if (validStaffId != null &&
          !staffRows.any((m) => '${m['id']}' == '$validStaffId')) {
        validStaffId = null;
      }

      // If SHOP and staff disappeared after reload, slots returned with old staffId are invalid
      final effectiveSlots =
          (nextType == 'SHOP' && validStaffId == null) ? <String>[] : slotList;

      String? nextSelectedSlot = _selectedSlotIso;
      if (nextSelectedSlot != null &&
          !effectiveSlots.contains(nextSelectedSlot)) {
        nextSelectedSlot = null;
      }

      setState(() {
        _providerType = nextType;
        _acceptingStatus = meta.acceptingStatus;
        _durationMinutes = duration;
        _availableStaff = staffRows;
        _selectedStaffId = validStaffId;
        _slots = effectiveSlots;
        _selectedSlotIso = nextSelectedSlot;
        _loadingAvailability = false;
      });
    } catch (err) {
      if (!mounted || nonce != _availReqNonce) return;
      setState(() {
        _loadingAvailability = false;
        _slots = const [];
        _selectedSlotIso = null;
        _availabilityError = ApiMessages.friendly(
          err,
          fallback: 'Không thể tải danh sách giờ trống. Vui lòng thử lại.',
        );
      });
    }
  }

  void _onSelectService(Map<String, dynamic> item) {
    if ('${service?['id']}' == '${item['id']}') return;
    setState(() {
      service = item;
      _selectedSlotIso = null;
      _conflictBannerMessage = null;
    });
    unawaited(_fetchAvailability(clearSlot: true));
  }

  void _onSelectStaff(int staffId) {
    if (_selectedStaffId == staffId) return;
    setState(() {
      _selectedStaffId = staffId;
      _selectedSlotIso = null;
      _conflictBannerMessage = null;
    });
    unawaited(_fetchAvailability(overrideStaffId: staffId, clearSlot: true));
  }

  Future<void> _pickDate() async {
    final vnToday = VietnamTime.now();
    final firstDay = DateTime(vnToday.year, vnToday.month, vnToday.day);
    final initialDay = date.isBefore(firstDay) ? firstDay : date;
    final selected = await showDatePicker(
      context: context,
      firstDate: firstDay,
      lastDate: firstDay.add(const Duration(days: 180)),
      initialDate: initialDay,
    );
    if (selected != null &&
        VietnamTime.formatYmd(selected) != VietnamTime.formatYmd(date)) {
      setState(() {
        date = selected;
        _selectedSlotIso = null;
        _conflictBannerMessage = null;
      });
      unawaited(_fetchAvailability(clearSlot: true));
    }
  }

  bool get _canProceedCurrentStep {
    if (saving) return false;
    if (step == 0) {
      return service != null && pet != null;
    }
    if (step == 1) {
      if (_loadingAvailability || _availabilityError != null) return false;
      if (_acceptingStatus != ProviderAcceptingStatus.accepting) return false;
      if (_isShop && _selectedStaffId == null) return false;
      return _selectedSlotIso != null && _slots.contains(_selectedSlotIso);
    }
    return _acceptingStatus == ProviderAcceptingStatus.accepting &&
        (!_isShop || _selectedStaffId != null) &&
        _selectedSlotIso != null;
  }

  @override
  void dispose() {
    note.dispose();
    super.dispose();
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
          'Tạo booking',
          style: TextStyle(
            fontWeight: FontWeight.w800,
            fontSize: 18,
            letterSpacing: -0.3,
            color: onSurface,
          ),
        ),
      ),
      body: LiquidAmbientBackground(
        child: FutureBuilder<_BookingData>(
          future: _data,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const _BookingMessage(
                icon: Icons.calendar_month_outlined,
                title: 'Đang chuẩn bị lịch hẹn',
                message: 'Đang tải dịch vụ và hồ sơ thú cưng của bạn…',
                loading: true,
              );
            }
            if (snapshot.hasError) {
              return _BookingMessage(
                icon: Icons.cloud_off_outlined,
                title: 'Chưa thể tải biểu mẫu đặt lịch',
                message: ApiMessages.friendly(snapshot.error),
                actionLabel: 'Thử lại',
                onAction: _retry,
              );
            }
            final data = snapshot.data;
            if (data == null) {
              return _BookingMessage(
                icon: Icons.error_outline,
                title: 'Không có dữ liệu booking',
                message: 'Hãy thử tải lại biểu mẫu đặt lịch.',
                actionLabel: 'Tải lại',
                onAction: _retry,
              );
            }
            final services = data.services;
            final pets = data.pets;
            if (services.isEmpty || pets.isEmpty) {
              return _BookingMessage(
                icon: services.isEmpty
                    ? Icons.storefront_outlined
                    : Icons.pets_outlined,
                title: services.isEmpty
                    ? 'Provider chưa có dịch vụ khả dụng'
                    : 'Bạn chưa có thú cưng',
                message: services.isEmpty
                    ? 'Hãy thử một Provider khác hoặc quay lại sau.'
                    : 'Thêm hồ sơ thú cưng trước khi tạo booking.',
                actionLabel:
                    services.isEmpty ? 'Tải lại' : 'Quản lý thú cưng',
                onAction: services.isEmpty
                    ? _retry
                    : () async {
                        await Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => PetsScreen(api: widget.api),
                          ),
                        );
                        if (mounted) _retry();
                      },
              );
            }
            service ??= services.first;
            pet ??= pets.first;
            final pages = [
              _chooseService(services, pets, isDark, onSurface),
              _chooseTime(isDark, onSurface),
              _confirm(isDark, onSurface),
            ];
            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: LinearProgressIndicator(
                        value: (step + 1) / 3,
                        minHeight: 6,
                        backgroundColor: AppColors.teal.withValues(alpha: .15),
                        valueColor:
                            const AlwaysStoppedAnimation<Color>(AppColors.teal),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      [
                        'Chọn dịch vụ',
                        _isShop
                            ? 'Chọn nhân viên & giờ trống'
                            : 'Chọn ngày & giờ trống',
                        'Xác nhận & thanh toán',
                      ][step],
                      style: TextStyle(
                        fontSize: 21,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.4,
                        color: onSurface,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        Icon(
                          _providerType == 'INDIVIDUAL'
                              ? Icons.person_pin_rounded
                              : Icons.storefront_rounded,
                          size: 15,
                          color: AppColors.teal,
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            '${widget.providerName}${_providerType == 'INDIVIDUAL' ? ' · Cá nhân' : _providerType == 'SHOP' ? ' · Cơ sở' : ''}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: isDark
                                  ? const Color(0xFF94A3B8)
                                  : const Color(0xFF64748B),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Expanded(child: pages[step]),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        if (step > 0) ...[
                          OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(100, 48),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(16),
                              ),
                            ),
                            onPressed: () => setState(() => step--),
                            child: const Text('Quay lại'),
                          ),
                          const SizedBox(width: 12),
                        ],
                        Expanded(
                          child: FilledButton(
                            key: const ValueKey('booking-primary-continue-btn'),
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(120, 48),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(16),
                              ),
                            ),
                            onPressed: !_canProceedCurrentStep
                                ? null
                                : () {
                                    if (step < 2) {
                                      setState(() => step++);
                                      if (step == 1 &&
                                          !_loadingAvailability &&
                                          _acceptingStatus ==
                                              ProviderAcceptingStatus.unknown) {
                                        unawaited(_fetchAvailability());
                                      }
                                    } else {
                                      _submit();
                                    }
                                  },
                            child: Text(
                              saving
                                  ? 'Đang mở thanh toán...'
                                  : step == 2
                                      ? 'Đi đến thanh toán'
                                      : 'Tiếp tục',
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  // ── Step 1: Chọn dịch vụ & Thú cưng ──
  Widget _chooseService(
    List<Map<String, dynamic>> services,
    List<Map<String, dynamic>> pets,
    bool isDark,
    Color onSurface,
  ) =>
      ListView(
        children: [
          const SectionTitle('Dịch vụ'),
          ...services.map((item) {
            final isSelected = '${service?['id']}' == '${item['id']}';
            return Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: LiquidGlassCard(
                radius: 18,
                padding: const EdgeInsets.all(14),
                borderWidth: isSelected ? 2 : 1.2,
                gradient: isSelected
                    ? LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                          AppColors.teal
                              .withValues(alpha: isDark ? .28 : .14),
                          AppColors.cyan
                              .withValues(alpha: isDark ? .14 : .06),
                        ],
                      )
                    : null,
                onTap: () => _onSelectService(item),
                child: Row(
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: isSelected
                            ? AppColors.teal.withValues(alpha: .22)
                            : AppColors.teal.withValues(alpha: .12),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(
                        Icons.pets_rounded,
                        color: AppColors.teal,
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${item['name']}',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                              color: onSurface,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${item['duration_minutes']} phút · ${AppFormatters.money(item['price'])}',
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
                        color:
                            isSelected ? AppColors.teal : Colors.transparent,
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
          }),
          const SizedBox(height: 6),
          const SectionTitle('Thú cưng'),
          ...pets.map((item) {
            final isSelected = '${pet?['id']}' == '${item['id']}';
            final species = (item['species'] ?? '').toString().toLowerCase();
            final emoji =
                species.contains('mèo') || species.contains('cat') ? '🐱' : '🐶';

            return Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: LiquidGlassCard(
                radius: 18,
                padding: const EdgeInsets.all(14),
                borderWidth: isSelected ? 2 : 1.2,
                gradient: isSelected
                    ? LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                          AppColors.teal
                              .withValues(alpha: isDark ? .28 : .14),
                          AppColors.cyan
                              .withValues(alpha: isDark ? .14 : .06),
                        ],
                      )
                    : null,
                onTap: () => setState(() => pet = item),
                child: Row(
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: isSelected
                            ? AppColors.teal.withValues(alpha: .22)
                            : AppColors.teal.withValues(alpha: .12),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Center(
                        child:
                            Text(emoji, style: const TextStyle(fontSize: 22)),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${item['name']}',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                              color: onSurface,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            [item['species'], item['breed']]
                                .where((v) =>
                                    v != null && v.toString().trim().isNotEmpty)
                                .join(' · '),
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
                        color:
                            isSelected ? AppColors.teal : Colors.transparent,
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
          }),
        ],
      );

  // ── Step 2: Chọn ngày, nhân viên (với SHOP) & giờ trống thực tế ──
  Widget _chooseTime(bool isDark, Color onSurface) {
    return ListView(
      children: [
        if (_conflictBannerMessage != null) ...[
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(13),
            decoration: BoxDecoration(
              color: const Color(0xFFF59E0B)
                  .withValues(alpha: isDark ? 0.18 : 0.12),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: const Color(0xFFF59E0B).withValues(alpha: 0.35),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(
                  Icons.info_outline_rounded,
                  color: Color(0xFFD97706),
                  size: 20,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _conflictBannerMessage!,
                    style: TextStyle(
                      fontSize: 12.8,
                      height: 1.4,
                      fontWeight: FontWeight.w600,
                      color: isDark
                          ? const Color(0xFFFDE68A)
                          : const Color(0xFF92400E),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],

        const SectionTitle('Ngày hẹn (Giờ Việt Nam)'),
        LiquidGlassCard(
          radius: 18,
          padding: const EdgeInsets.all(16),
          onTap: _pickDate,
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: AppColors.teal.withValues(alpha: .12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(
                  Icons.calendar_today_rounded,
                  color: AppColors.teal,
                  size: 20,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      VietnamTime.weekdayVi(date),
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.teal,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      VietnamTime.formatDmy(date),
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: onSurface,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.edit_calendar_rounded,
                color:
                    isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
                size: 20,
              ),
            ],
          ),
        ),

        if (_availabilityError != null) ...[
          const SizedBox(height: 14),
          _InlineAvailabilityBox(
            icon: Icons.cloud_off_outlined,
            color: AppColors.coral,
            title: 'Chưa tải được lịch trống',
            message: _availabilityError!,
            actionLabel: 'Thử lại',
            onAction: () => _fetchAvailability(clearSlot: false),
          ),
        ] else if (_acceptingStatus == ProviderAcceptingStatus.closed) ...[
          const SizedBox(height: 14),
          _InlineAvailabilityBox(
            icon: Icons.pause_circle_outline_rounded,
            color: const Color(0xFFD97706),
            title: 'Đối tác đang tạm đóng nhận lịch mới',
            message:
                '${widget.providerName} hiện đã tạm ngừng nhận booking mới. Vui lòng thử lại sau hoặc chọn đối tác khác.',
            actionLabel: 'Kiểm tra lại',
            onAction: () => _fetchAvailability(clearSlot: true),
          ),
        ] else ...[
          // ── Staff selector for SHOP providers ──
          if (_isShop) ...[
            SectionTitle(
              'Nhân viên phụ trách',
              action: _loadingAvailability ? null : 'Làm mới',
              onAction: () => _fetchAvailability(clearSlot: false),
            ),
            if (_loadingAvailability && _availableStaff.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 18),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_availableStaff.isEmpty)
              const _InlineAvailabilityBox(
                icon: Icons.people_outline_rounded,
                color: Color(0xFF64748B),
                title: 'Cơ sở chưa có nhân viên đang hoạt động',
                message:
                    'Hiện chưa có nhân viên khả dụng để nhận lịch tại cơ sở này.',
              )
            else ...[
              ..._availableStaff.map((member) {
                final staffId = int.tryParse('${member['id']}') ?? 0;
                final isSelected = _selectedStaffId == staffId;
                final fullName =
                    '${member['full_name'] ?? member['fullName'] ?? 'Nhân viên'}'
                        .trim();
                final skills = '${member['skills'] ?? ''}'.trim();

                return Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: LiquidGlassCard(
                    key: ValueKey('booking-staff-$staffId'),
                    radius: 18,
                    padding: const EdgeInsets.all(14),
                    borderWidth: isSelected ? 2 : 1.2,
                    gradient: isSelected
                        ? LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              AppColors.teal
                                  .withValues(alpha: isDark ? .28 : .14),
                              AppColors.cyan
                                  .withValues(alpha: isDark ? .14 : .06),
                            ],
                          )
                        : null,
                    onTap: staffId > 0 ? () => _onSelectStaff(staffId) : null,
                    child: Row(
                      children: [
                        Container(
                          width: 42,
                          height: 42,
                          decoration: BoxDecoration(
                            color: AppColors.teal.withValues(alpha: .14),
                            shape: BoxShape.circle,
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            fullName.isNotEmpty
                                ? fullName.substring(0, 1).toUpperCase()
                                : 'N',
                            style: const TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 16,
                              color: AppColors.teal,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                fullName,
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w800,
                                  color: onSurface,
                                ),
                              ),
                              if (skills.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(
                                  'Giới thiệu: $skills',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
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
                        Container(
                          width: 22,
                          height: 22,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: isSelected
                                ? AppColors.teal
                                : Colors.transparent,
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
              }),
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  'Mô tả kỹ năng mang tính tham khảo khi bạn chọn người phụ trách.',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: isDark
                        ? const Color(0xFF94A3B8)
                        : const Color(0xFF64748B),
                  ),
                ),
              ),
            ],
          ],

          // ── Dynamic Available Slots ──
          SectionTitle(
            'Khung giờ còn trống (${_durationMinutes}p)',
            action: (_loadingAvailability || (_isShop && _selectedStaffId == null))
                ? null
                : 'Tải lại giờ',
            onAction: () => _fetchAvailability(clearSlot: false),
          ),
          if (_isShop && _availableStaff.isNotEmpty && _selectedStaffId == null)
            const _InlineAvailabilityBox(
              icon: Icons.touch_app_outlined,
              color: AppColors.teal,
              title: 'Chọn nhân viên để xem giờ trống',
              message:
                  'Vui lòng chọn một nhân viên phụ trách ở trên để hệ thống hiển thị các khung giờ rảnh thực tế của người đó.',
            )
          else if (_loadingAvailability)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 22),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (!_isShop || _availableStaff.isNotEmpty)
            if (_slots.isEmpty)
              _InlineAvailabilityBox(
                icon: Icons.event_busy_rounded,
                color: const Color(0xFF64748B),
                title: 'Không còn khung giờ trống trong ngày này',
                message: _isShop
                    ? 'Nhân viên đã chọn chưa có lịch làm việc trong ${VietnamTime.weekdayVi(date)} hoặc toàn bộ giờ phù hợp đã được đặt / đã qua thời điểm hiện tại.'
                    : 'Đối tác chưa mở ca làm việc trong ${VietnamTime.weekdayVi(date)} hoặc các khung giờ phù hợp đã kín chỗ / đã qua giờ hiện tại.',
                actionLabel: 'Chọn ngày khác',
                onAction: _pickDate,
              )
            else
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: _slots.map((slotIso) {
                  final isSelected = _selectedSlotIso == slotIso;
                  final label = VietnamTime.formatSlotTime(slotIso);
                  return InkWell(
                    key: ValueKey('booking-slot-$label'),
                    onTap: () => setState(() => _selectedSlotIso = slotIso),
                    borderRadius: BorderRadius.circular(14),
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 44),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: isSelected
                            ? AppColors.teal
                            : (isDark
                                ? AppColors.darkSurface
                                : Colors.white.withValues(alpha: .88)),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: isSelected
                              ? AppColors.teal
                              : (isDark
                                  ? const Color(0xFF334155)
                                  : const Color(0xFFE2E8F0)),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (isSelected) ...[
                            const Icon(
                              Icons.check_rounded,
                              size: 15,
                              color: Colors.white,
                            ),
                            const SizedBox(width: 5),
                          ],
                          Text(
                            label,
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 13.5,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                              color: isSelected
                                  ? Colors.white
                                  : (isDark
                                      ? const Color(0xFFCBD5E1)
                                      : const Color(0xFF334155)),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                }).toList(),
              ),
        ],

        const SizedBox(height: 16),
        const SectionTitle('Ghi chú đặc biệt'),
        TextField(
          controller: note,
          maxLines: 3,
          decoration: const InputDecoration(
            hintText:
                'Nhập ghi chú cho Provider (ví dụ: Bé sợ tắm, bé vừa tiêm vaccine…)',
            alignLabelWithHint: true,
          ),
        ),
      ],
    );
  }

  // ── Step 3: Xác nhận tóm tắt ──
  Widget _confirm(bool isDark, Color onSurface) {
    final staffRow = _selectedStaffRow;
    final staffName = staffRow != null
        ? '${staffRow['full_name'] ?? staffRow['fullName'] ?? ''}'.trim()
        : '';
    final slotRange = _selectedSlotIso != null
        ? VietnamTime.formatSlotRange(_selectedSlotIso!, _durationMinutes)
        : '—';

    return ListView(
      children: [
        LiquidGlassCard(
          radius: 22,
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _SummaryRow(
                icon: Icons.pets_rounded,
                iconColor: AppColors.teal,
                label: 'Thú cưng',
                value: '${pet?['name']} · ${pet?['species']}',
              ),
              const Divider(height: 24),
              _SummaryRow(
                icon: Icons.content_cut_rounded,
                iconColor: const Color(0xFF0284C7),
                label: 'Dịch vụ',
                value: '${service?['name']} ($_durationMinutes phút)',
              ),
              if (_isShop && staffName.isNotEmpty) ...[
                const Divider(height: 24),
                _SummaryRow(
                  icon: Icons.person_outline_rounded,
                  iconColor: const Color(0xFF0D9488),
                  label: 'Nhân viên phụ trách',
                  value: staffName,
                ),
              ],
              const Divider(height: 24),
              _SummaryRow(
                icon: Icons.calendar_today_rounded,
                iconColor: const Color(0xFF8B5CF6),
                label: 'Thời gian hẹn (Asia/Ho_Chi_Minh)',
                value:
                    '${VietnamTime.weekdayVi(date)}, ${VietnamTime.formatDmy(date)} · $slotRange',
              ),
              if (note.text.trim().isNotEmpty) ...[
                const Divider(height: 24),
                _SummaryRow(
                  icon: Icons.notes_rounded,
                  iconColor: const Color(0xFFF59E0B),
                  label: 'Ghi chú',
                  value: note.text.trim(),
                ),
              ],
              const Divider(height: 24),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.teal.withValues(alpha: .10),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: AppColors.teal.withValues(alpha: .22),
                  ),
                ),
                child: const Row(
                  children: [
                    Icon(Icons.shield_outlined,
                        size: 20, color: AppColors.teal),
                    SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Chỗ chỉ chính thức được giữ khi máy chủ xác nhận ở bước thanh toán. Với chuyển khoản VietQR, đơn được giữ chỗ trong 15 phút.',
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
              const SizedBox(height: 16),
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 4,
                children: [
                  Text(
                    'Tổng dự kiến',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: onSurface,
                    ),
                  ),
                  Text(
                    AppFormatters.money(service?['price']),
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w900,
                      color: AppColors.teal,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _submit() async {
    if (_selectedSlotIso == null || service == null || pet == null) return;
    if (_isShop && _selectedStaffId == null) return;

    setState(() => saving = true);
    try {
      final staffRow = _selectedStaffRow;
      final staffName = staffRow != null
          ? '${staffRow['full_name'] ?? staffRow['fullName'] ?? ''}'.trim()
          : null;

      final outcome = await Navigator.of(context).push<BookingCheckoutOutcome>(
        MaterialPageRoute(
          builder: (_) => BookingCheckoutScreen(
            api: widget.api,
            booking: {
              'petId': pet!['id'],
              'providerId': widget.providerId,
              'serviceId': service!['id'],
              if (_isShop && _selectedStaffId != null)
                'staffId': _selectedStaffId,
              if (_isShop && staffName != null && staffName.isNotEmpty)
                'staffName': staffName,
              'bookingStart': _selectedSlotIso,
              'customerNote': note.text.trim(),
              'amount': service!['price'],
              'providerName': widget.providerName,
              'serviceName': service!['name'],
            },
          ),
        ),
      );
      if (!mounted || outcome == null) return;

      if (outcome.isCompleted) {
        Navigator.pop(context, true);
        return;
      }

      if (outcome.action == BookingCheckoutAction.rechooseSlot) {
        setState(() {
          step = 1;
          _selectedSlotIso = null;
          _conflictBannerMessage = outcome.message ??
              'Khung giờ vừa chọn không còn khả dụng. Vui lòng chọn khung giờ trống mới.';
        });
        await _fetchAvailability(clearSlot: true);
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ApiMessages.friendly(error))),
        );
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }
}

class _InlineAvailabilityBox extends StatelessWidget {
  const _InlineAvailabilityBox({
    required this.icon,
    required this.color,
    required this.title,
    required this.message,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return LiquidGlassCard(
      radius: 18,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(icon, color: color, size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 14.5,
                    color: onSurface,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            message,
            style: TextStyle(
              fontSize: 12.8,
              height: 1.4,
              color:
                  isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
            ),
          ),
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: onAction,
              icon: const Icon(Icons.refresh_rounded, size: 16),
              label: Text(actionLabel!),
            ),
          ],
        ],
      ),
    );
  }
}

class _SummaryRow extends StatelessWidget {
  const _SummaryRow({
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final Color iconColor;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: iconColor.withValues(alpha: .12),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(icon, color: iconColor, size: 20),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: isDark
                      ? const Color(0xFF94A3B8)
                      : const Color(0xFF64748B),
                ),
              ),
              const SizedBox(height: 2),
              Text(
                value,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: onSurface,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _BookingData {
  const _BookingData({required this.services, required this.pets});
  final List<Map<String, dynamic>> services;
  final List<Map<String, dynamic>> pets;
}

class _BookingMessage extends StatelessWidget {
  const _BookingMessage({
    required this.icon,
    required this.title,
    required this.message,
    this.actionLabel,
    this.onAction,
    this.loading = false,
  });

  final IconData icon;
  final String title;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: LiquidGlassCard(
          radius: 26,
          padding: const EdgeInsets.all(26),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: AppColors.teal.withValues(alpha: .12),
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, size: 32, color: AppColors.teal),
              ),
              const SizedBox(height: 16),
              Text(
                title,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  color: onSurface,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                message,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13.5,
                  height: 1.4,
                  color: isDark
                      ? const Color(0xFF94A3B8)
                      : const Color(0xFF64748B),
                ),
              ),
              if (loading) ...[
                const SizedBox(height: 18),
                const SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2.5),
                ),
              ],
              if (actionLabel != null && onAction != null) ...[
                const SizedBox(height: 18),
                FilledButton(
                  onPressed: onAction,
                  child: Text(actionLabel!),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
