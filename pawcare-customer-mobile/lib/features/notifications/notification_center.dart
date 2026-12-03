import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';

import '../../core/network/api_messages.dart';
import '../../core/network/pawcare_api.dart';
import '../../core/state/customer_data_refresh.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/app_formatters.dart';
import '../../core/widgets/ui.dart';
import '../activity/presentation/activity_screen.dart';
import '../activity/presentation/booking_detail_screen.dart';
import '../chat/presentation/conversation_screen.dart';
import '../disputes/presentation/dispute_correspondence_screen.dart';
import '../wallet/presentation/wallet_screen.dart';

@immutable
class NotificationFeedState {
  const NotificationFeedState({
    this.items = const [],
    this.loading = false,
    this.loadingMore = false,
    this.initialized = false,
    this.hasMore = false,
    this.loadedPageSize = 0,
    this.nextPage = 0,
    this.error,
  });

  final List<Map<String, dynamic>> items;
  final bool loading;
  final bool loadingMore;
  final bool initialized;
  final bool hasMore;
  final int loadedPageSize;
  final int nextPage;
  final Object? error;

  NotificationFeedState copyWith({
    List<Map<String, dynamic>>? items,
    bool? loading,
    bool? loadingMore,
    bool? initialized,
    bool? hasMore,
    int? loadedPageSize,
    int? nextPage,
    Object? error,
    bool clearError = false,
  }) =>
      NotificationFeedState(
        items: items ?? this.items,
        loading: loading ?? this.loading,
        loadingMore: loadingMore ?? this.loadingMore,
        initialized: initialized ?? this.initialized,
        hasMore: hasMore ?? this.hasMore,
        loadedPageSize: loadedPageSize ?? this.loadedPageSize,
        nextPage: nextPage ?? this.nextPage,
        error: clearError ? null : (error ?? this.error),
      );
}

class NotificationCenter {
  NotificationCenter({this.pollInterval = const Duration(seconds: 15)}) {
    _notificationsVersion =
        CustomerDataRefresh.instance.version(CustomerResource.notifications);
    CustomerDataRefresh.instance.addListener(_onCustomerDataInvalidated);
  }

  static final NotificationCenter instance = NotificationCenter();

  final Duration pollInterval;

  /// Authoritative count of unread notifications for the active logged-in
  /// Customer account.
  final ValueNotifier<int> unreadCount = ValueNotifier<int>(0);

  /// Shared notification list state for Home sheet and Account screen.
  final ValueNotifier<NotificationFeedState> state =
      ValueNotifier<NotificationFeedState>(const NotificationFeedState());

  int _epoch = 0;
  String? _accountKey;
  PawCareApi? _api;
  Timer? _pollTimer;
  Future<void>? _refreshInFlight;
  int _pollSubscribers = 0;
  bool _foreground = true;
  bool _markingAll = false;
  bool _navigating = false;
  late int _notificationsVersion;
  final Set<int> _markingReadIds = <int>{};

  int get sessionEpoch => _epoch;

  static bool isUnread(Map<String, dynamic> item) {
    final raw = item['is_read'] ?? item['isRead'];
    return raw != true && raw != 1 && raw != '1' && raw != 'true';
  }

  static int? itemId(Map<String, dynamic> item) =>
      _tryInt(item['id'] ?? item['notification_id']);

  static int? _tryInt(Object? value) {
    if (value == null) {
      return null;
    }
    if (value is num) {
      return value.toInt();
    }
    return int.tryParse('$value');
  }

  static String _computeAccountKey(
    PawCareApi api, {
    Map<String, dynamic>? profile,
  }) {
    final profileId = _tryInt(profile?['id'] ?? profile?['profileId']);
    if (profileId != null) {
      return 'profile:$profileId';
    }
    final email = '${profile?['email'] ?? ''}'.trim().toLowerCase();
    if (email.isNotEmpty) {
      return 'email:$email';
    }
    final token = api.currentAccessToken ?? '';
    return 'api:${identityHashCode(api)}:token:$token';
  }

