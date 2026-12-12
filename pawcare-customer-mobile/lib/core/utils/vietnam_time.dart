import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Utilities for formatting and evaluating dates/times in `Asia/Ho_Chi_Minh`
/// (UTC+07:00, no DST) as mandated by the PawCare weekly booking contract.
class VietnamTime {
  const VietnamTime._();

  static const Duration offset = Duration(hours: 7);

  /// Current wall-clock time in `Asia/Ho_Chi_Minh` (represented with year..second fields).
  static DateTime now({DateTime? clockUtc}) {
    final utc = (clockUtc ?? DateTime.now()).toUtc();
    final vn = utc.add(offset);
    return DateTime(
      vn.year,
      vn.month,
      vn.day,
      vn.hour,
      vn.minute,
      vn.second,
      vn.millisecond,
    );
  }

  /// Default initial booking date in Ho Chi Minh City time.
  static DateTime defaultBookingDate({DateTime? clockUtc}) {
    final vn = now(clockUtc: clockUtc);
    final baseDay = DateTime(vn.year, vn.month, vn.day);
    return vn.hour >= 21 ? baseDay.add(const Duration(days: 1)) : baseDay;
  }

  static String formatYmd(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';

  static String formatDmy(DateTime date) =>
      '${date.day.toString().padLeft(2, '0')}/'
      '${date.month.toString().padLeft(2, '0')}/'
      '${date.year.toString().padLeft(4, '0')}';

  static String weekdayVi(DateTime date) => switch (date.weekday) {
        DateTime.monday => 'Thứ Hai',
        DateTime.tuesday => 'Thứ Ba',
        DateTime.wednesday => 'Thứ Tư',
        DateTime.thursday => 'Thứ Năm',
        DateTime.friday => 'Thứ Sáu',
        DateTime.saturday => 'Thứ Bảy',
        DateTime.sunday => 'Chủ Nhật',
        _ => '',
      };

  /// Parses an ISO local datetime string returned by the backend (in
  /// `Asia/Ho_Chi_Minh`) into an exact UTC [DateTime] instant.
  static DateTime? parseServerLocalToUtc(Object? raw) {
    if (raw == null) return null;
    final text = '$raw'.trim();
    if (text.isEmpty) return null;
    final normalized = text.replaceFirst(' ', 'T');

    // If the string carries an explicit Z or timezone offset, DateTime.parse handles it.
    if (RegExp(r'(Z|[+-]\d{2}:?\d{2})$', caseSensitive: false)
        .hasMatch(normalized)) {
      return DateTime.tryParse(normalized)?.toUtc();
    }

    final match = RegExp(
      r'^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2})(?:\.(\d+))?)?$',
    ).firstMatch(normalized);
    if (match == null) return null;

    final year = int.parse(match.group(1)!);
    final month = int.parse(match.group(2)!);
    final day = int.parse(match.group(3)!);
    final hour = int.parse(match.group(4)!);
    final minute = int.parse(match.group(5)!);
    final second = match.group(6) != null ? int.parse(match.group(6)!) : 0;
    final frac = match.group(7);
    final millis = frac == null
        ? 0
        : int.parse(frac.padRight(3, '0').substring(0, 3));

    return DateTime.utc(year, month, day, hour, minute, second, millis)
        .subtract(offset);
  }

  /// Formats a server `Asia/Ho_Chi_Minh` datetime string as `HH:mm:ss • DD/MM/YYYY`.
  static String formatServerDeadlineVi(Object? raw) {
    final utc = parseServerLocalToUtc(raw);
    if (utc == null) return '';
    final vn = utc.add(offset);
    final hh = vn.hour.toString().padLeft(2, '0');
    final mm = vn.minute.toString().padLeft(2, '0');
    final ss = vn.second.toString().padLeft(2, '0');
    final dd = vn.day.toString().padLeft(2, '0');
    final mo = vn.month.toString().padLeft(2, '0');
    return '$hh:$mm:$ss • $dd/$mo/${vn.year}';
  }

  /// Remaining hold duration until `paymentHoldExpiresAt`. Never negative.
  static Duration remainingHold(Object? paymentHoldExpiresAt,
      {DateTime? nowUtc}) {
    final expiresUtc = parseServerLocalToUtc(paymentHoldExpiresAt);
    if (expiresUtc == null) return Duration.zero;
    final diff = expiresUtc.difference((nowUtc ?? DateTime.now()).toUtc());
    return diff.isNegative ? Duration.zero : diff;
  }

  static bool isHoldExpired(Object? paymentHoldExpiresAt, {DateTime? nowUtc}) {
    final expiresUtc = parseServerLocalToUtc(paymentHoldExpiresAt);
    if (expiresUtc == null) return false;
    return !expiresUtc.isAfter((nowUtc ?? DateTime.now()).toUtc());
  }

  /// Formats a slot ISO local datetime (e.g. `2026-12-14T09:00`) as `09:00`.
  static String formatSlotTime(String slotIso) {
    final normalized = slotIso.trim().replaceFirst(' ', 'T');
    final tIndex = normalized.indexOf('T');
    if (tIndex >= 0 && normalized.length >= tIndex + 6) {
      return normalized.substring(tIndex + 1, tIndex + 6);
    }
    return normalized;
  }

  /// Formats a slot ISO local datetime and service duration as `09:00 – 10:00`.
  static String formatSlotRange(String slotIso, int durationMinutes) {
    final utc = parseServerLocalToUtc(slotIso);
    if (utc == null || durationMinutes <= 0) return formatSlotTime(slotIso);
    final startVn = utc.add(offset);
    final endVn = startVn.add(Duration(minutes: durationMinutes));
    String hm(DateTime d) =>
        '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
    return '${hm(startVn)} – ${hm(endVn)}';
  }
}

/// Persists non-sensitive VietQR deposit metadata (QR URL, payment code,
/// expiry timestamp) per bookingId so reopening the app or navigating to
/// BookingDetailScreen restores the active payment screen without creating a
/// duplicate booking. Live status is ALWAYS verified against the server API.
class PendingVietQrStore {
  const PendingVietQrStore._();

  static String _key(int bookingId) => 'pawcare_pending_vietqr_$bookingId';

  static Future<void> save(int bookingId, Map<String, dynamic> data) async {
    if (bookingId <= 0) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final clean = <String, dynamic>{
        'bookingId': bookingId,
        if (data['paymentDepositId'] != null)
          'paymentDepositId': data['paymentDepositId'],
        if (data['paymentCode'] != null)
          'paymentCode': '${data['paymentCode']}',
        if (data['qrUrl'] != null) 'qrUrl': '${data['qrUrl']}',
        if (data['amount'] != null) 'amount': data['amount'],
        if (data['paymentHoldExpiresAt'] != null)
          'paymentHoldExpiresAt': '${data['paymentHoldExpiresAt']}',
      };
      await prefs.setString(_key(bookingId), jsonEncode(clean));
    } catch (_) {}
  }

  static Future<Map<String, dynamic>?> load(int bookingId) async {
    if (bookingId <= 0) return null;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key(bookingId));
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      return decoded is Map ? Map<String, dynamic>.from(decoded) : null;
    } catch (_) {
      return null;
    }
  }

  static Future<void> remove(int bookingId) async {
    if (bookingId <= 0) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_key(bookingId));
    } catch (_) {}
  }
}
