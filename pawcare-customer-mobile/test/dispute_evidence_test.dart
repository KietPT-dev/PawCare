import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pawcare_customer_mobile/core/network/pawcare_api.dart';
import 'package:pawcare_customer_mobile/core/theme/app_theme.dart';
import 'package:pawcare_customer_mobile/features/activity/presentation/activity_screen.dart';
import 'package:pawcare_customer_mobile/features/activity/presentation/booking_detail_screen.dart';
import 'package:pawcare_customer_mobile/features/disputes/dispute_file_picker.dart';
import 'package:pawcare_customer_mobile/features/disputes/presentation/dispute_correspondence_screen.dart';
import 'package:pawcare_customer_mobile/features/notifications/notification_center.dart';
import 'package:pawcare_customer_mobile/features/notifications/presentation/notifications_screen.dart';

// Minimal valid 1x1 PNG (67 bytes).
final Uint8List _validPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

// Minimal valid PDF with header and %%EOF trailer.
final Uint8List _validPdf = Uint8List.fromList(
  ascii.encode('%PDF-1.4\n1 0 obj\n<<>>\nendobj\ntrailer\n<<>>\n%%EOF\n'),
);

http.Response _json(Object body, [int statusCode = 200]) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      statusCode,
      headers: const {'content-type': 'application/json; charset=utf-8'},
    );