  void _onCustomerDataInvalidated() {
    final nextVersion =
        CustomerDataRefresh.instance.version(CustomerResource.notifications);
    if (nextVersion != _notificationsVersion) {
      _notificationsVersion = nextVersion;
      if (_api != null && _foreground) {
        unawaited(refresh(silent: true));
      }
    }
  }

  void bindSession({
    required PawCareApi api,
    Map<String, dynamic>? profile,
  }) {
    final nextKey = _computeAccountKey(api, profile: profile);
    final apiChanged = !identical(_api, api);
    final keyChanged = _accountKey != null && _accountKey != nextKey;
    final upgradingAnonymousSameApi = !apiChanged &&
        _accountKey != null &&
        _accountKey!.startsWith('api:') &&
        !nextKey.startsWith('api:');

    if (upgradingAnonymousSameApi) {
      _accountKey = nextKey;
      return;
    }

    if (apiChanged || keyChanged || _accountKey == null) {
      _api?.connectionRestored.removeListener(_onConnectionRestored);
      _epoch++;
      _pollTimer?.cancel();
      _pollTimer = null;
      _refreshInFlight = null;
      _markingReadIds.clear();
      _markingAll = false;
      _navigating = false;
      _api = api;
      _accountKey = nextKey;
      unreadCount.value = 0;
      state.value = const NotificationFeedState();
      api.connectionRestored.addListener(_onConnectionRestored);
      if (_foreground && _pollSubscribers > 0) {
        unawaited(refresh(silent: true));
        _scheduleNextPoll();
      }
    }
  }

  void ensureBound(PawCareApi api, {Map<String, dynamic>? profile}) {
    if (!identical(_api, api) || _accountKey == null) {
      bindSession(api: api, profile: profile);
      return;
    }
    if (profile != null) {
      bindSession(api: api, profile: profile);
      return;
    }
    if (_accountKey!.startsWith('api:')) {
      final expected = _computeAccountKey(api);
      if (_accountKey != expected) {
        bindSession(api: api);
      }
    }
  }

  void clearSession() {
    _api?.connectionRestored.removeListener(_onConnectionRestored);
    _epoch++;
    _pollTimer?.cancel();
    _pollTimer = null;
    _refreshInFlight = null;
    _markingReadIds.clear();
    _markingAll = false;
    _navigating = false;
    _api = null;
    _accountKey = null;
    unreadCount.value = 0;
    state.value = const NotificationFeedState();
  }

  void startForegroundPolling(PawCareApi api, {Map<String, dynamic>? profile}) {
    ensureBound(api, profile: profile);
    _pollSubscribers++;
    if (_foreground) {
      unawaited(refresh(silent: state.value.initialized));
      _scheduleNextPoll();
    }
  }

  void stopForegroundPolling() {
    if (_pollSubscribers > 0) {
      _pollSubscribers--;
    }
    if (_pollSubscribers == 0) {
      _pollTimer?.cancel();
      _pollTimer = null;
    }
  }

  void setAppForeground(bool foreground) {
    if (_foreground == foreground) {
      return;
    }
    _foreground = foreground;
    if (!foreground) {
      _pollTimer?.cancel();
      _pollTimer = null;
      return;
    }
    if (_api != null && _pollSubscribers > 0) {
      unawaited(refresh(silent: true));
      _scheduleNextPoll();
    }
  }

  void _onConnectionRestored() {
    if (_foreground && _api != null) {
      unawaited(refresh(silent: true));
      if (_pollSubscribers > 0) {
        _scheduleNextPoll();
      }
    }
  }

  void _scheduleNextPoll() {
    _pollTimer?.cancel();
    if (!_foreground || _pollSubscribers <= 0 || _api == null) {
      return;
    }
    final scheduledEpoch = _epoch;
    _pollTimer = Timer(pollInterval, () async {
      if (scheduledEpoch != _epoch || !_foreground || _pollSubscribers <= 0) {
        return;
      }
      await refresh(silent: true);
      if (scheduledEpoch == _epoch && _foreground && _pollSubscribers > 0) {
        _scheduleNextPoll();
      }
    });
  }

