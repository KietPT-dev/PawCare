import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pawcare_customer_mobile/app/customer_shell.dart';
import 'package:pawcare_customer_mobile/app/pawcare_app.dart';
import 'package:pawcare_customer_mobile/core/network/pawcare_api.dart';
import 'package:pawcare_customer_mobile/core/storage/session_store.dart';
import 'package:pawcare_customer_mobile/core/theme/app_theme.dart';
import 'package:pawcare_customer_mobile/core/widgets/provider_cover.dart';
import 'package:pawcare_customer_mobile/core/widgets/ui.dart';
import 'package:pawcare_customer_mobile/features/auth/presentation/auth_screen.dart';
import 'package:pawcare_customer_mobile/features/booking/presentation/booking_screen.dart';
import 'package:pawcare_customer_mobile/features/activity/presentation/activity_screen.dart';
import 'package:pawcare_customer_mobile/features/activity/presentation/booking_detail_screen.dart';
import 'package:pawcare_customer_mobile/features/chat/presentation/conversation_screen.dart';
import 'package:pawcare_customer_mobile/features/home/presentation/home_screen.dart';
import 'package:pawcare_customer_mobile/features/profile/presentation/profile_screen.dart';
import 'package:pawcare_customer_mobile/features/notifications/presentation/notifications_screen.dart';
import 'package:pawcare_customer_mobile/features/discovery/presentation/discovery_screen.dart';
import 'package:pawcare_customer_mobile/features/discovery/presentation/discovery_state.dart';
import 'package:pawcare_customer_mobile/features/discovery/presentation/provider_detail_screen.dart';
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

  testWidgets(
      'Home renders ProviderCoverBanner for suggested shops and hides zero bell badge',
      (tester) async {
    final api = PawCareApi(
      baseUrl: 'http://pawcare.test/api/v1',
      client: MockClient((request) async {
        if (request.url.path.endsWith('/providers') ||
            request.url.path.endsWith('/providers/most-viewed')) {
          return _jsonResponse([
            {
              'id': 1,
              'name': 'Happy Paws Quận 1',
              'service_area': 'Quận 1',
              'cover_image_url': '/api/v1/media/provider-covers/happy.webp',
              'average_rating': 4.9,
              'review_count': 18,
            },
            {
              'id': 2,
              'name': 'Shop Chưa Ảnh',
              'service_area': 'Thủ Đức',
              'cover_image_url': null,
            },
          ]);
        }
        return _jsonResponse([]);
      }),
    );
    addTearDown(api.close);

    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(),
      home: Scaffold(
        body: HomeScreen(
          profile: const {'fullName': 'Nguyễn Hải An'},
          api: api,
          unreadNotifications: 0,
        ),
      ),
    ));
    await tester.pumpAndSettle();

    // No badge rendered when unreadNotifications == 0.
    expect(find.byType(CountBadge), findsNothing);
    expect(find.byType(ProviderCoverBanner), findsWidgets);

    // Re-pump with 125 unread notifications -> capped at 99+.
    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(),
      home: Scaffold(
        body: HomeScreen(
          profile: const {'fullName': 'Nguyễn Hải An'},
          api: api,
          unreadNotifications: 125,
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('99+'), findsOneWidget);
  });

  testWidgets(
      'Discovery search uses a single non-filled surface and separates chat vs detail taps',
      (tester) async {
    var openedConversation = false;
    final state = DiscoveryState();
    addTearDown(state.dispose);
    final api = PawCareApi(
      baseUrl: 'http://pawcare.test/api/v1',
      client: MockClient((request) async {
        if (request.url.path.endsWith('/providers')) {
          return _jsonResponse([
            {
              'id': 1,
              'name':
                  'Happy Paws Spa & Pet Boutique Tên Rất Dài Kiểm Tra Tràn Dòng Quận 1',
              'service_area': 'Quận 1 · TP.HCM',
              'cover_image_url': '/api/v1/media/provider-covers/happy.webp',
              'average_rating': 0,
              'review_count': 0,
            },
          ]);
        }
        if (request.url.path.endsWith('/services')) {
          return _jsonResponse([
            {'id': 1, 'provider_id': 1, 'category_name': 'Tắm & Spa'},
            {'id': 2, 'provider_id': 1, 'category_name': 'Cắt tỉa lông'},
            {'id': 3, 'provider_id': 1, 'category_name': 'Khách sạn'},
            {'id': 4, 'provider_id': 1, 'category_name': 'Khám thú y'},
          ]);
        }
        if (request.url.path.endsWith('/reviews')) {
          return _jsonResponse([]);
        }
        if (request.method == 'POST' &&
            request.url.path.endsWith('/providers/1/conversation')) {
          openedConversation = true;
          return _jsonResponse({'id': 42, 'provider_name': 'Happy Paws'});
        }
        if (request.url.path.contains('/messages')) {
          return _jsonResponse([]);
        }
        return _jsonResponse([]);
      }),
    );
    addTearDown(api.close);

    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(),
      home: DiscoveryScreen(api: api, state: state),
    ));
    await tester.pumpAndSettle();

    // Search input must disable inner fill so there is no stacked double-box.
    final searchField = tester
        .widget<TextField>(find.byKey(const ValueKey('discovery-search')));
    expect(searchField.decoration?.filled, isFalse);
    expect(find.byKey(const ValueKey('discovery-search-box')), findsOneWidget);

    // Extra service count and unrated badge render cleanly.
    expect(find.text('Chưa có đánh giá'), findsOneWidget);
    expect(find.text('+1 dịch vụ'), findsOneWidget);

    // Tapping "Nhắn tin" opens ConversationScreen, NOT ProviderDetailScreen.
    await tester.tap(find.byKey(const ValueKey('chat-provider-1')));
    await tester.pumpAndSettle();
    expect(openedConversation, isTrue);
    expect(find.byType(ConversationScreen), findsOneWidget);
    expect(find.byType(ProviderDetailScreen), findsNothing);

    // Pop back and tap card body -> opens ProviderDetailScreen.
    Navigator.of(tester.element(find.byType(ConversationScreen))).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('open-provider-1')));
    await tester.pumpAndSettle();
    expect(find.byType(ProviderDetailScreen), findsOneWidget);
  });

  testWidgets(
      'NotificationItemCard distinguishes unread vs read with non-color cues',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(dark: true),
      home: const Scaffold(
        body: Column(
          children: [
            NotificationItemCard(
              title: 'Lịch hẹn mới',
              body: 'Shop đã xác nhận lịch hẹn',
              unread: true,
            ),
            NotificationItemCard(
              title: 'Lịch hẹn cũ',
              body: 'Đã hoàn tất dịch vụ',
              unread: false,
            ),
          ],
        ),
      ),
    ));

    expect(find.text('Mới'), findsOneWidget);
    expect(find.byIcon(Icons.notifications_active_rounded), findsOneWidget);
    expect(find.byIcon(Icons.notifications_none_rounded), findsOneWidget);

    final unreadTitle = tester.widget<Text>(find.text('Lịch hẹn mới'));
    final readTitle = tester.widget<Text>(find.text('Lịch hẹn cũ'));
    expect(unreadTitle.style?.fontWeight, FontWeight.w800);
    expect(readTitle.style?.fontWeight, FontWeight.w600);
  });

  testWidgets(
      'CustomerBottomNavBar fits 5 tabs cleanly on narrow 320px screen with bottom safe area',
      (tester) async {
    tester.view.physicalSize = const Size(640, 1360);
    tester.view.devicePixelRatio = 2.0;
    tester.view.padding = const FakeViewPadding(top: 48, bottom: 68);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.view.resetPadding();
    });

    var selected = 0;
    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(dark: false),
      home: StatefulBuilder(
        builder: (context, setState) => Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: CustomerBottomNavBar(
              currentIndex: selected,
              unreadMessages: 120,
              onSelect: (next) => setState(() => selected = next),
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    for (var i = 0; i < 5; i++) {
      final tabFinder = find.byKey(ValueKey('nav-tab-$i'));
      expect(tabFinder, findsOneWidget);
      expect(tester.getSize(tabFinder).height, greaterThanOrEqualTo(48));
    }
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('nav-chat-badge')),
        matching: find.text('99+'),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('nav-tab-3')));
    await tester.pumpAndSettle();
    expect(selected, 3);
  });

  testWidgets(
      'CustomerShell coordinates 5 tabs, independent badges, scroll preservation, and Back to Home',
      (tester) async {
    final api = PawCareApi(
      baseUrl: 'http://pawcare.test/api/v1',
      client: MockClient((request) async {
        if (request.url.path.endsWith('/providers') ||
            request.url.path.endsWith('/providers/most-viewed')) {
          return _jsonResponse(List.generate(
            12,
            (i) => {
              'id': i + 1,
              'name': 'Cơ sở thú cưng số ${i + 1}',
              'service_area': 'Quận ${(i % 5) + 1}',
            },
          ));
        }
        return _jsonResponse([]);
      }),
    );
    addTearDown(api.close);

    const session = AuthSession(
      accessToken: 'tok',
      refreshToken: 'ref',
      profile: {'fullName': 'Nguyễn Hải An', 'email': 'an@pawcare.vn'},
    );

    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(dark: false),
      home: CustomerShell(
        api: api,
        session: session,
        darkMode: false,
        bellCount: 4,
        unreadMessages: 120,
        onThemeChanged: (_) {},
        onProfileUpdated: (_) {},
        onLogout: () {},
      ),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // Bell badge shows 4 while Chat tab badge independently shows 99+.
    expect(find.text('4'), findsWidgets);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('nav-chat-badge')),
        matching: find.text('99+'),
      ),
      findsOneWidget,
    );

    // Switch to Khám phá, scroll down, switch to Tin nhắn, switch back -> scroll preserved!
    await tester.tap(find.byKey(const ValueKey('nav-tab-1')));
    await tester.pumpAndSettle();
    final discoveryScrollable = find.descendant(
      of: find.byType(DiscoveryScreen),
      matching: find.byType(Scrollable).last,
    );
    await tester.drag(discoveryScrollable, const Offset(0, -320));
    await tester.pumpAndSettle();
    final scrolledPixels =
        tester.state<ScrollableState>(discoveryScrollable).position.pixels;
    expect(scrolledPixels, greaterThan(100));

    await tester.tap(find.byKey(const ValueKey('nav-tab-3')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('nav-tab-1')));
    await tester.pumpAndSettle();
    expect(
      tester.state<ScrollableState>(discoveryScrollable).position.pixels,
      closeTo(scrolledPixels, 0.5),
    );

    // System Back on non-Home tab returns to Trang chủ (tab 0).
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<CustomerBottomNavBar>(find.byType(CustomerBottomNavBar))
          .currentIndex,
      0,
    );
  });

  testWidgets(
      'Discovery displays distance km or unresolved fallback and Nearby sorts nearest first with unresolved last',
      (tester) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final state = DiscoveryState();
    addTearDown(state.dispose);
    var providerFetchCount = 0;
    final api = PawCareApi(
      baseUrl: 'http://pawcare.test/api/v1',
      client: MockClient((request) async {
        if (request.url.path.endsWith('/auth/me')) {
          return _jsonResponse({
            'id': 11,
            'address': '12 Lê Lợi, Quận 1, TP.HCM',
            'geocodeStatus': 'NOT_REQUESTED',
          });
        }
        if (request.url.path.endsWith('/providers')) {
          providerFetchCount++;
          return _jsonResponse([
            {
              'id': 1,
              'name': 'Shop Chưa Có Vị Trí',
              'service_area': 'Quận 7',
              'distance_km': null,
            },
            {
              'id': 2,
              'name': 'Shop Gần Bạn',
              'service_area': 'Quận 1',
              'distance_km': 2.4,
            },
          ]);
        }
        return _jsonResponse([]);
      }),
    );
    addTearDown(api.close);

    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(),
      home: DiscoveryScreen(api: api, state: state),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Cách bạn khoảng 2.4 km'), findsOneWidget);
    expect(find.text('Chưa xác định khoảng cách'), findsOneWidget);
    expect(providerFetchCount, 1);

    // Tap "Gần tôi" -> works with temporary geocoding mode (NOT_REQUESTED) and places nearest first, unresolved last.
    await tester.tap(find.text('Gần tôi'));
    await tester.pumpAndSettle();
    expect(providerFetchCount, 2);

    final nearOffset = tester.getTopLeft(find.text('Shop Gần Bạn'));
    final unknownOffset = tester.getTopLeft(find.text('Shop Chưa Có Vị Trí'));
    expect(nearOffset.dy, lessThan(unknownOffset.dy));

    // Switching to "Đánh giá cao" and back to "Gần tôi" reuses loaded data without extra /providers calls.
    await tester.tap(find.text('Đánh giá cao'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Gần tôi'));
    await tester.pumpAndSettle();
    expect(providerFetchCount, 2);
  });

  testWidgets(
      'ProviderDetailScreen records view once when authenticated and ignores tracking errors',
      (tester) async {
    var viewCalls = 0;
    final api = PawCareApi(
      baseUrl: 'http://pawcare.test/api/v1',
      client: MockClient((request) async {
        if (request.method == 'POST' &&
            request.url.path.endsWith('/providers/8/views')) {
          viewCalls++;
          return _jsonResponse({'error': 'Temporary failure'}, 500);
        }
        if (request.url.path.endsWith('/services')) {
          return _jsonResponse([
            {
              'id': 101,
              'name': 'Tắm thảo dược',
              'duration_minutes': 45,
              'price': 150000,
            },
          ]);
        }
        return _jsonResponse([]);
      }),
    )..useToken('customer-jwt-token');
    addTearDown(api.close);

    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(),
      home: ProviderDetailScreen(
        api: api,
        provider: const {'id': '8', 'name': 'Paw Spa Quận 1'},
      ),
    ));
    await tester.pumpAndSettle();

    expect(viewCalls, 1);
    expect(find.text('Tắm thảo dược'), findsOneWidget);

    // Tapping a service triggers setState rebuild, which must NOT fire another view call.
    await tester.tap(find.text('Tắm thảo dược'));
    await tester.pumpAndSettle();
    expect(viewCalls, 1);
  });

  testWidgets('Home displays Cửa hàng được xem nhiều from most-viewed endpoint',
      (tester) async {
    var hitMostViewedEndpoint = false;
    final api = PawCareApi(
      baseUrl: 'http://pawcare.test/api/v1',
      client: MockClient((request) async {
        if (request.url.path.endsWith('/providers/most-viewed')) {
          hitMostViewedEndpoint = true;
          return _jsonResponse([
            {
              'id': 9,
              'name': 'Boss Care Hàng Đầu',
              'service_area': 'Quận 3',
              'average_rating': 4.9,
              'review_count': 24,
              'view_count': 40,
            },
          ]);
        }
        return _jsonResponse([]);
      }),
    );
    addTearDown(api.close);

    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(),
      home: Scaffold(
        body: HomeScreen(
          profile: const {'fullName': 'Minh Khoa'},
          api: api,
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(hitMostViewedEndpoint, isTrue);
    expect(find.text('Cửa hàng được xem nhiều'), findsOneWidget);
    expect(find.text('Gợi ý cho bạn'), findsNothing);
    expect(find.text('Boss Care Hàng Đầu'), findsOneWidget);
  });
}

http.Response _jsonResponse(Object body, [int statusCode = 200]) =>
    http.Response.bytes(utf8.encode(jsonEncode(body)), statusCode,
        headers: const {'content-type': 'application/json; charset=utf-8'});
