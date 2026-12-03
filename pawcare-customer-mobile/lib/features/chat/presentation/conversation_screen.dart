import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';

import '../../../core/network/api_messages.dart';
import '../../../core/network/pawcare_api.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/app_formatters.dart';
import '../../../core/widgets/ui.dart';
import '../chat_sync_controller.dart';

Future<void> openDirectConversation(
  BuildContext context,
  PawCareApi api,
  int providerId,
) async {
  try {
    final raw = await api.post('/providers/$providerId/conversation', {});
    if (!context.mounted) {
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ConversationScreen(
          api: api,
          conversation: Map<String, dynamic>.from(raw as Map),
        ),
      ),
    );
  } catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            ApiMessages.friendly(
              error,
              fallback: 'Chưa thể mở cuộc trò chuyện với cơ sở.',
            ),
          ),
        ),
      );
    }
  }
}

class ConversationScreen extends StatefulWidget {
  const ConversationScreen({
    super.key,
    required this.api,
    required this.conversation,
    this.fallbackNotification,
    this.pollInterval = const Duration(seconds: 3),
  });

  final PawCareApi api;
  final Map<String, dynamic> conversation;
  final Map<String, dynamic>? fallbackNotification;
  final Duration pollInterval;

  @override
  State<ConversationScreen> createState() => _ConversationScreenState();
}

