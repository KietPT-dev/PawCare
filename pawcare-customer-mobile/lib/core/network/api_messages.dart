import 'pawcare_api.dart';

class ApiMessages {
  const ApiMessages._();

  static String? bookingConflictCode(Object? error) {
    if (error is! PawCareApiException) return null;
    final explicit = (error.code ?? '').trim().toUpperCase();
    if ({
      'SLOT_TAKEN',
      'OUTSIDE_WORKING_HOURS',
      'PROVIDER_CLOSED',
    }.contains(explicit)) {
      return explicit;
    }
    final lower = error.message.toLowerCase();
    if (lower.contains('already been booked') ||
        lower.contains('overlapping booking')) {
      return 'SLOT_TAKEN';
    }
    if (lower.contains('outside working hours')) {
      return 'OUTSIDE_WORKING_HOURS';
    }
    if (lower.contains('not accepting bookings')) {
      return 'PROVIDER_CLOSED';
    }
    return null;
  }

  static String friendly(
    Object? error, {
    String fallback = 'Không thể hoàn tất yêu cầu. Vui lòng thử lại.',
  }) {
    if (error is PawCareApiException) {
      if (error.statusCode == 401) {
        return 'Phiên đăng nhập đã hết hạn. Vui lòng đăng nhập lại.';
      }
      if (error.statusCode == 403) {
        return 'Bạn không có quyền thực hiện thao tác này.';
      }
      final conflict = bookingConflictCode(error);
      if (conflict == 'SLOT_TAKEN') {
        return 'Khung giờ bạn chọn vừa được khách khác đặt trước. Hệ thống đã tải lại giờ trống mới — vui lòng chọn giờ khác.';
      }
      if (conflict == 'OUTSIDE_WORKING_HOURS') {
        return 'Khung giờ này nằm ngoài lịch làm việc hiện tại của đối tác. Vui lòng chọn lại từ danh sách giờ trống mới.';
      }
      if (conflict == 'PROVIDER_CLOSED') {
        return 'Đối tác hiện đã tạm đóng nhận đặt lịch mới.';
      }
      final lower = error.message.toLowerCase();
      if (lower.contains('insufficient pawcare wallet balance')) {
        return 'Số dư khả dụng trong Ví PawCare không đủ để thanh toán đơn này.';
      }
      if (lower.contains('please select a staff member')) {
        return 'Vui lòng chọn nhân viên phụ trách trước khi đặt lịch tại cơ sở.';
      }
      if (lower.contains('staff member is not available')) {
        return 'Nhân viên đã chọn hiện không còn hoạt động tại cơ sở. Vui lòng chọn nhân viên khác.';
      }
      if (lower.contains('booking time must be in the future')) {
        return 'Thời gian đặt lịch phải ở trong tương lai. Vui lòng chọn khung giờ khác.';
      }
      if (lower.contains('booking must fit within one working day')) {
        return 'Thời lượng dịch vụ vượt quá cuối ngày làm việc. Vui lòng chọn khung giờ sớm hơn.';
      }
      if (lower.contains('this booking can no longer be rescheduled')) {
        return 'Lịch hẹn này hiện không còn ở trạng thái cho phép đổi giờ.';
      }
      return error.message.isEmpty ? fallback : error.message;
    }
    return fallback;
  }
}
