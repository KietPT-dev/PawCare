import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pawcare_customer_mobile/app/pawcare_app.dart';
import 'package:pawcare_customer_mobile/core/network/pawcare_api.dart';
import 'package:pawcare_customer_mobile/core/storage/session_store.dart';
import 'package:pawcare_customer_mobile/core/theme/app_theme.dart';
import 'package:pawcare_customer_mobile/features/auth/presentation/auth_screen.dart';
import 'package:pawcare_customer_mobile/features/booking/presentation/booking_screen.dart';
import 'package:pawcare_customer_mobile/features/activity/presentation/activity_screen.dart';
import 'package:pawcare_customer_mobile/features/activity/presentation/booking_detail_screen.dart';
import 'package:pawcare_customer_mobile/features/home/presentation/home_screen.dart';
import 'package:pawcare_customer_mobile/features/profile/presentation/profile_screen.dart';
import 'package:pawcare_customer_mobile/features/notifications/presentation/notifications_screen.dart';
import 'package:pawcare_customer_mobile/features/discovery/presentation/discovery_screen.dart';
import 'package:pawcare_customer_mobile/features/discovery/presentation/discovery_state.dart';
import 'package:pawcare_customer_mobile/features/profile/presentation/address_location_screen.dart';
import 'package:pawcare_customer_mobile/features/auth/auth_deep_link.dart';
import 'package:pawcare_customer_mobile/features/auth/password_validation.dart';
import 'package:pawcare_customer_mobile/features/auth/presentation/forgot_password_screen.dart';
import 'package:pawcare_customer_mobile/features/pets/presentation/pets_screen.dart';
import 'package:pawcare_customer_mobile/core/state/customer_data_refresh.dart';