  Future<void> ensureLoaded(
    PawCareApi api, {
    int pageSize = 20,
    Map<String, dynamic>? profile,
  }) async {
    ensureBound(api, profile: profile);
    final current = state.value;
    if (!current.initialized) {
      await refresh(silent: false, pageSize: pageSize);
      return;
    }
    if (pageSize > current.loadedPageSize && current.hasMore) {
      await refresh(silent: true, pageSize: pageSize);
    }
  }

  Future<void> refresh({bool silent = false, int pageSize = 20}) {
    final api = _api;
    if (api == null) {
      return Future<void>.value();
    }
    if (_refreshInFlight != null) {
      return _refreshInFlight!;
    }

    final epoch = _epoch;
    final current = state.value;
    final effectiveSize = max(pageSize, max(1, current.loadedPageSize));

    if (!silent && !current.initialized) {
      state.value = current.copyWith(loading: true, clearError: true);
    } else if (!silent && current.error != null) {
      state.value = current.copyWith(clearError: true);
    }

    final future = () async {
      try {
        final res = await api
            .listWithHeaders('/notifications?page=0&size=$effectiveSize');
        if (epoch != _epoch) {
          return;
        }
        final fetched = res.data;
        final authoritativeUnread = await _resolveAuthoritativeUnread(
          api: api,
          epoch: epoch,
          response: res,
          requestedSize: effectiveSize,
        );
        if (epoch != _epoch) {
          return;
        }

        final merged = _mergePreservingOptimistic(
          existing: state.value.items,
          incomingFirstPage: fetched,
        );
        final paginatedByServer = res.headers.containsKey('x-page-size') ||
            fetched.length == effectiveSize;

        unreadCount.value = authoritativeUnread;
        state.value = NotificationFeedState(
          items: merged,
          loading: false,
          loadingMore: false,
          initialized: true,
          hasMore: paginatedByServer && fetched.length >= effectiveSize,
          loadedPageSize: max(effectiveSize, merged.length),
          nextPage: 1,
        );
      } catch (error) {
        if (epoch != _epoch) {
          return;
        }
        final prev = state.value;
        if (!silent || !prev.initialized) {
          state.value = prev.copyWith(
            loading: false,
            loadingMore: false,
            error: error,
          );
        }
      }
    }();

    _refreshInFlight = future.whenComplete(() {
      if (epoch == _epoch) {
        _refreshInFlight = null;
      }
    });
    return _refreshInFlight!;
  }

  Future<void> loadMore({int pageSize = 20}) async {
    final api = _api;
    final current = state.value;
    if (api == null ||
        !current.initialized ||
        !current.hasMore ||
        current.loadingMore ||
        _refreshInFlight != null) {
      return;
    }
    final epoch = _epoch;
    final page = current.nextPage;
    state.value = current.copyWith(loadingMore: true);
    try {
      final res = await api
          .listWithHeaders('/notifications?page=$page&size=$pageSize');
      if (epoch != _epoch) {
        return;
      }
      final headerUnread = res.intHeader('x-unread-count');
      if (headerUnread != null && _markingReadIds.isEmpty && !_markingAll) {
        unreadCount.value = max(0, headerUnread);
      }
      final batch = res.data;
      final byId = <int, Map<String, dynamic>>{};
      final combined = <Map<String, dynamic>>[];
      for (final row in [...state.value.items, ...batch]) {
        final normalized = _applyInFlightReadMask(row);
        final id = itemId(normalized);
        if (id != null) {
          if (byId.containsKey(id)) {
            continue;
          }
          byId[id] = normalized;
        }
        combined.add(normalized);
      }
      state.value = state.value.copyWith(
        items: combined,
        loadingMore: false,
        hasMore: batch.length >= pageSize,
        nextPage: page + 1,
      );
    } catch (_) {
      if (epoch == _epoch) {
        state.value = state.value.copyWith(loadingMore: false);
      }
    }
  }

