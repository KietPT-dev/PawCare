import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../../core/network/pawcare_api.dart';

@immutable
class ChatInboxState {
  const ChatInboxState({
    this.items = const [],
    this.loading = false,
    this.initialized = false,
    this.error,
  });

  final List<Map<String, dynamic>> items;
  final bool loading;
  final bool initialized;
  final Object? error;

  ChatInboxState copyWith({
    List<Map<String, dynamic>>? items,
    bool? loading,
    bool? initialized,
    Object? error,
    bool clearError = false,
  }) =>
      ChatInboxState(
        items: items ?? this.items,
        loading: loading ?? this.loading,
        initialized: initialized ?? this.initialized,
        error: clearError ? null : (error ?? this.error),
      );
}

class ChatSyncController {
  ChatSyncController({this.inboxPollInterval = const Duration(seconds: 4)});

  static final ChatSyncController instance = ChatSyncController();

  final Duration inboxPollInterval;

  /// Authoritative count of incoming unread chat messages for the active
  /// logged-in Customer account. Self-sent messages are never counted.
  final ValueNotifier<int> unreadCount = ValueNotifier<int>(0);

  /// Current inbox conversations for the active logged-in Customer account.
  final ValueNotifier<ChatInboxState> inboxState =
      ValueNotifier<ChatInboxState>(const ChatInboxState());

  int _epoch = 0;
  String? _accountKey;
  int? _myProfileId;
  PawCareApi? _api;
  Future<int?>? _meInFlight;
  Future<void>? _inboxInFlight;
  Timer? _inboxTimer;
  bool _foreground = true;
  int _pollSubscribers = 0;
  final Map<int, int> _lastReadByConversation = <int, int>{};

  int get sessionEpoch => _epoch;
  int? get currentProfileId => _myProfileId;

  static int unreadOfRow(Map<String, dynamic>? row) {
    if (row == null) {
      return 0;
    }
    final raw = row['unread_count'] ?? row['unreadCount'];
    if (raw is num) {
      return max(0, raw.toInt());
    }
    return max(0, int.tryParse('$raw') ?? 0);
  }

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

