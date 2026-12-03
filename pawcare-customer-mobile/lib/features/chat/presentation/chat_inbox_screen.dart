import 'package:flutter/material.dart';

import '../../../core/network/api_messages.dart';
import '../../../core/network/pawcare_api.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/app_formatters.dart';
import '../../../core/widgets/ui.dart';
import '../chat_sync_controller.dart';
import 'conversation_screen.dart';

class ChatInboxScreen extends StatefulWidget {
  const ChatInboxScreen(
      {super.key, required this.api, this.onChanged, this.embedded = false});
  final PawCareApi api;
  final VoidCallback? onChanged;
  final bool embedded;

  @override
  State<ChatInboxScreen> createState() => _ChatInboxScreenState();
}

class _ChatInboxScreenState extends State<ChatInboxScreen>
    with WidgetsBindingObserver {
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ChatSyncController.instance.startForegroundPolling(widget.api);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    ChatSyncController.instance.stopForegroundPolling();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      ChatSyncController.instance.setAppForeground(true);
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      ChatSyncController.instance.setAppForeground(false);
    }
  }

  Future<void> _refresh() async {
    await ChatSyncController.instance.refreshInbox(silent: false);
    if (mounted) {
      widget.onChanged?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final canPop = Navigator.canPop(context);

    final listContent = ValueListenableBuilder<ChatInboxState>(
      valueListenable: ChatSyncController.instance.inboxState,
      builder: (context, inbox, _) {
        if (!inbox.initialized && inbox.loading) {
          return const Center(child: CircularProgressIndicator());
        }
        if (inbox.error != null && inbox.items.isEmpty) {
          return _Message(
            text: ApiMessages.friendly(inbox.error),
            retry: _refresh,
          );
        }
        final rows = inbox.items;
        return RefreshIndicator(
          onRefresh: _refresh,
          child: rows.isEmpty
              ? ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(28, 90, 28, 120),
                  children: [
                    Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            padding: const EdgeInsets.all(20),
                            decoration: BoxDecoration(
                              color: AppColors.teal.withValues(alpha: 0.12),
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              Icons.chat_bubble_outline_rounded,
                              size: 44,
                              color: AppColors.teal,
                            ),
                          ),
                          const SizedBox(height: 16),
                          Text(
                            'Chưa có cuộc trò chuyện nào.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              color: onSurface,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Bấm “Nhắn tin” trên thẻ cơ sở để trao đổi trực tiếp về lịch hẹn của bé.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 13,
                              height: 1.4,
                              color: isDark
                                  ? const Color(0xFF94A3B8)
                                  : const Color(0xFF64748B),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                )
              : ListView.separated(
                  controller: _scrollController,
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: EdgeInsets.fromLTRB(
                    20,
                    widget.embedded ? 10 : 14,
                    20,
                    widget.embedded ? 116 : 32,
                  ),
                  itemCount: rows.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 10),
                  itemBuilder: (_, i) {
                    final item = rows[i];
                    final unread = ChatSyncController.unreadOfRow(item);
                    final hasUnread = unread > 0;
                    final title =
                        '${item['provider_name'] ?? item['other_participant_name'] ?? 'Cơ sở PawCare'}';
                    final preview =
                        '${item['last_message'] ?? 'Bắt đầu trao đổi về lịch hẹn'}';
                    return LiquidGlassCard(
                      key: ValueKey<String>('conv-${item['id'] ?? i}'),
                      radius: 18,
                      padding: const EdgeInsets.all(14),
                      tintColor: hasUnread
                          ? (isDark
                              ? const Color(0xFF1A2A3E).withValues(alpha: 0.94)
                              : Colors.white.withValues(alpha: 0.96))
                          : (isDark
                              ? AppColors.darkSurface.withValues(alpha: 0.72)
                              : Colors.white.withValues(alpha: 0.78)),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: () async {
                          await Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => ConversationScreen(
                                api: widget.api,
                                conversation: item,
                              ),
                            ),
                          );
                          if (mounted) {
                            await _refresh();
                          }
                        },
                        child: Row(
                          children: [
                            Container(
                              width: 48,
                              height: 48,
                              decoration: BoxDecoration(
                                color: AppColors.teal.withValues(
                                  alpha: hasUnread ? 0.18 : 0.12,
                                ),
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(
                                Icons.storefront_rounded,
                                color: AppColors.teal,
                                size: 22,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 15,
                                            fontWeight: hasUnread
                                                ? FontWeight.w800
                                                : FontWeight.w700,
                                            color: onSurface,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Text(
                                        AppFormatters.relativeTime(
                                          item['last_message_at'] ??
                                              item['created_at'],
                                        ),
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: hasUnread
                                              ? FontWeight.w700
                                              : FontWeight.w500,
                                          color: hasUnread
                                              ? AppColors.teal
                                              : (isDark
                                                  ? const Color(0xFF94A3B8)
                                                  : const Color(0xFF64748B)),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          preview,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 13,
                                            fontWeight: hasUnread
                                                ? FontWeight.w600
                                                : FontWeight.w400,
                                            color: hasUnread
                                                ? onSurface
                                                : (isDark
                                                    ? const Color(0xFF94A3B8)
                                                    : const Color(0xFF64748B)),
                                          ),
                                        ),
                                      ),
                                      if (hasUnread) ...[
                                        const SizedBox(width: 8),
                                        CountBadge(count: unread),
                                      ],
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        );
      },
    );

    if (widget.embedded) {
      return Scaffold(
        backgroundColor: Colors.transparent,
        body: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Tin nhắn',
                            style: Theme.of(context)
                                .textTheme
                                .headlineSmall
                                ?.copyWith(fontWeight: FontWeight.w900),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Trao đổi trực tiếp với cơ sở chăm sóc',
                            style: Theme.of(context).textTheme.bodyMedium,
                          ),
                        ],
                      ),
                    ),
                    GlassIconButton(
                      size: 40,
                      icon: const Icon(Icons.refresh_rounded, size: 20),
                      tooltip: 'Làm mới',
                      onPressed: _refresh,
                    ),
                  ],
                ),
              ),
              Expanded(child: listContent),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: isDark ? AppColors.darkCanvas : AppColors.canvas,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        leading: canPop
            ? Center(
                child: GlassIconButton(
                  size: 38,
                  icon: const Icon(Icons.arrow_back_rounded, size: 20),
                  tooltip: 'Quay lại',
                  onPressed: () => Navigator.pop(context),
                ),
              )
            : null,
        title: Text(
          'Tin nhắn với cơ sở',
          style: TextStyle(
            fontWeight: FontWeight.w800,
            fontSize: 19,
            letterSpacing: -0.3,
            color: onSurface,
          ),
        ),
      ),
      body: LiquidAmbientBackground(child: listContent),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({required this.text, required this.retry});
  final String text;
  final Future<void> Function() retry;
  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.cloud_off_outlined,
                size: 44,
                color: AppColors.coral,
              ),
              const SizedBox(height: 10),
              Text(text, textAlign: TextAlign.center),
              TextButton(onPressed: retry, child: const Text('Thử lại')),
            ],
          ),
        ),
      );
}
