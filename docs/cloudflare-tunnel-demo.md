# PawCare demo qua Cloudflare Tunnel

Tunnel `PawCare` đã được kết nối trên Mac; chỉ tạo public routes sau khi cấu hình và kiểm tra local. Không public Bonita hoặc MySQL. Mac phải bật, có Internet, không ngủ và chạy API, gateway và cloudflared trong suốt phiên demo. Dùng dữ liệu thử nghiệm; thiết lập này không phải cấu hình production hay bảo đảm sẵn sàng 24/7.

## Sơ đồ

- `provider.pawcare.click` → cloudflared → `http://127.0.0.1:8088` → bản build Provider Web.
- `api.pawcare.click` → cloudflared → `http://127.0.0.1:8089` → gateway lọc → API `http://127.0.0.1:8081`.
- Bonita, AI worker và callback nội bộ tiếp tục kết nối trực tiếp tới API local trên 8081, không đi qua public gateway. Database MySQL chỉ local.

Gateway web phục vụ các file tĩnh trong `pawcare-provider-web/dist`, fallback cho SPA và không chạy Vite dev server. API gateway chỉ chấp nhận `/api/v1`, chặn `/api/v1/internal` và `/api/v1/admin`, từ chối đường dẫn mã hóa bất thường, tối đa 10 MiB cho một request. Tệp ảnh tối đa của API là 5 MiB; ba tệp bằng chứng tổng tối đa 6 MiB trước khi mã hóa base64. Gateway không thay thế đăng nhập, phân quyền, TLS hay giới hạn ở backend; webhook `/api/v1/payments/webhook` vẫn công khai và yêu cầu token. Không tạo route trực tiếp tới 8081, 62666 hay 3306 vì sẽ bỏ qua lớp lọc.

## Chuẩn bị local

- Áp dụng các migration chưa áp dụng theo thứ tự, sao lưu database và thư mục `public-api/data/provider-covers` trước. Không áp dụng lại migration cũ bừa bãi.
- Cấu hình biến trong `.env.local` không được commit. Các tên có thể cần: `PAWCARE_DB_URL`, `PAWCARE_DB_USERNAME`, `PAWCARE_DB_PASSWORD`, `PAWCARE_JWT_SECRET`, `PAWCARE_WALLET_WEBHOOK_TOKEN`, `PAWCARE_VIETQR_BANK_CODE`, `PAWCARE_VIETQR_ACCOUNT_NO`, `PAWCARE_VIETQR_ACCOUNT_NAME`, `PAWCARE_MAIL_PROVIDER`, `PAWCARE_RESEND_API_KEY`, `PAWCARE_MAIL_FROM`, `PAWCARE_MAIL_REPLY_TO`, `PAWCARE_APP_DEEP_LINK_BASE`, `PAWCARE_AI_ENABLED`, `PAWCARE_AI_WORKER_TOKEN`, `PAWCARE_BONITA_PROVIDER_APPROVAL_ENABLED`, `PAWCARE_BONITA_PROVIDER_APPROVAL_BRIDGE_TOKEN`, `PAWCARE_DISPUTE_BRIDGE_TOKEN`.
- Webhook không cấu hình thì bị vô hiệu hóa. Khi cần nhận SePay, đặt token riêng ngẫu nhiên tối thiểu 32 ký tự và cấu hình cùng token cho dịch vụ gửi. Script từ chối token ngắn hoặc token demo cũ. Token worker/bridge khi bật phải mạnh và đặt trong cấu hình local, không in hoặc đưa vào Git.
- Cài dependencies Provider Web một lần bằng `cd pawcare-provider-web && npm ci`. Cần Python 3.9+, Node/npm, Maven, Java và `cloudflared` đang kết nối. Kiểm tra tài khoản/signing iOS riêng.

## Khởi động

Từ thư mục gốc PawCare, chạy:

```sh
./scripts/start-cloudflare-demo.sh
```