  Future<int> _resolveAuthoritativeUnread({
    required PawCareApi api,
    required int epoch,
    required PawCareApiResponse<List<Map<String, dynamic>>> response,
    required int requestedSize,
  }) async {
    if (_markingAll) {
      return 0;
    }
    final rows = response.data;
    final inFlightUnreadOnServer = rows.where((row) {
      final id = itemId(row);
      return id != null && _markingReadIds.contains(id) && isUnread(row);
    }).length;

    final headerUnread = response.intHeader('x-unread-count');
    if (headerUnread != null) {
      return max(0, headerUnread - inFlightUnreadOnServer);
    }

    // When the returned count is smaller than requestedSize (or larger because
    // a legacy unpaginated server returned everything), rows contains all items.
    if (rows.length != requestedSize) {
      return max(
        0,
        rows.where(isUnread).length - inFlightUnreadOnServer,
      );
    }

    // Response length equals requestedSize without X-Unread-Count header:
    // check dedicated unread-count endpoint, then fall back to full list.
    try {
      final summary = await api.get('/notifications/unread-count');
      if (epoch != _epoch) {
        return 0;
      }
      if (summary is Map && summary['unreadCount'] != null) {
        final count = _tryInt(summary['unreadCount']);
        if (count != null) {
          return max(0, count - inFlightUnreadOnServer);
        }
      }
    } on PawCareApiException catch (error) {
      if (error.statusCode != 404) {
        rethrow;
      }
    } catch (_) {}

    try {
      final all = await api.list('/notifications');
      if (epoch != _epoch) {
        return 0;
      }
      final masked = all.map(_applyInFlightReadMask);
      return masked.where(isUnread).length;
    } catch (_) {
      return max(0, rows.where(isUnread).length - inFlightUnreadOnServer);
    }
  }

  Map<String, dynamic> _applyInFlightReadMask(Map<String, dynamic> row) {
    if (_markingAll) {
      return {...row, 'is_read': true};
    }
    final id = itemId(row);
    if (id != null && _markingReadIds.contains(id)) {
      return {...row, 'is_read': true};
    }
    return Map<String, dynamic>.from(row);
  }

  List<Map<String, dynamic>> _mergePreservingOptimistic({
    required List<Map<String, dynamic>> existing,
    required List<Map<String, dynamic>> incomingFirstPage,
  }) {
    final seenIds = <int>{};
    final result = <Map<String, dynamic>>[];

    for (final raw in incomingFirstPage) {
      final row = _applyInFlightReadMask(raw);
      final id = itemId(row);
      if (id != null) {
        seenIds.add(id);
      }
      result.add(row);
    }

    // Retain any older paginated items already scrolled to in NotificationsScreen.
    for (final old in existing) {
      final id = itemId(old);
      if (id != null && !seenIds.contains(id)) {
        seenIds.add(id);
        result.add(_applyInFlightReadMask(old));
      }
    }
    return result;
  }

  Map<String, dynamic> _canonicalItem(Map<String, dynamic> item) {
    final targetId = itemId(item);
    if (targetId != null) {
      for (final row in state.value.items) {
        if (itemId(row) == targetId) {
          return row;
        }
      }
    }
    return item;
  }

  void _setItemReadState(int id, {required bool read}) {
    final current = state.value;
    var found = false;
    final updated = current.items.map((row) {
      if (itemId(row) == id) {
        found = true;
        return <String, dynamic>{...row, 'is_read': read};
      }
      return row;
    }).toList();
    if (found) {
      state.value = current.copyWith(items: updated);
    }
  }

