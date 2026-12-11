# Lịch tuần và giữ chỗ: hợp đồng API (nhánh backend)

Migration `database/025_weekly_availability.sql` và `database/026_payment_bank_transfers.sql` cần sao lưu/kiểm tra trước khi áp dụng theo thứ tự. Migration 025 thêm bảng lịch tuần, `providers.accepting_bookings` và `bookings.payment_hold_expires_at`. Migration 026 lưu mã giao dịch ngân hàng để chống xử lý trùng và ghi nhận khoản chuyển bổ sung; dữ liệu mã giao dịch cũ được đưa vào bảng này với nhãn LEGACY. Không chuyển các ca có ngày trong `staff_schedules` thành ca lặp; Provider cần cấu hình lịch tuần. Booking cũ có hạn giữ chỗ NULL được giữ theo trạng thái cũ và không tự hết hạn 15 phút. Cần xử lý các đơn cũ có lịch trùng trước khi đưa tính năng vào sử dụng.

Toàn bộ ngày giờ là giờ địa phương `Asia/Ho_Chi_Minh`; database `DATETIME` phải chạy cùng múi giờ. Lịch hỗ trợ cùng ngày, không hỗ trợ ca qua nửa đêm. `weekday` ISO: 1 thứ Hai ... 7 Chủ nhật. Các khoảng là [bắt đầu, kết thúc), tối đa 23:59:59. API đề xuất giờ bắt đầu cách nhau 30 phút; thời lượng được lấy từ dịch vụ. Chỉ slot trọn trong một ca và không trùng booking đang giữ chỗ được trả về.

## Provider

- `GET /api/v1/provider/weekly-availability`: danh sách ca.
- `POST /api/v1/provider/weekly-availability`: `{"staffId":12,"weekday":1,"startTime":"09:00","endTime":"12:00","active":true}`. Cá nhân dùng `staffId: null`. Cho phép nhiều ca không chồng lấn.
- `PUT /api/v1/provider/weekly-availability/{id}`: cùng cấu trúc POST, thay thế ca.
- `DELETE /api/v1/provider/weekly-availability/{id}`: xóa ca; booking đã có không bị thay đổi.
- `PUT /api/v1/provider/accepting-bookings`: cá nhân gửi `{"accepting":false}` để tạm đóng. Đây là trạng thái riêng với duyệt và hoạt động.
- Các endpoint `/provider/staff` và `/provider/schedules` chỉ cho `SHOP`; ca theo ngày cũ được giữ lại, không dùng để tính giờ mới.

## Customer

- `GET /api/v1/providers/{id}/booking-availability?serviceId=7&date=2026-12-14&staffId=12`: trả `providerType`, `acceptingBookings`, `durationMinutes`, `timezone`, `availableStaff` (id, full_name, skills) và `slots` (ISO local datetime). Với SHOP phải chọn staffId để có slots; với INDIVIDUAL không truyền staffId. Danh sách không chứa điện thoại/email.
- `POST /api/v1/bookings`: giữ contract hiện có; SHOP phải có `staffId`, INDIVIDUAL không được gửi. Server khóa provider, kiểm tra lại ca và booking đang giữ chỗ trước khi tạo. Với VietQR, response có `paymentHoldExpiresAt` dạng ISO local; trạng thái `PENDING_PAYMENT` của đơn mới giữ chỗ 15 phút. `PENDING_APPROVAL`, `PENDING`, `CONFIRMED`, `CHECKED_IN`, `IN_SERVICE` tiếp tục giữ chỗ. Đơn cũ chờ thanh toán mà không có hạn vẫn giữ chỗ. Booking cũ chưa phân công nhân viên được coi là chiếm toàn bộ cơ sở trong khoảng giờ tương ứng để tránh trùng.
- `409 SLOT_TAKEN`, `409 OUTSIDE_WORKING_HOURS`, `409 PROVIDER_CLOSED`: frontend phải tải lại giờ. Yêu cầu sai nhân viên trả 400.
- Khi hạn chờ thanh toán qua, hệ thống không tính đơn giữ chỗ và job chuyển đơn sang `EXPIRED`. Webhook đến sau hạn hoặc sau khi hủy chuyển đúng số tiền nhận được vào ví khả dụng, ghi ledger và thông báo; không khôi phục booking. Khi tiền đến trước hạn, ví được ghi nạp và giữ escrow như luồng cũ.
- Khi một giao dịch ngân hàng **khác** dùng lại mã đã thanh toán, khoản bổ sung được ghi nhận theo mã giao dịch và cộng một lần vào ví khả dụng. Callback lặp lại không cộng thêm. Với dữ liệu cũ đã đánh dấu trả tiền nhưng không có mã giao dịch ngân hàng, API yêu cầu đối soát thủ công thay vì tự suy đoán.
- Schema hiện không liên kết nhân viên với dịch vụ cụ thể. Danh sách nhân viên công khai gồm nhân viên đang hoạt động của cơ sở; chưa thể khẳng định từng người đủ kỹ năng cho dịch vụ. `skills` chỉ là mô tả.

## Kiểm tra và vận hành

Chạy `mvn test` trong `public-api`. Hai integration test `WeeklyAvailabilityMysqlIT` và `LatePaymentMysqlIT` chỉ chạy khi `PAWCARE_WEEKLY_MYSQL_TEST=1`, dùng hai database fixture riêng được tạo trước, không dùng `pawcare`. Đã kiểm tra đồng thời đặt một nhân viên, thanh toán muộn/đúng hạn, webhook trùng, job hết hạn và webhook chờ khóa. Chưa kiểm tra đầy đủ thanh toán, hủy và đổi lịch đồng thời qua HTTP, hay chuyển khoản SePay thực. Các thay đổi ở nhánh mobile/provider cần cập nhật sang API trên; mobile hiện tại chưa gửi nhân viên và dùng khung giờ cố định, do đó không tương thích với việc bật validation mới.

Kết quả ngày 12/12/2026: 78 kiểm tra đơn vị và 5 kiểm tra tích hợp dùng MySQL fixture thành công; migration được áp dụng vào một bản sao chỉ gồm cấu trúc của `pawcare`. Đã khởi động API trên cổng thử, xác minh Provider cá nhân bị chặn API nhân viên, thêm ca và chặn ca chồng, bật nhận khách; đồng thời gửi hai booking HTTP cùng giờ bằng ví: một thành công, một trả `SLOT_TAKEN`, ví có đúng một bút toán giữ escrow. Các database thử `pawcare_booking_verify_20261212` và `pawcare_weekly_schema_verify_20261212` chứa fixture giả; chưa xóa để bảo lưu kết quả.

Kiểm tra bổ sung: hai booking đồng thời đổi sang cùng một giờ chỉ có một yêu cầu thành công; hủy cùng lúc đổi lịch kết thúc với đơn hủy và escrow được hoàn một lần; hủy cùng webhook trả tiền về ví khi hủy thắng. Khoản chuyển khác dùng lại mã được kiểm tra bằng hai callback đồng thời, chỉ một lần cộng ví. Các kiểm tra HTTP và giao dịch trên chỉ chạy với fixture trong bản sao cấu trúc; chưa kiểm tra SePay thật.

Quay lui ứng dụng về bản cũ chỉ sau khi rà soát các booking và chuyển khoản đang chờ. Để bảo toàn dữ liệu, không tự động xóa bảng/cột mới: xuất bản sao lưu, dừng ghi, đối soát tiền đến muộn và lịch đã tạo trước khi thực hiện thay đổi schema thủ công.