  void bindSession({
    required PawCareApi api,
    Map<String, dynamic>? profile,
  }) {
    final profileId = _tryInt(profile?['id'] ?? profile?['profileId']);
    final nextKey = _computeAccountKey(api, profile: profile);
    final apiChanged = !identical(_api, api);
    final keyChanged = _accountKey != null && _accountKey != nextKey;
    final upgradingAnonymousSameApi = !apiChanged &&
        _accountKey != null &&
        _accountKey!.startsWith('api:') &&
        !nextKey.startsWith('api:') &&
        (_myProfileId == null || _myProfileId == profileId);

    if (upgradingAnonymousSameApi) {
      _accountKey = nextKey;
      _myProfileId = profileId ?? _myProfileId;
      return;
    }

    if (apiChanged || keyChanged || _accountKey == null) {
      _api?.connectionRestored.removeListener(_onConnectionRestored);
      _epoch++;
      _inboxTimer?.cancel();
      _inboxTimer = null;
      _inboxInFlight = null;
      _meInFlight = null;
      _lastReadByConversation.clear();
      _api = api;
      _accountKey = nextKey;
      _myProfileId = profileId;
      unreadCount.value = 0;
      inboxState.value = const ChatInboxState();
      api.connectionRestored.addListener(_onConnectionRestored);
      if (_foreground && _pollSubscribers > 0) {
        unawaited(refreshInbox(silent: true));
        _scheduleNextInboxTick();
      }
      return;
    }

    if (profileId != null && _myProfileId == null) {
      _myProfileId = profileId;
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
    _inboxTimer?.cancel();
    _inboxTimer = null;
    _inboxInFlight = null;
    _meInFlight = null;
    _api = null;
    _accountKey = null;
    _myProfileId = null;
    _lastReadByConversation.clear();
    unreadCount.value = 0;
    inboxState.value = const ChatInboxState();
  }

  void startForegroundPolling(PawCareApi api, {Map<String, dynamic>? profile}) {
    ensureBound(api, profile: profile);
    _pollSubscribers++;
    if (_foreground) {
      unawaited(refreshInbox(silent: inboxState.value.initialized));
      _scheduleNextInboxTick();
    }
  }

  void stopForegroundPolling() {
    if (_pollSubscribers > 0) {
      _pollSubscribers--;
    }
    if (_pollSubscribers == 0) {
      _inboxTimer?.cancel();
      _inboxTimer = null;
    }
  }

  void setAppForeground(bool foreground) {
    if (_foreground == foreground) {
      return;
    }
    _foreground = foreground;
    if (!foreground) {
      _inboxTimer?.cancel();
      _inboxTimer = null;
      return;
    }
    if (_api != null && _pollSubscribers > 0) {
      unawaited(refreshInbox(silent: true));
      _scheduleNextInboxTick();
    }
  }

  void _onConnectionRestored() {
    if (_foreground && _api != null) {
      unawaited(refreshInbox(silent: true));
      if (_pollSubscribers > 0) {
        _scheduleNextInboxTick();
      }
    }
  }

  void _scheduleNextInboxTick() {
    _inboxTimer?.cancel();
    if (!_foreground || _pollSubscribers <= 0 || _api == null) {
      return;
    }
    final scheduledEpoch = _epoch;
    _inboxTimer = Timer(inboxPollInterval, () async {
      if (scheduledEpoch != _epoch || !_foreground || _pollSubscribers <= 0) {
        return;
      }
      await refreshInbox(silent: true);
      if (scheduledEpoch == _epoch && _foreground && _pollSubscribers > 0) {
        _scheduleNextInboxTick();
      }
    });
  }

  Future<int?> ensureCurrentProfileId(PawCareApi api) {
    ensureBound(api);
    if (_myProfileId != null) {
      return Future<int?>.value(_myProfileId);
    }
    if (_meInFlight != null) {
      return _meInFlight!;
    }
    final epoch = _epoch;
    final future = () async {
      try {
        final raw = await api.get('/auth/me');
        if (epoch != _epoch) {
          return null;
        }
        if (raw is Map) {
          final resolved = _tryInt(raw['id'] ?? raw['profileId']);
          if (resolved != null) {
            _myProfileId = resolved;
          }
          return resolved;
        }
      } catch (_) {}
      return _myProfileId;
    }();
    _meInFlight = future.whenComplete(() {
      if (epoch == _epoch) {
        _meInFlight = null;
      }
    });
    return _meInFlight!;
  }

  Map<String, dynamic>? conversationById(int id) {
    for (final row in inboxState.value.items) {
      if (_tryInt(row['id']) == id) {
        return row;
      }
    }
    return null;
  }

  Future<void> refreshInbox({bool silent = false}) {
    final api = _api;
    if (api == null) {
      return Future<void>.value();
    }
    if (_inboxInFlight != null) {
      return _inboxInFlight!;
    }
    final epoch = _epoch;
    final current = inboxState.value;
    if (!silent && !current.initialized) {
      inboxState.value = current.copyWith(loading: true, clearError: true);
    } else if (!silent && current.error != null) {
      inboxState.value = current.copyWith(clearError: true);
    }

    final future = () async {
      try {
        const pageSize = 20;
        final res =
            await api.listWithHeaders('/conversations?page=0&size=$pageSize');
        if (epoch != _epoch) {
          return;
        }
        final rows = res.data;
        final totalUnread =
            await _resolveAuthoritativeUnread(api, epoch, res, pageSize);
        if (epoch != _epoch) {
          return;
        }
        unreadCount.value = totalUnread;
        final prev = inboxState.value;
        if (!prev.initialized ||
            prev.loading ||
            prev.error != null ||
            !_sameInboxList(prev.items, rows)) {
          inboxState.value = ChatInboxState(
            items: rows,
            loading: false,
            initialized: true,
          );
        }
      } catch (error) {
        if (epoch != _epoch) {
          return;
        }
        final prev = inboxState.value;
        if (!silent || !prev.initialized) {
          inboxState.value = ChatInboxState(
            items: prev.items,
            loading: false,
            initialized: prev.initialized,
            error: error,
          );
        }
      }
    }();

    _inboxInFlight = future.whenComplete(() {
      if (epoch == _epoch) {
        _inboxInFlight = null;
      }
    });
    return _inboxInFlight!;
  }

  Future<int> _resolveAuthoritativeUnread(
    PawCareApi api,
    int epoch,
    PawCareApiResponse<List<Map<String, dynamic>>> pageZero,
    int pageSize,
  ) async {
    final headerUnread = pageZero.intHeader('x-unread-count');
    if (headerUnread != null) {
      return max(0, headerUnread);
    }
    final rows = pageZero.data;
    if (rows.length < pageSize) {
      return rows.fold<int>(0, (sum, row) => sum + unreadOfRow(row));
    }
    try {
      final summary = await api.get('/conversations/unread-count');
      if (epoch != _epoch) {
        return 0;
      }
      if (summary is Map && summary['unreadCount'] != null) {
        final parsed = _tryInt(summary['unreadCount']);
        if (parsed != null) {
          return max(0, parsed);
        }
      }
    } on PawCareApiException catch (error) {
      if (error.statusCode != 404) {
        rethrow;
      }
    } catch (_) {}

    // Fallback when talking to an older server without X-Unread-Count and >20 rows.
    var total = 0;
    var page = 0;
    const scanSize = 100;
    while (page < 20) {
      final batch =
          await api.list('/conversations?page=$page&size=$scanSize');
      if (epoch != _epoch) {
        return 0;
      }
      for (final row in batch) {
        total += unreadOfRow(row);
      }
      if (batch.length < scanSize) {
        break;
      }
      page++;
    }
    return max(0, total);
  }

  Future<void> markConversationRead({
    required PawCareApi api,
    required int conversationId,
    required List<Map<String, dynamic>> loadedMessages,
    int? currentUserId,
  }) async {
    ensureBound(api);
    final epoch = _epoch;
    final meId = currentUserId ?? _myProfileId;
    final maxId = _maxMessageId(loadedMessages);
    if (maxId == null) {
      return;
    }

    final existingRow = conversationById(conversationId);
    final previousConvUnread = unreadOfRow(existingRow);
    final prevMarkedId = _lastReadByConversation[conversationId];
    final hasNewUnmarkedIncoming = _hasIncomingAfter(
      loadedMessages,
      afterId: prevMarkedId,
      meId: meId,
    );

    if (prevMarkedId != null &&
        maxId <= prevMarkedId &&
        previousConvUnread == 0 &&
        !hasNewUnmarkedIncoming) {
      return;
    }

    int optimisticDelta = 0;
    if (previousConvUnread > 0) {
      final incomingLoaded = _countIncoming(loadedMessages, meId: meId);
      if (incomingLoaded > 0) {
        optimisticDelta = min(previousConvUnread, incomingLoaded);
        final nextConvUnread = max(0, previousConvUnread - optimisticDelta);
        _updateConversationRow(
          conversationId,
          (row) => {...row, 'unread_count': nextConvUnread},
        );
        unreadCount.value = max(0, unreadCount.value - optimisticDelta);
      }
    }

    try {
      final raw = await api.post('/conversations/$conversationId/read', {
        'lastReadMessageId': maxId,
      });
      if (epoch != _epoch) {
        return;
      }
      _lastReadByConversation[conversationId] =
          max(_lastReadByConversation[conversationId] ?? 0, maxId);
      if (raw is Map) {
        final serverConvUnread = _tryInt(raw['unreadCount']);
        final serverTotalUnread = _tryInt(raw['totalUnreadCount']);
        if (serverConvUnread != null) {
          _updateConversationRow(
            conversationId,
            (row) => {...row, 'unread_count': max(0, serverConvUnread)},
          );
        } else if (previousConvUnread > 0 && optimisticDelta == 0) {
          _updateConversationRow(
            conversationId,
            (row) => {...row, 'unread_count': 0},
          );
        }
        if (serverTotalUnread != null) {
          unreadCount.value = max(0, serverTotalUnread);
          return;
        }
      }
      unawaited(refreshInbox(silent: true));
    } catch (_) {
      if (epoch != _epoch) {
        return;
      }
      if (optimisticDelta > 0) {
        unawaited(refreshInbox(silent: true));
      }
    }
  }

  void recordOutgoingMessage({
    required int conversationId,
    required Map<String, dynamic> message,
  }) {
    final current = inboxState.value;
    if (!current.initialized || current.items.isEmpty) {
      return;
    }
    final idx = current.items
        .indexWhere((row) => _tryInt(row['id']) == conversationId);
    if (idx < 0) {
      unawaited(refreshInbox(silent: true));
      return;
    }
    final updated = Map<String, dynamic>.from(current.items[idx])
      ..['last_message'] = message['content']
      ..['last_message_at'] =
          message['sent_at'] ?? DateTime.now().toIso8601String();
    final nextItems = <Map<String, dynamic>>[
      updated,
      ...current.items.where((row) => _tryInt(row['id']) != conversationId),
    ];
    inboxState.value = current.copyWith(items: nextItems);
  }

  void _updateConversationRow(
    int conversationId,
    Map<String, dynamic> Function(Map<String, dynamic> row) updater,
  ) {
    final current = inboxState.value;
    if (current.items.isEmpty) {
      return;
    }
    var changed = false;
    final nextItems = current.items.map((row) {
      if (_tryInt(row['id']) == conversationId) {
        changed = true;
        return updater(row);
      }
      return row;
    }).toList();
    if (changed) {
      inboxState.value = current.copyWith(items: nextItems);
    }
  }

  static int? _maxMessageId(List<Map<String, dynamic>> messages) {
    int? maxId;
    for (final row in messages) {
      final id = _tryInt(row['id']);
      if (id != null && (maxId == null || id > maxId)) {
        maxId = id;
      }
    }
    return maxId;
  }

  static int _countIncoming(
    List<Map<String, dynamic>> messages, {
    required int? meId,
  }) {
    var count = 0;
    for (final row in messages) {
      final senderId =
          _tryInt(row['sender_profile_id'] ?? row['senderProfileId']);
      if (meId == null || senderId != meId) {
        count++;
      }
    }
    return count;
  }

  static bool _hasIncomingAfter(
    List<Map<String, dynamic>> messages, {
    required int? afterId,
    required int? meId,
  }) {
    for (final row in messages) {
      final id = _tryInt(row['id']);
      if (id == null) {
        continue;
      }
      if (afterId != null && id <= afterId) {
        continue;
      }
      final senderId =
          _tryInt(row['sender_profile_id'] ?? row['senderProfileId']);
      if (meId == null || senderId != meId) {
        return true;
      }
    }
    return false;
  }

  static bool _sameInboxList(
    List<Map<String, dynamic>> a,
    List<Map<String, dynamic>> b,
  ) {
    if (identical(a, b)) {
      return true;
    }
    if (a.length != b.length) {
      return false;
    }
    for (var i = 0; i < a.length; i++) {
      final x = a[i];
      final y = b[i];
      if ('${x['id']}' != '${y['id']}' ||
          '${x['last_message']}' != '${y['last_message']}' ||
          '${x['last_message_at']}' != '${y['last_message_at']}' ||
          unreadOfRow(x) != unreadOfRow(y) ||
          '${x['status']}' != '${y['status']}') {
        return false;
      }
    }
    return true;
  }
}