class _ConversationScreenState extends State<ConversationScreen>
    with WidgetsBindingObserver {
  static const int _pageSize = 50;

  final TextEditingController _text = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final ValueNotifier<bool> _canSend = ValueNotifier<bool>(false);

  final List<Map<String, dynamic>> _serverMessages = <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> _pending = <Map<String, dynamic>>[];

  late final int _boundEpoch;
  Timer? _pollTimer;
  Future<void>? _syncInFlight;
  Future<void> _sendChain = Future<void>.value();

  bool _initialLoading = true;
  bool _deletedTarget = false;
  bool _hasMoreOlder = false;
  bool _loadingOlder = false;
  bool _foreground = true;
  bool _didInitialScroll = false;
  Object? _loadError;
  int? _meId;

  int get _id => int.tryParse('${widget.conversation['id']}') ?? 0;

  bool get _isSessionValid =>
      mounted && _boundEpoch == ChatSyncController.instance.sessionEpoch;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ChatSyncController.instance.ensureBound(widget.api);
    _boundEpoch = ChatSyncController.instance.sessionEpoch;
    _meId = ChatSyncController.instance.currentProfileId ??
        int.tryParse('${widget.conversation['customer_profile_id'] ?? ''}');
    _text.addListener(_onComposerChanged);
    _scrollController.addListener(_onScroll);
    widget.api.connectionRestored.addListener(_onConnectionRestored);

    if (_meId == null) {
      ChatSyncController.instance
          .ensureCurrentProfileId(widget.api)
          .then((resolved) {
        if (_isSessionValid && resolved != null && _meId != resolved) {
          setState(() => _meId = resolved);
        }
      });
    }

    _syncLatest(silent: false);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.api.connectionRestored.removeListener(_onConnectionRestored);
    _pollTimer?.cancel();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _text.removeListener(_onComposerChanged);
    _text.dispose();
    _canSend.dispose();
    super.dispose();
  }

  void _onComposerChanged() {
    final hasText = _text.text.trim().isNotEmpty;
    if (_canSend.value != hasText) {
      _canSend.value = hasText;
    }
  }

  void _onConnectionRestored() {
    if (_isSessionValid && _foreground && !_deletedTarget) {
      unawaited(_syncLatest(silent: true));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _foreground = true;
      if (_isSessionValid && !_deletedTarget) {
        unawaited(_syncLatest(silent: true));
      }
      return;
    }
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _foreground = false;
      _pollTimer?.cancel();
      _pollTimer = null;
    }
  }

  void _scheduleNextPoll() {
    _pollTimer?.cancel();
    if (!_isSessionValid || !_foreground || _deletedTarget || _id <= 0) {
      return;
    }
    _pollTimer = Timer(widget.pollInterval, () {
      if (_isSessionValid && _foreground && !_deletedTarget) {
        unawaited(_syncLatest(silent: true));
      }
    });
  }

  bool _isNearBottom() {
    if (!_scrollController.hasClients) {
      return true;
    }
    final pos = _scrollController.position;
    return (pos.maxScrollExtent - pos.pixels) <= 96.0;
  }

  void _scrollToBottom({bool jump = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_isSessionValid || !_scrollController.hasClients) {
        return;
      }
      final target = _scrollController.position.maxScrollExtent;
      if (jump || (target - _scrollController.position.pixels).abs() > 600) {
        _scrollController.jumpTo(target);
      } else {
        _scrollController.animateTo(
          target,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  void _onScroll() {
    if (!_scrollController.hasClients ||
        _loadingOlder ||
        !_hasMoreOlder ||
        _initialLoading ||
        _deletedTarget) {
      return;
    }
    if (_scrollController.position.pixels <= 64.0) {
      unawaited(_loadOlderMessages());
    }
  }

  static int? _msgId(Map<String, dynamic> row) {
    final raw = row['id'];
    if (raw is num) {
      return raw.toInt();
    }
    return raw == null ? null : int.tryParse('$raw');
  }

  static String? _clientMsgId(Map<String, dynamic> row) {
    final raw = row['client_message_id'] ?? row['clientMessageId'];
    final text = raw?.toString().trim() ?? '';
    return text.isEmpty ? null : text;
  }

  bool _mergeIntoServerMessages(
    Iterable<Map<String, dynamic>> incoming, {
    bool isLatestWindow = false,
  }) {
    final byId = <int, Map<String, dynamic>>{
      for (final m in _serverMessages)
        if (_msgId(m) != null) _msgId(m)!: m,
    };
    for (final raw in incoming) {
      final id = _msgId(raw);
      if (id != null) {
        byId[id] = Map<String, dynamic>.from(raw);
      }
    }
    final sortedIds = byId.keys.toList()..sort();
    final merged = <Map<String, dynamic>>[
      for (final id in sortedIds) byId[id]!,
    ];

    final knownClientIds = <String>{
      for (final m in merged)
        if (_clientMsgId(m) != null) _clientMsgId(m)!,
    };
    final beforePendingLen = _pending.length;
    _pending.removeWhere((p) {
      final pid = _msgId(p);
      if (pid != null && byId.containsKey(pid)) {
        return true;
      }
      final cid = _clientMsgId(p);
      return cid != null && knownClientIds.contains(cid);
    });
    final pendingChanged = _pending.length != beforePendingLen;

    if (isLatestWindow && _serverMessages.isEmpty) {
      _hasMoreOlder = incoming.length >= _pageSize;
    }

    if (!pendingChanged && _sameMessageList(_serverMessages, merged)) {
      return false;
    }
    _serverMessages
      ..clear()
      ..addAll(merged);
    return true;
  }

  static bool _sameMessageList(
    List<Map<String, dynamic>> a,
    List<Map<String, dynamic>> b,
  ) {
    if (a.length != b.length) {
      return false;
    }
    for (var i = 0; i < a.length; i++) {
      if ('${a[i]['id']}' != '${b[i]['id']}' ||
          '${a[i]['content']}' != '${b[i]['content']}' ||
          '${a[i]['recalled_at']}' != '${b[i]['recalled_at']}') {
        return false;
      }
    }
    return true;
  }

  Future<void> _loadOlderMessages() async {
    if (_loadingOlder || !_hasMoreOlder || _serverMessages.isEmpty) {
      return;
    }
    final earliestId = _msgId(_serverMessages.first);
    if (earliestId == null) {
      return;
    }
    _loadingOlder = true;
    final oldExtent = _scrollController.hasClients
        ? _scrollController.position.maxScrollExtent
        : 0.0;
    final oldPixels =
        _scrollController.hasClients ? _scrollController.position.pixels : 0.0;

    try {
      final older = await widget.api.list(
        '/conversations/$_id/messages?beforeId=$earliestId&size=$_pageSize',
      );
      if (!_isSessionValid) {
        return;
      }
      if (older.length < _pageSize) {
        _hasMoreOlder = false;
      }
      if (older.isNotEmpty) {
        setState(() {
          _mergeIntoServerMessages(older);
        });
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_isSessionValid && _scrollController.hasClients) {
            final newExtent = _scrollController.position.maxScrollExtent;
            final delta = newExtent - oldExtent;
            if (delta > 0) {
              _scrollController.jumpTo(oldPixels + delta);
            }
          }
        });
      }
    } catch (_) {
      // Keep current messages intact if loading history fails transiently.
    } finally {
      _loadingOlder = false;
    }
  }

  Future<void> _syncLatest({required bool silent}) {
    if (_id <= 0) {
      if (mounted) {
        setState(() {
          _initialLoading = false;
          _deletedTarget = true;
        });
      }
      return Future<void>.value();
    }
    if (_syncInFlight != null) {
      return _syncInFlight!;
    }
    if (!silent && _serverMessages.isEmpty && mounted) {
      setState(() {
        _initialLoading = true;
        _loadError = null;
      });
    }

    final future = () async {
      final wasNearBottom = _isNearBottom();
      final prevLastId =
          _serverMessages.isEmpty ? null : _msgId(_serverMessages.last);
      try {
        final fresh = await widget.api
            .list('/conversations/$_id/messages?size=$_pageSize');
        if (!_isSessionValid) {
          return;
        }
        final changed = _mergeIntoServerMessages(fresh, isLatestWindow: true);
        final needStateUpdate =
            _initialLoading || _loadError != null || _deletedTarget || changed;
        if (needStateUpdate) {
          setState(() {
            _initialLoading = false;
            _loadError = null;
            _deletedTarget = false;
          });
        }
        final newLastId =
            _serverMessages.isEmpty ? null : _msgId(_serverMessages.last);
        if (!_didInitialScroll) {
          _didInitialScroll = true;
          _scrollToBottom(jump: true);
        } else if (wasNearBottom && newLastId != prevLastId) {
          _scrollToBottom();
        }
        if (_serverMessages.isNotEmpty) {
          unawaited(
            ChatSyncController.instance.markConversationRead(
              api: widget.api,
              conversationId: _id,
              loadedMessages: List<Map<String, dynamic>>.unmodifiable(
                _serverMessages,
              ),
              currentUserId: _meId,
            ),
          );
        }
      } on PawCareApiException catch (error) {
        if (!_isSessionValid) {
          return;
        }
        if (error.statusCode == 404) {
          _pollTimer?.cancel();
          _pollTimer = null;
          setState(() {
            _initialLoading = false;
            _deletedTarget = true;
            _loadError = null;
          });
          return;
        }
        if (!silent || (_initialLoading && _serverMessages.isEmpty)) {
          setState(() {
            _initialLoading = false;
            _loadError = error;
          });
        }
      } catch (error) {
        if (!_isSessionValid) {
          return;
        }
        if (!silent || (_initialLoading && _serverMessages.isEmpty)) {
          setState(() {
            _initialLoading = false;
            _loadError = error;
          });
        }
      }
    }();

    _syncInFlight = future.whenComplete(() {
      if (_isSessionValid) {
        _syncInFlight = null;
        _scheduleNextPoll();
      }
    });
    return _syncInFlight!;
  }

  Future<void> _refresh() => _syncLatest(silent: false);

  Future<void> _send([Map<String, dynamic>? retry]) async {
    if (_deletedTarget) {
      return;
    }
    final content = '${retry?['content'] ?? _text.text}'.trim();
    if (content.isEmpty) {
      return;
    }
    if (retry != null && retry['sending'] == true) {
      return;
    }

    final row = retry ??
        <String, dynamic>{
          'clientMessageId':
              '${DateTime.now().microsecondsSinceEpoch}-${Random().nextInt(1 << 30)}',
          'content': content,
          'sender_profile_id': _meId,
          'sending': true,
          'failed': false,
        };

    setState(() {
      if (retry == null) {
        _text.clear();
        _pending.add(row);
      } else {
        row['sending'] = true;
        row['failed'] = false;
      }
    });
    _scrollToBottom();

    _sendChain = _sendChain.then((_) async {
      if (!_isSessionValid) {
        return;
      }
      try {
        final raw = await widget.api.post('/conversations/$_id/messages', {
          'content': content,
          'clientMessageId': row['clientMessageId'],
        });
        if (!_isSessionValid) {
          return;
        }
        final created = raw is Map
            ? <String, dynamic>{
                ...Map<String, dynamic>.from(raw),
                'clientMessageId': row['clientMessageId'],
              }
            : null;
        setState(() {
          _pending.remove(row);
          if (created != null && _msgId(created) != null) {
            _meId ??= int.tryParse('${created['sender_profile_id'] ?? ''}');
            _mergeIntoServerMessages([created]);
          }
        });
        if (created != null) {
          ChatSyncController.instance.recordOutgoingMessage(
            conversationId: _id,
            message: created,
          );
          _scrollToBottom();
        } else {
          await _syncLatest(silent: true);
        }
      } catch (_) {
        if (_isSessionValid) {
          setState(() {
            row['sending'] = false;
            row['failed'] = true;
          });
        }
      }
    });
    return _sendChain;
  }

  String _resolvedTitle() {
    final direct = widget.conversation['provider_name'] ??
        widget.conversation['providerName'] ??
        widget.conversation['other_participant_name'];
    if (direct != null && '$direct'.trim().isNotEmpty) {
      return '$direct'.trim();
    }
    final fromInbox = ChatSyncController.instance.conversationById(_id);
    final cached = fromInbox?['provider_name'] ??
        fromInbox?['providerName'] ??
        fromInbox?['other_participant_name'];
    if (cached != null && '$cached'.trim().isNotEmpty) {
      return '$cached'.trim();
    }
    return 'Cơ sở PawCare';
  }

  Widget _buildDeletedFallback(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final fallback = widget.fallbackNotification;
    final title = '${fallback?['title'] ?? 'Thông báo tin nhắn'}';
    final rawContent = '${fallback?['content'] ?? fallback?['message'] ?? ''}';
    final content = AppFormatters.replaceRawStatusInNotification(rawContent);
    final time = AppFormatters.relativeTime(
      fallback?['created_at'] ?? fallback?['createdAt'],
    );
    final explanation = fallback != null
        ? 'Cuộc trò chuyện liên kết với thông báo này không còn tồn tại hoặc đã bị xóa.'
        : 'Cuộc trò chuyện này không còn tồn tại hoặc đã bị xóa.';

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 40),
      children: [
        LiquidGlassCard(
          radius: 22,
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (fallback != null) ...[
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: onSurface,
                  ),
                ),
                if (time.isNotEmpty) ...[
                  const SizedBox(height: 4),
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
                  const SizedBox(height: 12),
                  Text(
                    content,
                    style: TextStyle(
                      fontSize: 14,
                      height: 1.45,
                      color: onSurface,
                    ),
                  ),
                ],
                const SizedBox(height: 16),
              ],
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
                        explanation,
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
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final name = _resolvedTitle();
    final rows = <Map<String, dynamic>>[..._serverMessages, ..._pending];

    return Scaffold(
      appBar: AppBar(title: Text(name)),
      body: _deletedTarget
          ? _buildDeletedFallback(context)
          : Column(
              children: [
                Expanded(
                  child: _initialLoading && rows.isEmpty
                      ? const Center(child: CircularProgressIndicator())
                      : _loadError != null && rows.isEmpty
                          ? Center(
                              child: TextButton(
                                onPressed: _refresh,
                                child: Text(ApiMessages.friendly(_loadError)),
                              ),
                            )
                          : RefreshIndicator(
                              onRefresh: _refresh,
                              child: rows.isEmpty
                                  ? ListView(
                                      controller: _scrollController,
                                      physics:
                                          const AlwaysScrollableScrollPhysics(),
                                      children: const [
                                        SizedBox(height: 160),
                                        Center(
                                          child: Text(
                                            'Hãy bắt đầu trao đổi với cơ sở.',
                                          ),
                                        ),
                                      ],
                                    )
                                  : ListView.builder(
                                      key: PageStorageKey<String>(
                                        'conversation-messages-$_id',
                                      ),
                                      controller: _scrollController,
                                      physics:
                                          const AlwaysScrollableScrollPhysics(),
                                      padding: const EdgeInsets.all(16),
                                      itemCount: rows.length,
                                      itemBuilder: (_, index) {
                                        final msg = rows[index];
                                        final isOwnPending =
                                            msg['sending'] == true ||
                                                msg['failed'] == true;
                                        final mine = isOwnPending ||
                                            (_meId != null &&
                                                '${msg['sender_profile_id']}' ==
                                                    '$_meId');
                                        return _Bubble(
                                          key: ValueKey<String>(
                                            '${msg['id'] ?? msg['clientMessageId'] ?? index}',
                                          ),
                                          message: msg,
                                          mine: mine,
                                          retry: () => _send(msg),
                                        );
                                      },
                                    ),
                            ),
                ),
                SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                    child: Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _text,
                            minLines: 1,
                            maxLines: 4,
                            decoration: InputDecoration(
                              hintText: 'Nhắn tin…',
                              suffixIcon: IconButton(
                                onPressed: () {
                                  _text.text += '😊';
                                  _text.selection = TextSelection.collapsed(
                                    offset: _text.text.length,
                                  );
                                },
                                icon: const Icon(Icons.emoji_emotions_outlined),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        ValueListenableBuilder<bool>(
                          valueListenable: _canSend,
                          builder: (_, canSend, __) => FilledButton(
                            onPressed: canSend ? () => _send() : null,
                            child: const Icon(Icons.send_rounded),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({
    super.key,
    required this.message,
    required this.mine,
    required this.retry,
  });

  final Map<String, dynamic> message;
  final bool mine;
  final VoidCallback retry;

  @override
  Widget build(BuildContext context) => Align(
        alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
        child: Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.all(11),
          constraints: const BoxConstraints(maxWidth: 290),
          decoration: BoxDecoration(
            color: mine
                ? AppColors.teal
                : Theme.of(context).colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '${message['recalled_at'] != null ? 'Tin nhắn đã được thu hồi' : message['content']}',
                style: TextStyle(color: mine ? Colors.white : null),
              ),
              const SizedBox(height: 3),
              Text(
                message['failed'] == true
                    ? 'Không gửi được'
                    : message['sending'] == true
                        ? 'Đang gửi…'
                        : AppFormatters.relativeTime(message['sent_at']),
                style: TextStyle(
                  fontSize: 10,
                  color: mine ? Colors.white70 : Colors.grey,
                ),
              ),
              if (message['failed'] == true)
                TextButton(
                  onPressed: retry,
                  child: const Text('Gửi lại'),
                ),
            ],
          ),
        ),
      );
}