void main() {
  setUp(() {
    NotificationCenter.instance.clearSession();
  });

  tearDown(() {
    NotificationCenter.instance.clearSession();
  });

  test(
      'DisputeFilePicker validates PNG/PDF magic bytes, 2 MiB limit, 3-file ceiling, filename sanitization, and pure Base64',
      () {
    final validBatch = DisputeFilePicker.validateCandidates(
      [
        {'filename': '../nested\\hoa-don\x00.png', 'bytes': _validPng},
        {'filename': 'bien-ban.pdf', 'bytes': _validPdf},
      ],
      currentCount: 0,
    );
    expect(validBatch.errors, isEmpty);
    expect(validBatch.accepted.length, 2);
    expect(validBatch.accepted[0].filename, 'hoa-don.png');
    expect(validBatch.accepted[0].mediaType, 'image/png');
    expect(
      validBatch.accepted[0].toApiAttachment()['data']!.startsWith('data:'),
      isFalse,
    );
    expect(validBatch.accepted[1].mediaType, 'application/pdf');

    // Disguised file + oversized file (> 2 MiB) + exceeding 3-file cap.
    final tooBig = Uint8List(DisputeFilePicker.maxFileBytes + 10);
    final invalidBatch = DisputeFilePicker.validateCandidates(
      [
        {'filename': 'fake.pdf', 'bytes': utf8.encode('not a real pdf')},
        {'filename': 'huge.png', 'bytes': tooBig},
      ],
      currentCount: 2, // Only 1 slot left out of 3
    );
    expect(invalidBatch.accepted, isEmpty);
    expect(invalidBatch.errors, isNotEmpty);
  });

  testWidgets(
      'BookingDetailScreen opens DisputeCorrespondenceScreen, shows Admin request banner, retries with same clientMessageId, rotates key on edit, and previews Customer evidence',
      (tester) async {
    var awaitingCustomer = true;
    var failNextSend = true;
    final sentPayloads = <Map<String, dynamic>>[];

    final messages = <Map<String, dynamic>>[
      {
        'id': 11,
        'senderProfileId': 1,
        'senderRole': 'ADMIN',
        'audience': 'CUSTOMER',
        'messageType': 'REQUEST',
        'content': 'Vui lòng gửi ảnh tình trạng lông của bé sau buổi tắm.',
        'createdAt': '2026-12-03T18:00:00',
        'attachments': const [],
      },
      // Provider-audience record should never be returned by backend, and even if
      // present in a malformed payload, Customer UI must never display it.
      {
        'id': 12,
        'senderProfileId': 20,
        'senderRole': 'PROVIDER',
        'audience': 'PROVIDER',
        'messageType': 'MESSAGE',
        'content': 'Nội dung riêng của Provider không được lộ',
        'createdAt': '2026-12-03T18:01:00',
        'attachments': const [],
      },
    ];

    final api = PawCareApi(
      baseUrl: 'http://pawcare.test/api/v1',
      client: MockClient((request) async {
        final path = request.url.path;
        if (path.endsWith('/bookings') && request.method == 'GET') {
          return _json([
            {
              'id': 45,
              'status': 'DISPUTED',
              'booking_start': '2026-12-03T14:00:00',
              'service_name': 'Cắt tỉa toàn thân',
              'provider_name': 'Paw Spa Quận 1',
              'estimated_price': 250000,
            },
          ]);
        }
        if ((path.endsWith('/bookings/45/dispute') ||
                path.endsWith('/disputes/77')) &&
            request.method == 'GET') {
          return _json({
            'id': 77,
            'bookingId': 45,
            'status': 'OPEN',
            'createdAt': '2026-12-03T17:30:00',
            'content': 'Dịch vụ chưa cắt móng như gói đã đặt.',
            'messages': messages,
            'responseStates': [
              {
                'audience': 'CUSTOMER',
                'awaitingResponse': awaitingCustomer,
              },
            ],
          });
        }
        if (path.endsWith('/disputes/77/messages') &&
            request.method == 'POST') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          sentPayloads.add(body);
          if (failNextSend) {
            return _json({'error': 'Mạng gián đoạn tạm thời'}, 503);
          }
          awaitingCustomer = false;
          messages.add({
            'id': 88,
            'senderProfileId': 10,
            'senderRole': 'CUSTOMER',
            'audience': 'CUSTOMER',
            'messageType': 'MESSAGE',
            'content': body['content'],
            'createdAt': '2026-12-03T18:10:00',
            'attachments': [
              {
                'id': 301,
                'filename': 'minh-chung.png',
                'mediaType': 'image/png',
                'byteSize': _validPng.length,
              },
            ],
          });
          return _json({
            'ids': [88],
            'idempotent': false,
          });
        }
        if (path.endsWith('/disputes/attachments/301') &&
            request.method == 'GET') {
          expect(request.headers['Authorization'], 'Bearer customer-token');
          return http.Response.bytes(
            _validPng,
            200,
            headers: const {
              'content-type': 'image/png',
              'content-disposition': 'attachment; filename="minh-chung.png"',
            },
          );
        }
        return _json({'error': 'Not found'}, 404);
      }),
    )..useToken('customer-token');
    addTearDown(api.close);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: BookingDetailScreen(api: api, bookingId: 45),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.text('Admin đang yêu cầu bạn bổ sung giải trình hoặc bằng chứng.'),
      findsOneWidget,
    );

    final openButton =
        find.byKey(const ValueKey<String>('open-dispute-correspondence'));
    await tester.ensureVisible(openButton);
    await tester.tap(openButton);
    await tester.pumpAndSettle();

    // Verify private branch visibility & awaiting-response banner.
    expect(find.text('Dịch vụ chưa cắt móng như gói đã đặt.'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('awaiting-customer-banner')),
      findsOneWidget,
    );
    await tester.drag(find.byType(ListView).first, const Offset(0, -320));
    await tester.pumpAndSettle();
    expect(
      find.text('Vui lòng gửi ảnh tình trạng lông của bé sau buổi tắm.'),
      findsOneWidget,
    );
    expect(
      find.text('Nội dung riêng của Provider không được lộ'),
      findsNothing,
    );

    // Mount fresh correspondence screen with injected test file picker to test send, retry, key rotation, and preview.
    await tester.pumpWidget(
      MaterialApp(
        key: const ValueKey<String>('correspondence-direct'),
        theme: buildTheme(),
        home: DisputeCorrespondenceScreen(
          api: api,
          complaintId: 77,
          bookingId: 45,
          filePicker: (_, __) async => [
            {'filename': 'minh-chung.png', 'bytes': _validPng},
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey<String>('dispute-pick-photos')));
    await tester.pumpAndSettle();
    expect(find.text('minh-chung.png'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey<String>('dispute-message-input')),
      'Bản nháp đầu tiên.',
    );
    await tester.pump();

    // First send fails (503) -> error shown, draft retained.
    await tester.tap(find.byKey(const ValueKey<String>('dispute-send-button')));
    await tester.pumpAndSettle();
    expect(find.text('Mạng gián đoạn tạm thời'), findsOneWidget);
    expect(find.text('Gửi lại'), findsOneWidget);
    expect(sentPayloads.length, 1);
    final firstKey = sentPayloads.first['clientMessageId'] as String;

    // Retry WITHOUT editing -> MUST reuse exact same clientMessageId!
    await tester.tap(find.text('Gửi lại'));
    await tester.pumpAndSettle();
    expect(sentPayloads.length, 2);
    expect(sentPayloads[1]['clientMessageId'], firstKey);

    // Edit content after failure -> MUST rotate to a new clientMessageId to avoid 409!
    await tester.enterText(
      find.byKey(const ValueKey<String>('dispute-message-input')),
      'Em gửi ảnh chân bé ngay sau khi đón về ạ.',
    );
    await tester.pump();
    failNextSend = false;
    await tester.tap(find.byKey(const ValueKey<String>('dispute-send-button')));
    await tester.pumpAndSettle();
    expect(sentPayloads.length, 3);
    expect(sentPayloads[2]['clientMessageId'], isNot(equals(firstKey)));
    expect(
      (sentPayloads[2]['attachments'] as List).single['filename'],
      'minh-chung.png',
    );

    // Banner cleared after Customer responded, new message + attachment visible.
    expect(
      find.byKey(const ValueKey<String>('awaiting-customer-banner')),
      findsNothing,
    );
    await tester.drag(find.byType(ListView).first, const Offset(0, -450));
    await tester.pumpAndSettle();
    final attTile = find.byKey(const ValueKey<String>('dispute-att-301'));
    expect(attTile, findsOneWidget);

    // Tap attachment -> downloads with Bearer token and opens image preview dialog.
    await tester.tap(attTile);
    await tester.pumpAndSettle();
    expect(find.text('Mở / Lưu tệp'), findsOneWidget);
  });

  testWidgets(
      'Cross-party attachment ID returns 403 and surfaces permission error without exposing content',
      (tester) async {
    final api = PawCareApi(
      baseUrl: 'http://pawcare.test/api/v1',
      client: MockClient((request) async {
        if (request.url.path.endsWith('/disputes/88')) {
          return _json({
            'id': 88,
            'bookingId': 50,
            'status': 'RESOLVED',
            'createdAt': '2026-12-03T12:00:00',
            'content': 'Khiếu nại đã đóng',
            'messages': [
              {
                'id': 1,
                'senderRole': 'CUSTOMER',
                'audience': 'CUSTOMER',
                'messageType': 'MESSAGE',
                'content': 'Kiểm tra quyền tải tệp',
                'createdAt': '2026-12-03T12:05:00',
                'attachments': [
                  {
                    'id': 999,
                    'filename': 'other-side.pdf',
                    'mediaType': 'application/pdf',
                    'byteSize': 1024,
                  },
                ],
              },
            ],
            'responseStates': const [],
          });
        }
        if (request.url.path.endsWith('/disputes/attachments/999')) {
          return _json({'error': 'Không có quyền xem tệp'}, 403);
        }
        return _json({'error': 'Not found'}, 404);
      }),
    )..useToken('customer-token');
    addTearDown(api.close);

    // Verify API client throws 403 directly when probing another party's attachment ID.
    await expectLater(
      () => api.downloadDisputeAttachment(999),
      throwsA(
        isA<PawCareApiException>()
            .having((e) => e.statusCode, 'statusCode', 403),
      ),
    );

    // Verify closed dispute hides composer and surfaces 403 cleanly in UI.
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: DisputeCorrespondenceScreen(api: api, complaintId: 88),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('dispute-closed-banner')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('dispute-message-input')),
      findsNothing,
    );

    await tester.tap(find.byKey(const ValueKey<String>('dispute-att-999')));
    await tester.pumpAndSettle();
    expect(
      find.text('Bạn không có quyền thực hiện thao tác này.'),
      findsOneWidget,
    );
  });

  testWidgets(
      'Notification with COMPLAINT reference opens DisputeCorrespondenceScreen; ActivityScreen distinguishes general complaint from DISPUTED booking',
      (tester) async {
    final api = PawCareApi(
      baseUrl: 'http://pawcare.test/api/v1',
      client: MockClient((request) async {
        final path = request.url.path;
        if (path.endsWith('/notifications') && request.method == 'GET') {
          return _json([
            {
              'id': 501,
              'title': 'Cập nhật tranh chấp',
              'content': 'Admin đã gửi cập nhật về hồ sơ tranh chấp.',
              'notification_type': 'DISPUTE',
              'reference_type': 'COMPLAINT',
              'reference_id': 77,
              'is_read': false,
              'created_at': '2026-12-03T19:00:00',
            },
          ]);
        }
        if (path.endsWith('/notifications/501/read') &&
            request.method == 'PUT') {
          return _json({'success': true, 'id': 501, 'unreadCount': 0});
        }
        if (path.endsWith('/disputes/77') && request.method == 'GET') {
          return _json({
            'id': 77,
            'bookingId': 45,
            'status': 'IN_PROGRESS',
            'createdAt': '2026-12-03T17:30:00',
            'content': 'Khiếu nại dịch vụ spa',
            'messages': const [],
            'responseStates': const [],
          });
        }
        if (path.endsWith('/bookings') && request.method == 'GET') {
          return _json([
            {
              'id': 12,
              'status': 'CONFIRMED',
              'booking_start': '2026-12-05T10:00:00',
              'service_name': 'Khám tổng quát',
              'provider_name': 'Vet Care',
              'estimated_price': 200000,
            },
          ]);
        }
        if (path.endsWith('/reviews')) {
          return _json([]);
        }
        if (path.endsWith('/complaints') && request.method == 'GET') {
          return _json([
            {
              'id': 33,
              'booking_id': 12,
              'status': 'OPEN',
              'content': 'Hỏi thêm giờ đón bé',
            },
          ]);
        }
        return _json([]);
      }),
    )..useToken('tok-notif');
    addTearDown(api.close);

    // 1. Tap COMPLAINT notification -> opens DisputeCorrespondenceScreen #77.
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: NotificationsScreen(api: api),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Cập nhật tranh chấp'));
    await tester.pumpAndSettle();

    expect(find.text('Hồ sơ tranh chấp'), findsOneWidget);
    expect(find.text('Hồ sơ #77 • Booking #45'), findsOneWidget);
    expect(find.text('Đang xem xét'), findsOneWidget);

    // 2. Non-disputed CONFIRMED booking with a general complaint shows support note, NOT Escrow dispute UI.
    await tester.pumpWidget(
      MaterialApp(
        key: const ValueKey<String>('activity-general-complaint'),
        theme: buildTheme(),
        home: Scaffold(body: ActivityScreen(api: api)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Đã gửi phản ánh hỗ trợ (#33)'), findsOneWidget);
    expect(find.text('Trao đổi & gửi bằng chứng'), findsNothing);
  });
}
