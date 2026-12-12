import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pawcare_customer_mobile/core/network/pawcare_api.dart';
import 'package:pawcare_customer_mobile/core/theme/app_theme.dart';
import 'package:pawcare_customer_mobile/core/utils/vietnam_time.dart';
import 'package:pawcare_customer_mobile/core/utils/booking_wallet_events.dart';
import 'package:pawcare_customer_mobile/features/activity/presentation/booking_detail_screen.dart';
import 'package:pawcare_customer_mobile/features/booking/presentation/booking_checkout_screen.dart';
import 'package:pawcare_customer_mobile/features/booking/presentation/booking_screen.dart';
import 'package:pawcare_customer_mobile/features/discovery/presentation/provider_detail_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

http.Response _json(Object body, [int status = 200]) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      status,
      headers: const {'content-type': 'application/json; charset=utf-8'},
    );

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test(
      'classifies on-time deposits, late deposits, extra transfers and refunds separately',
      () {
    expect(
        BookingWalletEvents.isLateCredit({
          'type': 'DEPOSIT',
          'amount': 50000,
          'description': 'VietQR bank deposit TX for PAW1'
        }),
        isFalse);
    expect(
        BookingWalletEvents.isLateCredit({
          'type': 'DEPOSIT',
          'amount': 50000,
          'description': 'Late VietQR payment credited to wallet for booking #1'
        }),
        isTrue);
    expect(
        BookingWalletEvents.isLateCredit({
          'type': 'DEPOSIT',
          'amount': 50000,
          'description': 'Additional VietQR transfer credited to wallet: TX'
        }),
        isFalse);
    expect(
        BookingWalletEvents.isEscrowRefund({
          'type': 'ESCROW_RELEASE',
          'amount': 50000,
          'description': 'Escrow released: customer cancelled booking'
        }),
        isTrue);
    expect(
        BookingWalletEvents.isEscrowRefund({
          'type': 'ESCROW_RELEASE',
          'amount': -50000,
          'description': 'Escrow released: customer cancelled booking'
        }),
        isFalse);
  });

  testWidgets(
      'cancelled booking shows escrow refund without calling on-time payment late',
      (tester) async {
    final api = PawCareApi(
        baseUrl: 'http://pawcare.test/api/v1',
        client: MockClient((request) async {
          if (request.url.path.endsWith('/bookings')) {
            return _json([
              {
                'id': 888,
                'provider_id': 10,
                'service_id': 7,
                'provider_name': 'Spa',
                'service_name': 'Tắm',
                'booking_start': '2026-12-22T09:00:00',
                'estimated_price': 50000,
                'status': 'CANCELLED'
              }
            ]);
          }
          if (request.url.path.endsWith('/wallets/me/transactions')) {
            return _json([
              {
                'booking_id': 888,
                'type': 'DEPOSIT',
                'amount': 50000,
                'description': 'VietQR bank deposit TX for PAW1'
              },
              {
                'booking_id': 888,
                'type': 'ESCROW_RELEASE',
                'amount': 50000,
                'description': 'Escrow released: customer cancelled booking'
              },
            ]);
          }
          return _json({});
        }))
      ..useToken('tok');
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(
        theme: buildTheme(),
        home: BookingDetailScreen(api: api, bookingId: 888)));
    await tester.pumpAndSettle();
    expect(find.textContaining('Đã hoàn'), findsWidgets);
    expect(find.textContaining('Khoản chuyển khoản đến muộn'), findsNothing);
  });

  test('VietnamTime parses server Asia/Ho_Chi_Minh local datetimes accurately',
      () {
    final expiresUtc =
        VietnamTime.parseServerLocalToUtc('2026-12-14T10:15:30')!;
    expect(expiresUtc, DateTime.utc(2026, 12, 14, 3, 15, 30));

    final remaining = VietnamTime.remainingHold(
      '2026-12-14T10:15:30',
      nowUtc: DateTime.utc(2026, 12, 14, 3, 5, 0),
    );
    expect(remaining, const Duration(minutes: 10, seconds: 30));
    expect(
      VietnamTime.isHoldExpired(
        '2026-12-14T10:15:30',
        nowUtc: DateTime.utc(2026, 12, 14, 3, 15, 30),
      ),
      isTrue,
    );
    expect(
      VietnamTime.formatSlotRange('2026-12-14T09:00', 45),
      '09:00 – 09:45',
    );
  });

  testWidgets(
      'ProviderDetailScreen disables booking when provider is temporarily closed',
      (tester) async {
    final api = PawCareApi(
      baseUrl: 'http://pawcare.test/api/v1',
      client: MockClient((request) async {
        if (request.url.path.endsWith('/services')) {
          return _json([
            {
              'id': 7,
              'name': 'Tắm sấy cơ bản',
              'duration_minutes': 60,
              'price': 180000,
            },
          ]);
        }
        if (request.url.path.endsWith('/providers/5/booking-availability')) {
          return _json({
            'providerId': 5,
            'providerType': 'INDIVIDUAL',
            'acceptingBookings': false,
            'serviceId': 7,
            'durationMinutes': 60,
            'date': '2026-12-14',
            'timezone': 'Asia/Ho_Chi_Minh',
            'availableStaff': [],
            'slots': [],
          });
        }
        return _json({});
      }),
    );
    addTearDown(api.close);

    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(),
      home: ProviderDetailScreen(
        api: api,
        provider: const {'id': '5', 'name': 'Groomer Cá Nhân Minh'},
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Tạm đóng'), findsOneWidget);
    expect(find.text('Tạm đóng nhận lịch mới'), findsOneWidget);
    final btn = tester.widget<FilledButton>(
      find.byKey(const ValueKey('provider-detail-book-btn')),
    );
    expect(btn.onPressed, isNull);
  });

  testWidgets(
      'SHOP BookingScreen requires staff selection, hides staff PII, and handles 409 SLOT_TAKEN by reloading slots',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(375, 812));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    Map<String, dynamic>? submittedBookingBody;
    var postCount = 0;
    var slotTakenOccurred = false;

    final api = PawCareApi(
      baseUrl: 'http://pawcare.test/api/v1',
      client: MockClient((request) async {
        if (request.url.path.endsWith('/services')) {
          return _json([
            {
              'id': 7,
              'name': 'Cắt tỉa Poodle',
              'duration_minutes': 60,
              'price': 250000,
            },
          ]);
        }
        if (request.url.path.endsWith('/pets')) {
          return _json([
            {'id': 3, 'name': 'Bông', 'species': 'Chó', 'breed': 'Poodle'},
          ]);
        }
        if (request.url.path.endsWith('/providers/10/booking-availability')) {
          final staffParam = request.url.queryParameters['staffId'];
          final slots = staffParam == '12'
              ? (slotTakenOccurred
                  ? ['2026-12-20T10:30']
                  : ['2026-12-20T09:00', '2026-12-20T10:30'])
              : staffParam == '15'
                  ? ['2026-12-20T14:00']
                  : <String>[];
          return _json({
            'providerId': 10,
            'providerType': 'SHOP',
            'acceptingBookings': true,
            'serviceId': 7,
            'durationMinutes': 60,
            'date': request.url.queryParameters['date'] ?? '2026-12-20',
            'timezone': 'Asia/Ho_Chi_Minh',
            'availableStaff': [
              {
                'id': 12,
                'full_name': 'Nguyễn Minh Anh',
                'skills': 'Grooming, Spa',
              },
              {
                'id': 15,
                'full_name': 'Trần Hoàng Nam',
                'skills': 'Tắm thảo dược',
              },
            ],
            'slots': slots,
          });
        }
        if (request.url.path.endsWith('/wallets/me')) {
          return _json({'availableBalance': 500000, 'lockedBalance': 0});
        }
        if (request.method == 'POST' &&
            request.url.path.endsWith('/bookings')) {
          postCount++;
          submittedBookingBody =
              Map<String, dynamic>.from(jsonDecode(request.body) as Map);
          if (postCount == 1) {
            slotTakenOccurred = true;
            return _json({
              'status': 409,
              'error': 'This time has already been booked',
              'code': 'SLOT_TAKEN',
            }, 409);
          }
          return _json({
            'success': true,
            'id': 501,
            'payment': {
              'paymentMethod': 'WALLET',
              'status': 'ESCROW_HELD',
              'bookingId': 501,
            },
          });
        }
        return _json({});
      }),
    )..useToken('tok');
    addTearDown(api.close);

    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(),
      home: BookingScreen(
        api: api,
        providerId: 10,
        providerName: 'PawCare Spa Quận 1',
      ),
    ));
    await tester.pumpAndSettle();

    // Advance from Step 0 (service & pet) to Step 1 (staff & slot)
    await tester
        .tap(find.byKey(const ValueKey('booking-primary-continue-btn')));
    await tester.pumpAndSettle();

    // Must prompt to select staff before slots appear; continue is disabled
    FilledButton continueBtn = tester.widget<FilledButton>(
      find.byKey(const ValueKey('booking-primary-continue-btn')),
    );
    expect(continueBtn.onPressed, isNull);
    await tester.scrollUntilVisible(
      find.text('Chọn nhân viên để xem giờ trống'),
      120,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Chọn nhân viên để xem giờ trống'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('booking-staff-12')),
      -120,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const ValueKey('booking-staff-12')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('booking-slot-09:00')),
      120,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.byKey(const ValueKey('booking-slot-09:00')), findsOneWidget);
    expect(find.byKey(const ValueKey('booking-slot-10:30')), findsOneWidget);

    // Select 09:00 and proceed to confirm -> checkout
    await tester
        .ensureVisible(find.byKey(const ValueKey('booking-slot-09:00')));
    await tester.tap(find.byKey(const ValueKey('booking-slot-09:00')));
    await tester.pumpAndSettle();

    await tester
        .tap(find.byKey(const ValueKey('booking-primary-continue-btn')));
    await tester.pumpAndSettle();
    expect(find.text('Nguyễn Minh Anh'), findsOneWidget);

    await tester
        .tap(find.byKey(const ValueKey('booking-primary-continue-btn')));
    await tester.pumpAndSettle();

    // Attempt payment #1 -> server returns 409 SLOT_TAKEN -> redirected back to Step 1 with 09:00 removed!
    await tester.tap(find.byKey(const ValueKey('checkout-submit-btn')));
    await tester.pumpAndSettle();

    expect(submittedBookingBody?['staffId'], 12);
    expect(
        find.textContaining('vừa được khách khác đặt trước'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('booking-slot-10:30')),
      120,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.byKey(const ValueKey('booking-slot-09:00')), findsNothing);
    expect(find.byKey(const ValueKey('booking-slot-10:30')), findsOneWidget);
  });

  testWidgets('INDIVIDUAL BookingScreen hides staff selector and omits staffId',
      (tester) async {
    Map<String, dynamic>? submittedBody;
    final api = PawCareApi(
      baseUrl: 'http://pawcare.test/api/v1',
      client: MockClient((request) async {
        if (request.url.path.endsWith('/services')) {
          return _json([
            {
              'id': 9,
              'name': 'Trông thú tại nhà',
              'duration_minutes': 60,
              'price': 200000,
            },
          ]);
        }
        if (request.url.path.endsWith('/pets')) {
          return _json([
            {'id': 4, 'name': 'Miu', 'species': 'Mèo'},
          ]);
        }
        if (request.url.path.endsWith('/providers/21/booking-availability')) {
          expect(request.url.queryParameters.containsKey('staffId'), isFalse);
          return _json({
            'providerId': 21,
            'providerType': 'INDIVIDUAL',
            'acceptingBookings': true,
            'serviceId': 9,
            'durationMinutes': 60,
            'date': '2026-12-21',
            'timezone': 'Asia/Ho_Chi_Minh',
            'availableStaff': [],
            'slots': ['2026-12-21T15:00'],
          });
        }
        if (request.url.path.endsWith('/wallets/me')) {
          return _json({'availableBalance': 400000, 'lockedBalance': 0});
        }
        if (request.method == 'POST' &&
            request.url.path.endsWith('/bookings')) {
          submittedBody =
              Map<String, dynamic>.from(jsonDecode(request.body) as Map);
          return _json({
            'success': true,
            'id': 502,
            'payment': {
              'paymentMethod': 'WALLET',
              'status': 'ESCROW_HELD',
              'bookingId': 502,
            },
          });
        }
        return _json({});
      }),
    )..useToken('tok');
    addTearDown(api.close);

    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(),
      home: BookingScreen(
        api: api,
        providerId: 21,
        providerName: 'Pet Sitter Linh',
      ),
    ));
    await tester.pumpAndSettle();

    await tester
        .tap(find.byKey(const ValueKey('booking-primary-continue-btn')));
    await tester.pumpAndSettle();

    expect(find.text('Nhân viên phụ trách'), findsNothing);
    expect(find.byKey(const ValueKey('booking-slot-15:00')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('booking-slot-15:00')));
    await tester.pumpAndSettle();
    await tester
        .tap(find.byKey(const ValueKey('booking-primary-continue-btn')));
    await tester.pumpAndSettle();
    await tester
        .tap(find.byKey(const ValueKey('booking-primary-continue-btn')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('checkout-submit-btn')));
    await tester.pumpAndSettle();

    expect(submittedBody?.containsKey('staffId'), isFalse);
    expect(find.text('Đã thanh toán · Chờ Provider duyệt'), findsOneWidget);
  });

  testWidgets(
      'VietQR checkout & BookingDetailScreen display expired hold and late transfer credited to wallet without restoring booking',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 780));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final api = PawCareApi(
      baseUrl: 'http://pawcare.test/api/v1',
      client: MockClient((request) async {
        if (request.url.path.endsWith('/bookings')) {
          return _json([
            {
              'id': 777,
              'provider_id': 10,
              'service_id': 7,
              'provider_name': 'PawCare Spa Quận 1',
              'service_name': 'Tắm dưỡng lông',
              'booking_start': '2026-12-22T09:00:00',
              'estimated_price': 180000,
              'status': 'EXPIRED',
              'payment_hold_expires_at': '2020-01-01T10:15:00',
            },
          ]);
        }
        if (request.url.path.endsWith('/wallets/me/transactions')) {
          return _json([
            {
              'id': 91,
              'booking_id': 777,
              'type': 'DEPOSIT',
              'amount': 180000,
              'description':
                  'Late VietQR payment credited to wallet for booking #777',
            },
          ]);
        }
        if (request.url.path.endsWith('/wallets/me')) {
          return _json({'availableBalance': 180000, 'lockedBalance': 0});
        }
        return _json({});
      }),
    )..useToken('tok');
    addTearDown(api.close);

    // 1. Verify reopened BookingCheckoutScreen for booking #777
    await PendingVietQrStore.save(777, {
      'paymentDepositId': 40,
      'paymentCode': 'PAW40',
      'amount': 180000,
      'paymentHoldExpiresAt': '2020-01-01T10:15:00',
    });

    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(),
      home: BookingCheckoutScreen(
        api: api,
        booking: const {
          'id': 777,
          'estimated_price': 180000,
          'status': 'PENDING_PAYMENT',
          'payment_hold_expires_at': '2020-01-01T10:15:00',
        },
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Hết hạn giữ chỗ · Lịch đã mở lại'), findsOneWidget);
    expect(
      find.text('Tiền chuyển đến muộn đã cộng vào Ví PawCare'),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('expired-rechoose-slot-btn')),
      findsOneWidget,
    );

    // 2. Verify BookingDetailScreen for expired booking #777
    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(),
      home: BookingDetailScreen(api: api, bookingId: 777),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Hết hạn giữ chỗ'), findsOneWidget);
    expect(find.textContaining('Đơn cũ không tự khôi phục'), findsOneWidget);
    expect(find.byKey(const ValueKey('rebook-provider-btn')), findsOneWidget);
  });

  testWidgets(
      'BookingDetailScreen reschedules CONFIRMED booking and reloads slots on 409 SLOT_TAKEN',
      (tester) async {
    var rescheduleAttempts = 0;
    final api = PawCareApi(
      baseUrl: 'http://pawcare.test/api/v1',
      client: MockClient((request) async {
        if (request.url.path.endsWith('/bookings')) {
          return _json([
            {
              'id': 888,
              'provider_id': 10,
              'service_id': 7,
              'staff_id': 12,
              'provider_name': 'PawCare Spa Quận 1',
              'service_name': 'Spa Toàn Diện',
              'booking_start': '2026-12-23T09:00:00',
              'estimated_price': 300000,
              'status': 'CONFIRMED',
            },
          ]);
        }
        if (request.url.path.endsWith('/providers/10/booking-availability')) {
          return _json({
            'providerId': 10,
            'providerType': 'SHOP',
            'acceptingBookings': true,
            'serviceId': 7,
            'durationMinutes': 60,
            'date': '2026-12-24',
            'timezone': 'Asia/Ho_Chi_Minh',
            'availableStaff': [],
            'slots': rescheduleAttempts == 0
                ? ['2026-12-24T10:00', '2026-12-24T14:00']
                : ['2026-12-24T14:00'],
          });
        }
        if (request.method == 'PUT' &&
            request.url.path.endsWith('/bookings/888/reschedule')) {
          rescheduleAttempts++;
          if (rescheduleAttempts == 1) {
            return _json({
              'status': 409,
              'error': 'This time has already been booked',
              'code': 'SLOT_TAKEN',
            }, 409);
          }
          return _json({'success': true, 'id': 888, 'status': 'PENDING'});
        }
        return _json({});
      }),
    )..useToken('tok');
    addTearDown(api.close);

    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(),
      home: BookingDetailScreen(api: api, bookingId: 888),
    ));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('reschedule-booking-btn')),
      120,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const ValueKey('reschedule-booking-btn')));
    await tester.pumpAndSettle();

    // First attempt on 10:00 hits SLOT_TAKEN -> sheet stays open and reloads slots to only 14:00
    await tester.tap(find.text('10:00'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Xác nhận đổi lịch'));
    await tester.pumpAndSettle();

    expect(find.text('10:00'), findsNothing);
    expect(find.text('14:00'), findsOneWidget);

    await tester.tap(find.text('14:00'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Xác nhận đổi lịch'));
    await tester.pumpAndSettle();
    expect(rescheduleAttempts, 2);
  });
}
