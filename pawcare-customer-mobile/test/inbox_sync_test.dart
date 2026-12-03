import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pawcare_customer_mobile/app/customer_shell.dart';
import 'package:pawcare_customer_mobile/core/network/pawcare_api.dart';
import 'package:pawcare_customer_mobile/core/state/inbox_unread_counts.dart';
import 'package:pawcare_customer_mobile/core/theme/app_theme.dart';
import 'package:pawcare_customer_mobile/features/chat/chat_sync_controller.dart';
import 'package:pawcare_customer_mobile/features/chat/presentation/chat_inbox_screen.dart';
import 'package:pawcare_customer_mobile/features/chat/presentation/conversation_screen.dart';
import 'package:pawcare_customer_mobile/features/notifications/notification_center.dart';
import 'package:pawcare_customer_mobile/features/notifications/presentation/notifications_screen.dart';

http.Response _json(
  Object body, [
  int statusCode = 200,
  Map<String, String> extraHeaders = const {},
]) =>
    http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      statusCode,
      headers: {
        'content-type': 'application/json; charset=utf-8',
        ...extraHeaders,
      },
    );

void main() {
  setUp(() {
    NotificationCenter.instance.clearSession();
    ChatSyncController.instance.clearSession();
    NotificationCenter.instance.setAppForeground(true);
    ChatSyncController.instance.setAppForeground(true);
  });

  tearDown(() {
    NotificationCenter.instance.clearSession();
    ChatSyncController.instance.clearSession();
  });

  testWidgets(
      'two unread notifications -> bell open -> Back -> reopen -> Account open -> zero without Back error',
      (tester) async {
    final notifications = <Map<String, dynamic>>[
      {
        'id': 1,
        'title': 'Lịch hẹn đã duyệt',
        'content': 'Booking #101 đã được cập nhật: CONFIRMED',
        'reference_type': 'BOOKING',
        'reference_id': 101,
        'is_read': false,
        'created_at': '2026-12-02T20:00:00',
      },
      {
        'id': 2,
        'title': 'Tin nhắn mới',
        'content': 'Bạn có một tin nhắn mới về lịch hẹn.',
        'reference_type': 'CONVERSATION',
        'reference_id': 202,
        'is_read': false,
        'created_at': '2026-12-02T20:05:00',
      },
    ];
    final readCalls = <int>[];

    final api = PawCareApi(
      baseUrl: 'http://pawcare.test/api/v1',
      client: MockClient((request) async {
        final path = request.url.path;
        if (path.endsWith('/notifications') && request.method == 'GET') {
          final unread =
              notifications.where((n) => n['is_read'] != true).length;
          return _json(notifications, 200, {'X-Unread-Count': '$unread'});
        }
        if (path.endsWith('/notifications/1/read') && request.method == 'PUT') {
          readCalls.add(1);
          notifications[0]['is_read'] = true;
          final unread =
              notifications.where((n) => n['is_read'] != true).length;
          return _json({'success': true, 'id': 1, 'unreadCount': unread});
        }
        if (path.endsWith('/notifications/2/read') && request.method == 'PUT') {
          readCalls.add(2);
          notifications[1]['is_read'] = true;
          final unread =
              notifications.where((n) => n['is_read'] != true).length;
          return _json({'success': true, 'id': 2, 'unreadCount': unread});
        }
        if (path.endsWith('/bookings') && request.method == 'GET') {
          return _json([
            {
              'id': 101,
              'status': 'CONFIRMED',
              'booking_start': '2026-12-10T09:00:00',
              'service_name': 'Tắm & Spa cao cấp',
              'provider_name': 'PawCare Spa',
              'estimated_price': 180000,
            },
          ]);
        }
        if (path.endsWith('/conversations') && request.method == 'GET') {
          return _json([
            {
              'id': 202,
              'provider_name': 'PawCare Spa',
              'last_message': 'Hẹn gặp bé nhé!',
              'unread_count': 0,
            },
          ], 200, {
            'X-Unread-Count': '0',
          });
        }
        if (path.endsWith('/conversations/202/messages') &&
            request.method == 'GET') {
          return _json([
            {
              'id': 500,
              'conversation_id': 202,
              'sender_profile_id': 9,
              'content': 'Hẹn gặp bé nhé!',
              'sent_at': '2026-12-02T20:05:00',
            },
          ]);
        }
        if (path.endsWith('/conversations/202/read') &&
            request.method == 'POST') {
          return _json({
            'success': true,
            'conversationId': 202,
            'lastReadMessageId': 500,
            'unreadCount': 0,
            'totalUnreadCount': 0,
          });
        }
        return _json([]);
      }),
    )..useToken('token-customer-10');
    addTearDown(api.close);

    const session = AuthSession(
      accessToken: 'token-customer-10',
      refreshToken: 'refresh-10',
      profile: {'id': 10, 'fullName': 'Nguyễn Hải An', 'email': 'an@test.vn'},
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: CustomerShell(
          api: api,
          session: session,
          darkMode: false,
          onThemeChanged: (_) {},
          onProfileUpdated: (_) {},
          onLogout: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(InboxUnreadCounts.notifications.value, 2);

    // 1. Open Home bell sheet and tap notification #1 -> opens BookingDetailScreen #101.
    await tester.tap(find.byTooltip('Thông báo'));
    await tester.pumpAndSettle();
    expect(find.text('Lịch hẹn đã duyệt'), findsOneWidget);
    expect(find.text('Tin nhắn mới'), findsOneWidget);

    await tester.tap(find.text('Lịch hẹn đã duyệt'));
    await tester.pumpAndSettle();

    expect(find.text('Chi tiết lịch hẹn'), findsOneWidget);
    expect(find.text('Tắm & Spa cao cấp'), findsOneWidget);
    expect(InboxUnreadCounts.notifications.value, 1);
    expect(readCalls, [1]);

    // 2. Back to Home -> no error SnackBar, count stays 1.
    await tester.tap(find.byTooltip('Quay lại'));
    await tester.pumpAndSettle();
    expect(find.text('Không thể hoàn tất yêu cầu. Vui lòng thử lại.'),
        findsNothing);
    expect(InboxUnreadCounts.notifications.value, 1);

    // 3. Reopen same notification #1 from Home bell -> count stays 1, no duplicate PUT.
    await tester.tap(find.byTooltip('Thông báo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Lịch hẹn đã duyệt'));
    await tester.pumpAndSettle();
    expect(InboxUnreadCounts.notifications.value, 1);
    expect(readCalls, [1]);
    await tester.tap(find.byTooltip('Quay lại'));
    await tester.pumpAndSettle();

    // 4. Go to Account tab -> verify badge shows 1 -> open NotificationsScreen -> open #2.
    await tester.tap(find.text('Tài khoản'));
    await tester.pumpAndSettle();

    await tester.drag(find.byType(ListView).last, const Offset(0, -520));
    await tester.pumpAndSettle();

    final notifTile = find.text('Thông báo & nhắc lịch');
    expect(notifTile, findsOneWidget);
    expect(find.text('1'), findsOneWidget);

    await tester.tap(notifTile);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Tin nhắn mới'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Hẹn gặp bé nhé!'), findsOneWidget);
    expect(InboxUnreadCounts.notifications.value, 0);
    expect(readCalls, [1, 2]);

    // 5. Back to NotificationsScreen -> list preserved, no error SnackBar, count is 0.
    await tester.pageBack();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Không thể hoàn tất yêu cầu. Vui lòng thử lại.'),
        findsNothing);
    expect(find.text('Lịch hẹn đã duyệt'), findsOneWidget);
    expect(find.text('Tin nhắn mới'), findsOneWidget);
    expect(InboxUnreadCounts.notifications.value, 0);

    // Back to Account -> badge is gone (0 unread).
    await tester.tap(find.byTooltip('Quay lại'));
    await tester.pumpAndSettle();
    expect(InboxUnreadCounts.notifications.value, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'authoritative unread count stays exact when sheet only loads 8 items and rolls back on PUT failure with retry',
      (tester) async {
    var shouldFailMarkRead = true;
    var serverUnread = 12;
    final pageItems = List.generate(
      8,
      (i) => <String, dynamic>{
        'id': i + 1,
        'title': 'Thông báo #${i + 1}',
        'content': 'Nội dung ${i + 1}',
        'is_read': false,
        'created_at': '2026-12-02T20:00:00',
      },
    );

    final api = PawCareApi(
      baseUrl: 'http://pawcare.test/api/v1',
      client: MockClient((request) async {
        final path = request.url.path;
        if (path.endsWith('/notifications') && request.method == 'GET') {
          return _json(pageItems, 200, {
            'X-Unread-Count': '$serverUnread',
            'X-Page': '0',
            'X-Page-Size': '8',
          });
        }
        if (path.endsWith('/notifications/1/read') && request.method == 'PUT') {
          if (shouldFailMarkRead) {
            return _json({'error': 'Lỗi máy chủ tạm thời'}, 500);
          }
          pageItems[0]['is_read'] = true;
          serverUnread = 11;
          return _json({'success': true, 'id': 1, 'unreadCount': 11});
        }
        return _json([]);
      }),
    )..useToken('tok-1');
    addTearDown(api.close);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: NotificationsScreen(api: api),
      ),
    );
    await tester.pumpAndSettle();

    expect(InboxUnreadCounts.notifications.value, 12);

    // First attempt fails -> rolls back to 12 and offers 'Thử lại'.
    await tester.tap(find.text('Thông báo #1'));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(InboxUnreadCounts.notifications.value, 12);
    expect(find.text('Thử lại'), findsOneWidget);

    // Retry succeeds -> drops to 11.
    shouldFailMarkRead = false;
    await tester.tap(find.text('Thử lại'));
    await tester.pumpAndSettle();
    expect(InboxUnreadCounts.notifications.value, 11);
  });

  testWidgets(
      'deleted booking or deleted conversation shows notification content and explanation',
      (tester) async {
    final notifications = <Map<String, dynamic>>[
      {
        'id': 11,
        'title': 'Cập nhật lịch hẹn cũ',
        'content': 'Booking #999 đã được cập nhật: CONFIRMED',
        'reference_type': 'BOOKING',
        'reference_id': 999,
        'is_read': true,
        'created_at': '2026-12-01T10:00:00',
      },
      {
        'id': 12,
        'title': 'Tin nhắn từ lịch cũ',
        'content': 'Bạn có một tin nhắn mới về lịch hẹn.',
        'reference_type': 'CONVERSATION',
        'reference_id': 888,
        'is_read': true,
        'created_at': '2026-12-01T11:00:00',
      },
    ];

    final api = PawCareApi(
      baseUrl: 'http://pawcare.test/api/v1',
      client: MockClient((request) async {
        final path = request.url.path;
        if (path.endsWith('/notifications')) {
          return _json(notifications, 200, {'X-Unread-Count': '0'});
        }
        if (path.endsWith('/bookings')) {
          return _json([]); // Booking 999 was deleted
        }
        if (path.endsWith('/conversations/888/messages')) {
          return _json({'error': 'Conversation not found'}, 404);
        }
        return _json([]);
      }),
    )..useToken('tok-del');
    addTearDown(api.close);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: NotificationsScreen(api: api),
      ),
    );
    await tester.pumpAndSettle();

    // Open deleted booking notification.
    await tester.tap(find.text('Cập nhật lịch hẹn cũ'));
    await tester.pumpAndSettle();
    expect(find.text('Cập nhật lịch hẹn cũ'), findsOneWidget);
    expect(find.textContaining('Đã xác nhận'), findsOneWidget);
    expect(
      find.text(
        'Lịch hẹn liên kết với thông báo này không còn tồn tại hoặc đã bị xóa.',
      ),
      findsOneWidget,
    );

    await tester.tap(find.byTooltip('Quay lại'));
    await tester.pumpAndSettle();

    // Open deleted conversation notification.
    await tester.tap(find.text('Tin nhắn từ lịch cũ'));
    await tester.pumpAndSettle();
    expect(find.text('Tin nhắn từ lịch cũ'), findsOneWidget);
    expect(find.text('Bạn có một tin nhắn mới về lịch hẹn.'), findsOneWidget);
    expect(
      find.text(
        'Cuộc trò chuyện liên kết với thông báo này không còn tồn tại hoặc đã bị xóa.',
      ),
      findsOneWidget,
    );
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets(
      'chat: two unread conversations subtract only read conversation, receive live messages, send consecutively without duplicates, and preserve scroll position',
      (tester) async {
    var conv10Unread = 3;
    var conv20Unread = 2;
    var nextServerMsgId = 100;

    final conv10Messages = List.generate(
      30,
      (i) => <String, dynamic>{
        'id': i + 1,
        'conversation_id': 10,
        'sender_profile_id': 9,
        'content': 'Tin cũ #${i + 1}',
        'sent_at': '2026-12-02T19:${(i % 60).toString().padLeft(2, '0')}:00',
      },
    );

    final api = PawCareApi(
      baseUrl: 'http://pawcare.test/api/v1',
      client: MockClient((request) async {
        final path = request.url.path;
        if (path.endsWith('/auth/me')) {
          return _json({'id': 10, 'fullName': 'Customer An'});
        }
        if (path.endsWith('/conversations') && request.method == 'GET') {
          final total = conv10Unread + conv20Unread;
          return _json([
            {
              'id': 10,
              'provider_name': 'Spa Mây',
              'last_message': conv10Messages.last['content'],
              'unread_count': conv10Unread,
              'status': 'OPEN',
            },
            {
              'id': 20,
              'provider_name': 'Phòng khám Sao',
              'last_message': 'Nhắc lịch tiêm',
              'unread_count': conv20Unread,
              'status': 'OPEN',
            },
          ], 200, {
            'X-Unread-Count': '$total',
          });
        }
        if (path.endsWith('/conversations/10/messages') &&
            request.method == 'GET') {
          return _json(conv10Messages);
        }
        if (path.endsWith('/conversations/10/read') &&
            request.method == 'POST') {
          conv10Unread = 0;
          return _json({
            'success': true,
            'conversationId': 10,
            'lastReadMessageId': conv10Messages.last['id'],
            'unreadCount': 0,
            'totalUnreadCount': conv10Unread + conv20Unread,
          });
        }
        if (path.endsWith('/conversations/10/messages') &&
            request.method == 'POST') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final created = <String, dynamic>{
            'id': ++nextServerMsgId,
            'conversation_id': 10,
            'sender_profile_id': 10,
            'client_message_id': body['clientMessageId'],
            'clientMessageId': body['clientMessageId'],
            'content': body['content'],
            'sent_at': '2026-12-02T20:10:00',
          };
          conv10Messages.add(created);
          return _json(created);
        }
        return _json([]);
      }),
    )..useToken('tok-chat');
    addTearDown(api.close);

    ChatSyncController.instance.bindSession(
      api: api,
      profile: const {'id': 10, 'fullName': 'Customer An'},
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: ChatInboxScreen(api: api),
      ),
    );
    await tester.pumpAndSettle();

    // Initially 3 + 2 = 5 incoming unread messages.
    expect(InboxUnreadCounts.chatMessages.value, 5);
    expect(find.text('3'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);

    // Open Conversation 10 -> subtracts ONLY Conversation 10's 3 messages -> 2 left.
    await tester.tap(find.text('Spa Mây'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(InboxUnreadCounts.chatMessages.value, 2);
    expect(find.text('Tin cũ #30'), findsOneWidget);

    // Consecutive sends ("gửi liên tiếp"): send two messages back-to-back.
    await tester.enterText(find.byType(TextField), 'Xin chào shop 1');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.send_rounded));
    await tester.pump();

    await tester.enterText(find.byType(TextField), 'Cho mình hỏi lịch tắm 2');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.send_rounded));
    await tester.pump(const Duration(milliseconds: 200));

    // Self-sent messages do NOT increment unread count and are not duplicated after poll.
    await tester.pump(const Duration(seconds: 4));
    expect(find.text('Xin chào shop 1'), findsOneWidget);
    expect(find.text('Cho mình hỏi lịch tắm 2'), findsOneWidget);
    expect(InboxUnreadCounts.chatMessages.value, 2);

    // Live incoming message appears while viewing ConversationScreen (within 3s poll).
    conv10Messages.add({
      'id': ++nextServerMsgId,
      'conversation_id': 10,
      'sender_profile_id': 9,
      'content': 'Shop xác nhận còn lịch lúc 15h nhé!',
      'sent_at': '2026-12-02T20:11:00',
    });
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Shop xác nhận còn lịch lúc 15h nhé!'), findsOneWidget);

    // Scroll up to read older messages -> incoming message must NOT yank scroll offset.
    final scrollable = tester.state<ScrollableState>(
      find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      ),
    );
    scrollable.position.jumpTo(40.0);
    await tester.pump();
    expect(scrollable.position.pixels, closeTo(40.0, 1.0));

    conv10Messages.add({
      'id': ++nextServerMsgId,
      'conversation_id': 10,
      'sender_profile_id': 9,
      'content': 'Tin mới khi đang đọc tin cũ',
      'sent_at': '2026-12-02T20:12:00',
    });
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 100));
    expect(scrollable.position.pixels, closeTo(40.0, 1.0));
  });

  test(
      'account switch cancels previous state and ignores late responses; background stops polling and resume refreshes immediately',
      () async {
    final staleNotifCompleter = Completer<http.Response>();
    final staleChatCompleter = Completer<http.Response>();
    var accountBCalls = 0;

    final api = PawCareApi(
      baseUrl: 'http://pawcare.test/api/v1',
      client: MockClient((request) async {
        final auth = request.headers['Authorization'] ?? '';
        if (auth.contains('token-A')) {
          if (request.url.path.endsWith('/notifications')) {
            return staleNotifCompleter.future;
          }
          if (request.url.path.endsWith('/conversations')) {
            return staleChatCompleter.future;
          }
        }
        if (auth.contains('token-B')) {
          accountBCalls++;
          if (request.url.path.endsWith('/notifications')) {
            return _json([
              {'id': 50, 'title': 'Của B', 'is_read': false},
            ], 200, {
              'X-Unread-Count': '1',
            });
          }
          if (request.url.path.endsWith('/conversations')) {
            return _json([
              {'id': 60, 'provider_name': 'Shop B', 'unread_count': 2},
            ], 200, {
              'X-Unread-Count': '2',
            });
          }
        }
        return _json([]);
      }),
    );
    addTearDown(api.close);

    // Bind Account A and start slow in-flight requests.
    api.useToken('token-A');
    NotificationCenter.instance
        .startForegroundPolling(api, profile: const {'id': 1});
    ChatSyncController.instance
        .startForegroundPolling(api, profile: const {'id': 1});
    NotificationCenter.instance.unreadCount.value = 9;
    ChatSyncController.instance.unreadCount.value = 7;

    // Switch immediately to Account B -> counts clear immediately to 0, then load B's data.
    NotificationCenter.instance.clearSession();
    ChatSyncController.instance.clearSession();
    expect(InboxUnreadCounts.notifications.value, 0);
    expect(InboxUnreadCounts.chatMessages.value, 0);

    api.useToken('token-B');
    NotificationCenter.instance.bindSession(api: api, profile: const {'id': 2});
    ChatSyncController.instance.bindSession(api: api, profile: const {'id': 2});
    await NotificationCenter.instance.refresh();
    await ChatSyncController.instance.refreshInbox();

    expect(InboxUnreadCounts.notifications.value, 1);
    expect(InboxUnreadCounts.chatMessages.value, 2);

    // Now Account A's late responses arrive -> MUST NOT overwrite Account B!
    staleNotifCompleter.complete(
      _json([
        {'id': 1, 'title': 'Của A', 'is_read': false},
      ], 200, {
        'X-Unread-Count': '99',
      }),
    );
    staleChatCompleter.complete(
      _json([
        {'id': 2, 'provider_name': 'Shop A', 'unread_count': 88},
      ], 200, {
        'X-Unread-Count': '88',
      }),
    );
    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(InboxUnreadCounts.notifications.value, 1);
    expect(InboxUnreadCounts.chatMessages.value, 2);
    expect(NotificationCenter.instance.state.value.items.single['title'],
        'Của B');

    // Backgrounding stops polling; resuming triggers immediate refresh.
    final beforePauseCalls = accountBCalls;
    NotificationCenter.instance.setAppForeground(false);
    ChatSyncController.instance.setAppForeground(false);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(accountBCalls, beforePauseCalls);

    NotificationCenter.instance.setAppForeground(true);
    ChatSyncController.instance.setAppForeground(true);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(accountBCalls, greaterThan(beforePauseCalls));

    NotificationCenter.instance.stopForegroundPolling();
    ChatSyncController.instance.stopForegroundPolling();
  });

  testWidgets(
      'overlapping send and poll merge by clientMessageId and id without duplicating bubbles',
      (tester) async {
    final sendCompleter = Completer<http.Response>();
    String? inFlightClientId;
    final serverMessages = <Map<String, dynamic>>[];

    final api = PawCareApi(
      baseUrl: 'http://pawcare.test/api/v1',
      client: MockClient((request) async {
        final path = request.url.path;
        if (path.endsWith('/auth/me')) {
          return _json({'id': 10});
        }
        if (path.endsWith('/conversations/7/messages') &&
            request.method == 'GET') {
          return _json(serverMessages);
        }
        if (path.endsWith('/conversations/7/read')) {
          return _json({'success': true, 'totalUnreadCount': 0});
        }
        if (path.endsWith('/conversations/7/messages') &&
            request.method == 'POST') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          inFlightClientId = '${body['clientMessageId']}';
          // Simulate DB commit visible to concurrent GET poll BEFORE POST response returns.
          serverMessages.add({
            'id': 701,
            'conversation_id': 7,
            'sender_profile_id': 10,
            'client_message_id': inFlightClientId,
            'clientMessageId': inFlightClientId,
            'content': body['content'],
            'sent_at': '2026-12-02T21:00:00',
          });
          return sendCompleter.future;
        }
        return _json([]);
      }),
    )..useToken('tok-overlap');
    addTearDown(api.close);

    ChatSyncController.instance
        .bindSession(api: api, profile: const {'id': 10});

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: ConversationScreen(
          api: api,
          conversation: const {'id': 7, 'provider_name': 'Spa Test'},
          pollInterval: const Duration(seconds: 1),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    await tester.enterText(find.byType(TextField), 'Tin gửi trùng nhịp poll');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.send_rounded));
    await tester.pump();

    // Poll fires while POST is still awaiting sendCompleter!
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Tin gửi trùng nhịp poll'), findsOneWidget);

    // Now POST finishes too -> still exactly one bubble!
    sendCompleter.complete(_json(serverMessages.single));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Tin gửi trùng nhịp poll'), findsOneWidget);
  });
}