  /// Marks a single notification read optimistically and persists to the API.
  /// Rapid repeated calls for the same [id] decrement [unreadCount] only once.
  Future<bool> markSingleRead({
    required PawCareApi api,
    required Map<String, dynamic> item,
    ScaffoldMessengerState? messenger,
    VoidCallback? onChanged,
  }) async {
    ensureBound(api);
    final epoch = _epoch;
    final canonical = _canonicalItem(item);
    final id = itemId(canonical);
    if (id == null) {
      return true;
    }
    if (!isUnread(canonical) || _markingReadIds.contains(id) || _markingAll) {
      return true;
    }

    _markingReadIds.add(id);
    _setItemReadState(id, read: true);
    unreadCount.value = max(0, unreadCount.value - 1);
    onChanged?.call();

    try {
      final raw = await api.put('/notifications/$id/read', {});
      if (epoch != _epoch) {
        return false;
      }
      _markingReadIds.remove(id);
      if (raw is Map &&
          raw['unreadCount'] != null &&
          _markingReadIds.isEmpty &&
          !_markingAll) {
        final serverUnread = _tryInt(raw['unreadCount']);
        if (serverUnread != null) {
          unreadCount.value = max(0, serverUnread);
        }
      }
      onChanged?.call();
      return true;
    } catch (error) {
      if (epoch != _epoch) {
        return false;
      }
      _markingReadIds.remove(id);
      // Roll back immediately so UI reflects failure, then reconcile with server.
      _setItemReadState(id, read: false);
      unreadCount.value = unreadCount.value + 1;
      unawaited(refresh(silent: true));
      onChanged?.call();
      if (messenger != null && messenger.mounted) {
        messenger.hideCurrentSnackBar();
        messenger.showSnackBar(
          SnackBar(
            content: Text(ApiMessages.friendly(error)),
            action: SnackBarAction(
              label: 'Thử lại',
              onPressed: () {
                unawaited(
                  markSingleRead(
                    api: api,
                    item: {...canonical, 'is_read': false},
                    messenger: messenger,
                    onChanged: onChanged,
                  ),
                );
              },
            ),
          ),
        );
      }
      return false;
    }
  }

  Future<void> markAllRead({
    required PawCareApi api,
    ScaffoldMessengerState? messenger,
    VoidCallback? onChanged,
  }) async {
    ensureBound(api);
    if (_markingAll) {
      return;
    }
    final epoch = _epoch;
    final prevItems = state.value.items
        .map((row) => Map<String, dynamic>.from(row))
        .toList();
    final prevUnread = unreadCount.value;

    _markingAll = true;
    unreadCount.value = 0;
    state.value = state.value.copyWith(
      items: state.value.items
          .map((row) => <String, dynamic>{...row, 'is_read': true})
          .toList(),
    );
    onChanged?.call();

    try {
      final raw = await api.put('/notifications/read-all', {});
      if (epoch != _epoch) {
        return;
      }
      _markingAll = false;
      _markingReadIds.clear();
      if (raw is Map && raw['unreadCount'] != null) {
        final serverUnread = _tryInt(raw['unreadCount']);
        if (serverUnread != null) {
          unreadCount.value = max(0, serverUnread);
        }
      }
      onChanged?.call();
      if (messenger != null && messenger.mounted) {
        messenger.showSnackBar(
          const SnackBar(content: Text('Đã đánh dấu tất cả là đã đọc.')),
        );
      }
    } catch (error) {
      if (epoch != _epoch) {
        return;
      }
      _markingAll = false;
      state.value = state.value.copyWith(items: prevItems);
      unreadCount.value = prevUnread;
      unawaited(refresh(silent: true));
      onChanged?.call();
      if (messenger != null && messenger.mounted) {
        messenger.showSnackBar(
          SnackBar(
            content: Text(ApiMessages.friendly(error)),
            action: SnackBarAction(
              label: 'Thử lại',
              onPressed: () {
                unawaited(
                  markAllRead(
                    api: api,
                    messenger: messenger,
                    onChanged: onChanged,
                  ),
                );
              },
            ),
          ),
        );
      }
    }
  }