void main() {
  test('provider rating mapper accepts API field variants and no reviews', () {
    expect(
        ProviderRating.fromMap(
            {'id': 1, 'averageRating': 4.8, 'reviewCount': 12}).label,
        '4.8 (12)');
    expect(ProviderRating.fromMap({'id': 2, 'average_rating': 0}).label,
        'Chưa có đánh giá');
  });

  test('customer refresh bus coalesces resource invalidation', () async {
    final bus = CustomerDataRefresh.instance;
    final beforePets = bus.version(CustomerResource.pets);
    final beforeWallet = bus.version(CustomerResource.wallet);
    var notifications = 0;
    void listener() => notifications++;
    bus.addListener(listener);
    bus.invalidate(const [CustomerResource.pets, CustomerResource.wallet]);
    bus.invalidate(const [CustomerResource.pets]);
    await Future<void>.delayed(Duration.zero);
    bus.removeListener(listener);
    expect(bus.version(CustomerResource.pets), beforePets + 2);
    expect(bus.version(CustomerResource.wallet), beforeWallet + 1);
    expect(notifications, 1);
  });

  testWidgets('adding a pet refreshes the list without a restart',
      (tester) async {
    final pets = <Map<String, dynamic>>[];
    final api = PawCareApi(
        baseUrl: 'http://pawcare.test/api/v1',
        client: MockClient((request) async {
          if (request.url.path.endsWith('/pets') && request.method == 'GET')
            return _jsonResponse(pets);
          if (request.url.path.endsWith('/pets') && request.method == 'POST') {
            pets.add({
              'id': 1,
              ...Map<String, dynamic>.from(jsonDecode(request.body) as Map)
            });
            return _jsonResponse(pets.single, 201);
          }
          return _jsonResponse({'error': 'Not found'}, 404);
        }));
    addTearDown(api.close);
    await tester.pumpWidget(
        MaterialApp(theme: buildTheme(), home: PetsScreen(api: api)));
    await tester.pumpAndSettle();
    expect(find.text('Chưa có hồ sơ thú cưng nào.'), findsOneWidget);
    await tester.tap(find.byTooltip('Thêm thú cưng'));
    await tester.pumpAndSettle();
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), 'Bé Mây');
    await tester.enterText(fields.at(1), 'Chó');
    await tester.tap(find.text('Lưu hồ sơ bé'));
    await tester.pumpAndSettle();
    expect(find.text('Bé Mây'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('discover filter state searches and sorts providers',
      (tester) async {
    final state = DiscoveryState()..open(query: 'spa');
    final api = PawCareApi(
        baseUrl: 'http://pawcare.test/api/v1',
        client: MockClient((request) async {
          if (request.url.path.endsWith('/providers'))
            return _jsonResponse([
              {'id': 1, 'name': 'Spa Mây', 'average_rating': 4.2},
              {'id': 2, 'name': 'Spa Sao', 'average_rating': 4.9},
            ]);
          if (request.url.path.endsWith('/services')) return _jsonResponse([]);
          if (request.url.path.endsWith('/reviews'))
            return _jsonResponse([
              {'provider_id': 1, 'rating': 4},
              {'provider_id': 2, 'rating': 5},
            ]);
          return _jsonResponse([]);
        }));
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(
        theme: buildTheme(), home: DiscoveryScreen(api: api, state: state)));
    await tester.pumpAndSettle();
    expect(find.text('Spa Mây'), findsOneWidget);
    await tester.tap(find.text('Đánh giá cao'));
    await tester.pumpAndSettle();
    final first = tester.widget<Text>(find.text('Spa Sao').first);
    expect(first.data, 'Spa Sao');
  });

  testWidgets('Home search and category hand off to shared discovery state',
      (tester) async {
    String? capturedCategory;
    final api = PawCareApi(
        baseUrl: 'http://pawcare.test/api/v1',
        client: MockClient((_) async => _jsonResponse([])));
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(),
      home: Scaffold(
        body: HomeScreen(
          profile: const {'fullName': 'An'},
          api: api,
          onExplore: ({query, category}) => capturedCategory = category,
        ),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(TextField).first);
    expect(capturedCategory, isNull);
    await tester.tap(find.text('Tắm & Spa'));
    expect(capturedCategory, 'Tắm & Spa');
  });

  testWidgets('address form loads profile and saves address payload',
      (tester) async {
    Map<String, dynamic>? saved;
    final api = PawCareApi(
        baseUrl: 'http://pawcare.test/api/v1',
        client: MockClient((request) async {
          if (request.method == 'GET' && request.url.path.endsWith('/auth/me'))
            return _jsonResponse({
              'addressLine1': '12 Lê Lợi',
              'ward': 'Bến Nghé',
              'district': 'Quận 1',
              'province': 'TP.HCM',
              'geocodeStatus': 'RESOLVED'
            });
          if (request.method == 'PUT' &&
              request.url.path.endsWith('/auth/me')) {
            saved = jsonDecode(request.body) as Map<String, dynamic>;
            return _jsonResponse({...saved!, 'geocodeStatus': 'PENDING'});
          }
          return _jsonResponse({'error': 'Not found'}, 404);
        }));
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(
        theme: buildTheme(),
        home: AddressLocationScreen(
            api: api, profile: const {}, onUpdated: (_) {})));
    await tester.pumpAndSettle();
    expect(find.text('12 Lê Lợi'), findsOneWidget);
    await tester.tap(find.text('Lưu địa chỉ'));
    await tester.pumpAndSettle();
    expect(saved?['addressLine1'], '12 Lê Lợi');
    expect(saved?['province'], 'TP.HCM');
  });
  test('persists dark mode and customer session', () async {
    SharedPreferences.setMockInitialValues({});
    final store = SessionStore();
    await store.saveDarkMode(true);
    await store.saveSession(
        const AuthSession(
            accessToken: 'access',
            refreshToken: 'refresh',
            profile: {'fullName': 'An'}),
        'https://api.pawcare.test/api/v1');
    expect(await store.readDarkMode(), isTrue);
    expect((await store.readSession())?.profile['fullName'], 'An');
    expect(await store.readApiUrl(), 'https://api.pawcare.test/api/v1');
  });

  testWidgets('shows PawCare sign in screen', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
        PawCareApp(api: PawCareApi(baseUrl: 'http://pawcare.test')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Đăng nhập'), findsOneWidget);
  });

  testWidgets('profile renders the authenticated name and email',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(),
      home: ProfileScreen(
        profile: const {'fullName': 'Nguyễn Hải An', 'email': 'an@example.com'},
        api: PawCareApi(),
        darkMode: false,
        onThemeChanged: (_) {},
        onProfileUpdated: (_) {},
        onLogout: () {},
      ),
    ));

    expect(find.text('Nguyễn Hải An'), findsOneWidget);
    expect(find.text('an@example.com'), findsOneWidget);
    expect(find.text('Minh Anh'), findsNothing);
  });

  testWidgets('keeps every character typed in the login email field',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(),
      home: AuthScreen(onAuthenticated: (_, __) async {}),
    ));

    final emailField = find.byKey(const ValueKey('auth-email'));
    await tester.tap(emailField);
    tester.testTextInput.enterText('k');
    await tester.pump();
    tester.testTextInput.enterText('kien@pawcare.vn');
    await tester.pump();

    expect(find.text('kien@pawcare.vn'), findsOneWidget);
  });

  testWidgets('booking renders its form after services and pets load',
      (tester) async {
    final api = PawCareApi(
        baseUrl: 'http://pawcare.test/api/v1',
        client: MockClient((request) async {
          if (request.url.path.endsWith('/services')) {
            return _jsonResponse([
              {
                'id': 10,
                'name': 'Tắm & vệ sinh',
                'duration_minutes': 45,
                'price': 120000
              }
            ]);
          }
          if (request.url.path.endsWith('/pets')) {
            return _jsonResponse([
              {'id': 11, 'name': 'Bé Mây', 'species': 'Chó', 'breed': 'Poodle'}
            ]);
          }
          return _jsonResponse({'error': 'Not found'}, 404);
        }));
    addTearDown(api.close);

    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(),
      home: BookingScreen(api: api, providerId: 1, providerName: 'Happy Pet'),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Chọn dịch vụ'), findsOneWidget);
    expect(find.text('Tắm & vệ sinh'), findsOneWidget);
    expect(find.text('Bé Mây'), findsOneWidget);
  });

  testWidgets('SERVICE_DONE booking exposes confirm and dispute',
      (tester) async {
    var confirmed = false;
    final api = PawCareApi(
        baseUrl: 'http://pawcare.test/api/v1',
        client: MockClient((request) async {
          if (request.url.path.endsWith('/bookings'))
            return _jsonResponse([
              {
                'id': 7,
                'status': 'SERVICE_DONE',
                'booking_start': '2026-11-10T09:00:00',
                'service_name': 'Tắm bé',
                'provider_name': 'Paw Spa',
                'estimated_price': 100000
              }
            ]);
          if (request.url.path.endsWith('/reviews') ||
              request.url.path.endsWith('/complaints'))
            return _jsonResponse([]);
          if (request.method == 'POST' &&
              request.url.path.endsWith('/confirm-completion')) {
            confirmed = true;
            return _jsonResponse({'success': true});
          }
          return _jsonResponse({'error': 'Not found'}, 404);
        }));
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(
        theme: buildTheme(), home: Scaffold(body: ActivityScreen(api: api))));
    await tester.pumpAndSettle();
    expect(find.text('Xác nhận hoàn tất'), findsOneWidget);
    expect(find.text('Có vấn đề / Khiếu nại'), findsOneWidget);
    await tester.tap(find.text('Xác nhận hoàn tất'));
    await tester.pumpAndSettle();
    expect(confirmed, isTrue);
  });

  testWidgets('empty activity shows an empty-state message, not an API error',
      (tester) async {
    final api = PawCareApi(
        baseUrl: 'http://pawcare.test/api/v1',
        client: MockClient((_) async => _jsonResponse([])));
    addTearDown(api.close);

    await tester.pumpWidget(MaterialApp(
        theme: buildTheme(), home: Scaffold(body: ActivityScreen(api: api))));
    await tester.pumpAndSettle();

    expect(find.text('Bạn chưa có lịch hẹn sắp tới.'), findsOneWidget);
    expect(find.text('Không thể hoàn tất yêu cầu. Vui lòng thử lại.'),
        findsNothing);
  });

  testWidgets('marks notifications read through the real API route',
      (tester) async {
    var readAll = false;
    final api = PawCareApi(
        baseUrl: 'http://pawcare.test/api/v1',
        client: MockClient((request) async {
          if (request.url.path.endsWith('/notifications') &&
              request.method == 'GET') {
            return _jsonResponse([
              {
                'id': 1,
                'title': 'Đơn mới',
                'content': 'Booking đã xác nhận',
                'is_read': 0
              }
            ]);
          }
          if (request.url.path.endsWith('/notifications/read-all') &&
              request.method == 'PUT') {
            readAll = true;
            return _jsonResponse({'success': true, 'updated': 1});
          }
          return _jsonResponse({'error': 'Not found'}, 404);
        }));
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(
        theme: buildTheme(),
        home: NotificationsScreen(api: api, onChanged: () {})));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Đọc tất cả'));
    await tester.pumpAndSettle();
    expect(readAll, isTrue);
  });

  testWidgets('saves a care note without disposing active text fields',
      (tester) async {
    final api = PawCareApi(
        baseUrl: 'http://pawcare.test/api/v1',
        client: MockClient((request) async {
          if (request.method == 'POST' &&
              request.url.path.endsWith('/care-notes')) {
            return _jsonResponse({'success': true, 'id': 99});
          }
          return _jsonResponse([]);
        }));
    addTearDown(api.close);

    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(),
      home: Scaffold(
        body:
            HomeScreen(profile: const {'fullName': 'Nguyễn Hải An'}, api: api),
      ),
    ));
    await tester.pumpAndSettle();

    final notesButton = find.widgetWithText(TextButton, 'Ghi chú');
    await tester.ensureVisible(notesButton);
    await tester.tap(notesButton);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Thêm ghi chú'));
    await tester.pumpAndSettle();

    final fields = find.byType(TextField);
    await tester.enterText(fields.at(1), 'Uống thuốc');
    await tester.enterText(fields.at(2), 'Sau bữa tối');
    await tester.tap(find.text('Lưu ghi chú'));
    await tester.pumpAndSettle();

    expect(find.text('Uống thuốc'), findsOneWidget);
    expect(find.text('Sau bữa tối'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('parses only valid PawCare auth deep links and validates passwords', () {
    expect(
        AuthDeepLink.parse(
                Uri.parse('pawcare://auth/reset-password?token=secret'))
            ?.kind,
        AuthDeepLinkKind.resetPassword);
    expect(
        AuthDeepLink.parse(
                Uri.parse('pawcare://auth/verify-email?token=secret'))
            ?.kind,
        AuthDeepLinkKind.verifyEmail);
    expect(
        AuthDeepLink.parse(Uri.parse('pawcare://auth/reset-password')), isNull);
    expect(isValidPassword('abc1234567'), isTrue);
    expect(isValidPassword('abcdefghij'), isFalse);
  });

  testWidgets(
      'password reset request calls the real API and shows neutral state',
      (tester) async {
    var requestedEmail = '';
    final api = PawCareApi(
        baseUrl: 'http://pawcare.test/api/v1',
        client: MockClient((request) async {
          requestedEmail = (jsonDecode(request.body) as Map)['email'] as String;
          return _jsonResponse({});
        }));
    addTearDown(api.close);
    await tester.pumpWidget(
        MaterialApp(theme: buildTheme(), home: ForgotPasswordScreen(api: api)));
    await tester.enterText(
        find.byKey(const ValueKey('reset-email')), 'test@pawcare.vn');
    await tester.tap(find.text('Gửi hướng dẫn'));
    await tester.pumpAndSettle();
    expect(requestedEmail, 'test@pawcare.vn');
    expect(
        find.text(
            'Nếu email tồn tại, PawCare đã gửi hướng dẫn đặt lại mật khẩu.'),
        findsOneWidget);
  });

  testWidgets('changing password revokes local session through logout callback',
      (tester) async {
    var changed = false;
    var loggedOut = false;
    final api = PawCareApi(
        baseUrl: 'http://pawcare.test/api/v1',
        client: MockClient((request) async {
          if (request.method == 'PUT' &&
              request.url.path.endsWith('/auth/password')) {
            changed = true;
            return _jsonResponse({});
          }
          return _jsonResponse({});
        }));
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(
        theme: buildTheme(),
        home: ProfileScreen(
            profile: const {'fullName': 'An', 'email': 'an@pawcare.vn'},
            api: api,
            darkMode: false,
            onThemeChanged: (_) {},
            onProfileUpdated: (_) {},
            onLogout: () => loggedOut = true)));
    final changePassword = find.text('Đổi mật khẩu');
    await tester.drag(find.byType(ListView), const Offset(0, -500));
    await tester.pumpAndSettle();
    await tester.tap(changePassword);
    await tester.pumpAndSettle();
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), 'old-password');
    await tester.enterText(fields.at(1), 'newpass1234');
    await tester.enterText(fields.at(2), 'newpass1234');
    await tester.tap(find.text('Cập nhật mật khẩu'));
    await tester.pumpAndSettle();
    expect(changed, isTrue);
    expect(loggedOut, isTrue);
  });

  testWidgets(
      'booking detail shows cancel button and handles SERVICE_DONE actions',
      (tester) async {
    var confirmed = false;
    final api = PawCareApi(
        baseUrl: 'http://pawcare.test/api/v1',
        client: MockClient((request) async {
          if (request.url.path.endsWith('/bookings')) {
            return _jsonResponse([
              {
                'id': 11,
                'status': 'SERVICE_DONE',
                'booking_start': '2026-11-23T09:00:00',
                'service_name': 'Tắm & tỉa lông',
                'provider_name': 'kirt',
                'estimated_price': 150000,
                'provider_note': 'Bé rất ngoan'
              }
            ]);
          }
          if (request.method == 'POST' &&
              request.url.path.endsWith('/confirm-completion')) {
            confirmed = true;
            return _jsonResponse({'success': true});
          }
          return _jsonResponse({'error': 'Not found'}, 404);
        }));
    addTearDown(api.close);

    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(),
      home: BookingDetailScreen(api: api, bookingId: 11),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Chi tiết lịch hẹn'), findsOneWidget);
    expect(find.text('Tắm & tỉa lông'), findsOneWidget);
    expect(find.text('Xác nhận hoàn tất'), findsOneWidget);
    expect(find.text('Có vấn đề / Khiếu nại'), findsOneWidget);

    await tester.tap(find.text('Xác nhận hoàn tất'));
    await tester.pumpAndSettle();

    expect(confirmed, isTrue);
  });
}

http.Response _jsonResponse(Object body, [int statusCode = 200]) =>
    http.Response.bytes(utf8.encode(jsonEncode(body)), statusCode,
        headers: const {'content-type': 'application/json; charset=utf-8'});