Script từ chối chạy nếu các cổng 8081, 8088, 8089 đã được sử dụng; không dừng hoặc chiếm tiến trình sẵn có. Script kiểm tra cloudflared, cấu hình an toàn, build Provider Web với `VITE_API_URL=https://api.pawcare.click/api/v1`, chạy API ở loopback, đặt `PAWCARE_CORS_ORIGIN_PATTERNS` đúng origin Provider và chạy 2 gateway. Cổng 8081 dùng riêng cho local; trên router/firewall không mở cổng này. API phải kết nối MySQL để health check thành công. Giữ terminal mở; `Ctrl-C` dừng các tiến trình do script khởi chạy, không dừng tunnel service hay Bonita/MySQL.

Mở Bonita Studio/runtime và AI worker riêng khi cần. Worker có thể dùng `./scripts/start-ai-local.sh`, đảm bảo cấu hình AI trên API và worker khớp; nó gọi trực tiếp 127.0.0.1:8081. Không chạy start-ai-local trước demo nếu nó tự khởi động API, vì script demo sẽ từ chối cổng 8081 đã dùng.

Kiểm tra local:

```sh
curl -i http://127.0.0.1:8088/
curl -i http://127.0.0.1:8089/api/v1/health
curl -i http://127.0.0.1:8089/api/v1/internal/ai/scoring-events
curl -i http://127.0.0.1:8089/api/v1/admin/withdrawals
curl -i http://127.0.0.1:8089/api/v1/auth/me
```

Hai đường internal/admin phải là 404 qua gateway; `auth/me` không có token phải bị từ chối. Nếu health không thành công, kiểm tra API và MySQL trước khi tiếp tục. Gateway chặn external không thay đổi xác thực callback local; endpoint webhook có token riêng và không in token khi kiểm tra.

## Tạo public routes thủ công

Khi kiểm tra local đạt và agent đã rà thay đổi, vào Cloudflare → Networking → Tunnels → chọn tunnel `PawCare` → Routes → Add route → Published application, tạo:

| Hostname | Loại service | URL local |
| --- | --- | --- |
| `provider.pawcare.click` | HTTP | `http://127.0.0.1:8088` |
| `api.pawcare.click` | HTTP | `http://127.0.0.1:8089` |

Cloudflare tự tạo DNS phù hợp. Không chỉnh record Resend; không công khai Bonita hay database. Không chia sẻ token tunnel. Sau đó mở web từ một mạng khác, kiểm tra HTTPS, đăng nhập Provider, dữ liệu, ảnh và upload; kiểm tra đường `/api/v1/internal/...` và `/api/v1/admin/...` trả 404 qua hostname API, `/api/v1/auth/me` không đăng nhập bị từ chối. Nếu có dùng thanh toán, cấu hình webhook và kiểm thử bằng giao dịch thử theo quy trình của nhà cung cấp, không công khai token. Nếu xảy ra lỗi, xóa/tắt route công khai, giữ tunnel và dữ liệu local.

## Customer Flutter trên iPhone

Kết nối iPhone và cấu hình signing trong Xcode, sau đó từ `pawcare-customer-mobile`:

```sh
flutter pub get
flutter devices
flutter run -d '<device-id>' --dart-define=PAWCARE_API_URL=https://api.pawcare.click/api/v1
```

Trên Android, bản release có khai báo INTERNET, HTTPS không cần mở cleartext. App dùng URL cấu hình khi build, không dùng URL được lưu từ phiên cũ để ghi đè; token refresh còn hợp lệ sẽ được gửi tới backend đã chọn. Backend mới khác database/secret có thể yêu cầu đăng nhập lại. `pawcare://auth` vẫn là deep link mobile; cấu hình email/webhook đúng môi trường.

## Cập nhật

Dừng script bằng Ctrl-C, cập nhật code đã review, kiểm tra migration mới và sao lưu trước khi áp dụng, rồi chạy lại script để build và khởi động. Flutter cần build/cài lại khi code app thay đổi. Thay đổi Bonita cần deploy lại runtime theo quy trình Bonita. Các file ảnh lưu trên Mac và bằng chứng trong MySQL cần sao lưu riêng; tắt/xóa máy hoặc đổi thư mục data có thể làm mất dữ liệu.