  /// Shared tap handler used by both the Home bell sheet and Account's
  /// [NotificationsScreen].
  Future<void> openNotification({
    required BuildContext context,
    required PawCareApi api,
    required Map<String, dynamic> item,
    NavigatorState? navigator,
    ScaffoldMessengerState? messenger,
    VoidCallback? closeSheet,
    VoidCallback? onChanged,
  }) async {
    ensureBound(api);
    if (_navigating) {
      return;
    }
    _navigating = true;

    final nav = navigator ?? Navigator.of(context);
    final msg = messenger ?? ScaffoldMessenger.maybeOf(context);
    final snapshotItem = Map<String, dynamic>.from(_canonicalItem(item));

    // Optimistically update read state in both lists & badges and persist in background.
    unawaited(
      markSingleRead(
        api: api,
        item: snapshotItem,
        messenger: msg,
        onChanged: onChanged,
      ),
    );

    try {
      closeSheet?.call();
      if (!nav.mounted) {
        return;
      }
      final type =
          '${snapshotItem['reference_type'] ?? snapshotItem['referenceType'] ?? ''}'
              .trim()
              .toUpperCase();
      final refId = _tryInt(
        snapshotItem['reference_id'] ?? snapshotItem['referenceId'],
      );

      if (type == 'BOOKING' && refId != null) {
        await nav.push(
          MaterialPageRoute(
            builder: (_) => BookingDetailScreen(
              api: api,
              bookingId: refId,
              fallbackNotification: snapshotItem,
            ),
          ),
        );
      } else if (type == 'CONVERSATION' && refId != null) {
        await nav.push(
          MaterialPageRoute(
            builder: (_) => ConversationScreen(
              api: api,
              conversation: <String, dynamic>{'id': refId},
              fallbackNotification: snapshotItem,
            ),
          ),
        );
      } else if (type == 'WALLET' ||
          type == 'PAYMENT' ||
          type == 'TOPUP' ||
          type == 'WITHDRAWAL') {
        await nav.push(
          MaterialPageRoute(builder: (_) => WalletScreen(api: api)),
        );
      } else if (type == 'DISPUTE' || type == 'COMPLAINT') {
        if (refId != null) {
          await nav.push(
            MaterialPageRoute(
              builder: (_) => DisputeCorrespondenceScreen(
                api: api,
                complaintId: refId,
                fallbackNotification: snapshotItem,
              ),
            ),
          );
        } else {
          await nav.push(
            MaterialPageRoute(builder: (_) => ActivityScreen(api: api)),
          );
        }
      } else {
        await nav.push(
          MaterialPageRoute(
            builder: (_) => NotificationDetailScreen(
              notification: snapshotItem,
            ),
          ),
        );
      }
    } finally {
      _navigating = false;
    }
  }
}

class NotificationDetailScreen extends StatelessWidget {
  const NotificationDetailScreen({
    super.key,
    required this.notification,
    this.explanation,
  });

  final Map<String, dynamic> notification;
  final String? explanation;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final title = '${notification['title'] ?? 'Thông báo PawCare'}';
    final rawContent =
        '${notification['content'] ?? notification['message'] ?? ''}';
    final content = AppFormatters.replaceRawStatusInNotification(rawContent);
    final time = AppFormatters.relativeTime(
      notification['created_at'] ?? notification['createdAt'],
    );

    return Scaffold(
      backgroundColor: isDark ? AppColors.darkCanvas : AppColors.canvas,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        title: Text(
          'Chi tiết thông báo',
          style: TextStyle(
            fontWeight: FontWeight.w800,
            fontSize: 20,
            letterSpacing: -0.3,
            color: onSurface,
          ),
        ),
      ),
      body: LiquidAmbientBackground(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 40),
          children: [
            LiquidGlassCard(
              radius: 22,
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      color: onSurface,
                    ),
                  ),
                  if (time.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      time,
                      style: TextStyle(
                        fontSize: 12,
                        color: isDark
                            ? const Color(0xFF94A3B8)
                            : const Color(0xFF64748B),
                      ),
                    ),
                  ],
                  if (content.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    Text(
                      content,
                      style: TextStyle(
                        fontSize: 14.5,
                        height: 1.45,
                        color: onSurface,
                      ),
                    ),
                  ],
                  if (explanation != null && explanation!.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppColors.coral.withValues(alpha: .10),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: AppColors.coral.withValues(alpha: .28),
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(
                            Icons.info_outline_rounded,
                            size: 18,
                            color: AppColors.coral,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              explanation!,
                              style: const TextStyle(
                                fontSize: 13,
                                height: 1.35,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
