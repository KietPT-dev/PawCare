# Khảo sát lịch định kỳ và chống đặt trùng

Nhánh: `codex/weekly-booking`, tạo từ `master` tại `16b0581`. Đây là khảo sát, chưa phải triển khai.

## Các điểm cần xử lý

- `providers.provider_type` có hai giá trị `INDIVIDUAL` và `SHOP`. `staff_schedules` lưu từng khoảng ngày giờ cụ thể; không có thông tin nào cho phép suy ra chắc chắn các ca cũ có lặp lại hằng tuần.
- `POST /api/v1/bookings` kiểm tra chồng lấn khi có `staffId`, nhưng không kiểm tra ca làm và không tính trạng thái `PENDING_PAYMENT` hoặc `PENDING_APPROVAL`. `staffId` hiện không bắt buộc.
- API `/api/v1/availability/providers/{id}` dùng ca theo ngày và trả cả số điện thoại, email nhân viên. Cần thiết kế lại đầu ra công khai để tránh lộ thông tin và đồng bộ điều kiện khả dụng với điều kiện tạo booking.
- Luồng ví giữ escrow ngay trong transaction tạo booking, rồi chuyển booking sang `PENDING_APPROVAL`. Luồng VietQR tạo deposit `CREATED`, booking ở `PENDING_PAYMENT` đến khi webhook đến.
- Chưa tìm thấy cơ chế hết hạn cho booking `PENDING_PAYMENT`. Job hiện tại xử lý `PENDING_APPROVAL` quá giờ bắt đầu. Không được chỉ bỏ qua booking chờ thanh toán quá thời hạn trong truy vấn chỗ trống: webhook đến muộn hiện vẫn chấp nhận booking còn `PENDING_PAYMENT`, có thể tạo hai đơn đã trả tiền cùng giờ.
- Luồng đổi lịch hiện không dùng transaction/khóa tài nguyên và kiểm tra trùng chưa bao gồm đủ trạng thái. Cần đồng bộ thứ tự khóa giữa đặt lịch, đổi lịch, thay đổi ca và xử lý webhook để tránh race condition và deadlock.
- `wallets.owner_type/owner_id` và booking thanh toán là dữ liệu tài chính hiện có; không thay đổi, seed hoặc reset database trong quá trình khảo sát này.

## Hướng thiết kế cần hoàn thiện

1. Migration bổ sung lịch tuần riêng, trạng thái nhận khách độc lập, và thời điểm hết hạn giữ chỗ; giữ nguyên ca cũ và không tự chuyển đổi.
2. Khóa theo tài nguyên nhận lịch trong transaction; kiểm tra ca, provider và khoảng giao nhau sau khi khóa. Đồng bộ khóa khi đổi lịch và cập nhật ca.
3. Hết hạn đơn chờ thanh toán phải phối hợp với webhook, bao gồm xử lý chuyển tiền đến muộn và ghi nhận/đối soát tiền thực tế trước khi giải phóng chỗ.
4. API khả dụng và tạo booking dùng chung quy tắc, không trả thông tin liên hệ nhân viên cho client công khai.
5. Kiểm tra đồng thời trên MySQL thật, không chỉ kiểm tra bằng mock; kiểm tra toàn vẹn ví và sổ cái ở các tình huống thanh toán và hết hạn.

## Quyết định sau khi trao đổi

- Người đặt trước được giữ chỗ 15 phút tính từ lúc tạo booking; người đến sau phải chọn giờ khác. Nếu thanh toán trong hạn, đơn chờ Provider duyệt.
- Sau hạn giữ chỗ, khoản VietQR nhận được vẫn phải được ghi nhận chính xác một lần vào ví khả dụng của khách, gửi thông báo và không tự giữ escrow hay xác nhận đơn đã mất chỗ. Hủy/từ chối sau khi giữ escrow trả tiền về ví theo luồng hiện có.
- Không thể áp dụng chỉ bằng một điều kiện thời gian trong truy vấn. Cần thống nhất thứ tự khóa booking, deposit và tài nguyên lịch ở mọi luồng, xử lý webhook lặp, và đối chiếu giao dịch chuyển đến muộn để không mất tiền hoặc ghi hai lần.
- Phác thảo cấu trúc nằm tại `docs/design/025_weekly_availability.sql.draft`, chưa sẵn sàng áp dụng. Mặc định ca cũ được giữ nguyên; không giả định lặp lại. Cần quyết định cách xử lý từng booking cũ không có thời hạn giữ chỗ trước khi hoàn thiện migration.

Chưa có migration sẵn sàng chạy, API mới, kiểm tra thực thi hoặc hợp đồng bàn giao frontend. Không coi chức năng chống trùng đã hoàn thành.
