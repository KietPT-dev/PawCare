import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../core/network/pawcare_api.dart';
import '../core/state/customer_data_refresh.dart';
import '../core/state/inbox_unread_counts.dart';
import '../core/theme/app_theme.dart';
import '../core/widgets/ui.dart';
import '../features/activity/presentation/activity_screen.dart';
import '../features/chat/chat_sync_controller.dart';
import '../features/chat/presentation/chat_inbox_screen.dart';
import '../features/discovery/presentation/discovery_screen.dart';
import '../features/discovery/presentation/discovery_state.dart';
import '../features/home/presentation/home_screen.dart';
import '../features/notifications/notification_center.dart';
import '../features/profile/presentation/profile_screen.dart';

class CustomerShell extends StatefulWidget {
  const CustomerShell({
    super.key,
    required this.api,
    required this.session,
    required this.darkMode,
    required this.onThemeChanged,
    required this.onProfileUpdated,
    required this.onLogout,
    this.bellCount,
    this.unreadMessages,
  });
  final PawCareApi api;
  final AuthSession session;
  final bool darkMode;
  final ValueChanged<bool> onThemeChanged;
  final ValueChanged<Map<String, dynamic>> onProfileUpdated;
  final VoidCallback onLogout;
  final int? bellCount;
  final int? unreadMessages;

  /// Unread notification count stream scoped to the logged-in Customer.
  static ValueListenable<int> get unreadNotifications =>
      InboxUnreadCounts.notifications;

  /// Incoming unread chat message count stream scoped to the logged-in Customer.
  static ValueListenable<int> get unreadChatMessages =>
      InboxUnreadCounts.chatMessages;

  @override
  State<CustomerShell> createState() => _CustomerShellState();
}

class _CustomerShellState extends State<CustomerShell>
    with WidgetsBindingObserver {
  int index = 0;
  final DiscoveryState _discovery = DiscoveryState();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    NotificationCenter.instance.startForegroundPolling(
      widget.api,
      profile: widget.session.profile,
    );
    ChatSyncController.instance.startForegroundPolling(
      widget.api,
      profile: widget.session.profile,
    );
  }

  @override
  void didUpdateWidget(covariant CustomerShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.api, widget.api) ||
        '${oldWidget.session.profile['id']}' !=
            '${widget.session.profile['id']}') {
      NotificationCenter.instance.bindSession(
        api: widget.api,
        profile: widget.session.profile,
      );
      ChatSyncController.instance.bindSession(
        api: widget.api,
        profile: widget.session.profile,
      );
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    NotificationCenter.instance.stopForegroundPolling();
    ChatSyncController.instance.stopForegroundPolling();
    _discovery.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      CustomerDataRefresh.instance.revalidateImportant();
      NotificationCenter.instance.setAppForeground(true);
      ChatSyncController.instance.setAppForeground(true);
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      NotificationCenter.instance.setAppForeground(false);
      ChatSyncController.instance.setAppForeground(false);
    }
  }

  void _openDiscovery({String? query, String? category}) {
    _discovery.open(query: query, category: category);
    setState(() => index = 1);
  }

  void _refreshNotifications() {
    NotificationCenter.instance.refresh(silent: true);
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      HomeScreen(
        profile: widget.session.profile,
        api: widget.api,
        onExplore: _openDiscovery,
        unreadNotifications: widget.bellCount,
      ),
      DiscoveryScreen(api: widget.api, state: _discovery),
      ActivityScreen(api: widget.api),
      ChatInboxScreen(api: widget.api, embedded: true),
      ProfileScreen(
        onOpenMessages: () => setState(() => index = 3),
        profile: widget.session.profile,
        api: widget.api,
        darkMode: widget.darkMode,
        onThemeChanged: widget.onThemeChanged,
        onProfileUpdated: widget.onProfileUpdated,
        onNotificationsChanged: _refreshNotifications,
        onLogout: widget.onLogout,
      ),
    ];
    return PopScope(
      canPop: index == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && index != 0) {
          setState(() => index = 0);
        }
      },
      child: Scaffold(
        extendBody: true,
        body: LiquidAmbientBackground(
          child: Stack(
            children: [
              IndexedStack(index: index, children: pages),
              Align(
                alignment: Alignment.bottomCenter,
                child: ValueListenableBuilder<int>(
                    valueListenable: InboxUnreadCounts.chatMessages,
                    builder: (_, count, __) => CustomerBottomNavBar(
                          currentIndex: index,
                          unreadMessages: widget.unreadMessages ?? count,
                          onSelect: (next) {
                            if (next != index) {
                              setState(() => index = next);
                            }
                          },
                        )),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class CustomerBottomNavBar extends StatelessWidget {
  const CustomerBottomNavBar({
    super.key,
    required this.currentIndex,
    required this.onSelect,
    this.unreadMessages = 0,
  });

  final int currentIndex;
  final ValueChanged<int> onSelect;
  final int unreadMessages;

  static const labels = <String>[
    'Trang chủ',
    'Khám phá',
    'Đơn lịch',
    'Tin nhắn',
    'Tài khoản',
  ];

  static const _activeIcons = <IconData>[
    Icons.home_rounded,
    Icons.explore_rounded,
    Icons.calendar_month_rounded,
    Icons.chat_bubble_rounded,
    Icons.person_rounded,
  ];

  static const _inactiveIcons = <IconData>[
    Icons.home_outlined,
    Icons.explore_outlined,
    Icons.calendar_month_outlined,
    Icons.chat_bubble_outline_rounded,
    Icons.person_outline_rounded,
  ];

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isCompact = screenWidth < 380;
    final horizontalInset = isCompact ? 10.0 : 16.0;

    return SafeArea(
      top: false,
      minimum: EdgeInsets.fromLTRB(horizontalInset, 0, horizontalInset, 12),
      child: LiquidGlassCard(
        radius: 32,
        blur: 24,
        padding: EdgeInsets.symmetric(
          horizontal: isCompact ? 4 : 6,
          vertical: 6,
        ),
        child: Row(
          children: List.generate(labels.length, (i) {
            final selected = i == currentIndex;
            final iconColor = selected
                ? AppColors.teal
                : (isDark ? const Color(0xFF9CBAC3) : const Color(0xFF466571));
            return Expanded(
              child: Semantics(
                selected: selected,
                button: true,
                label: labels[i],
                child: InkWell(
                  key: ValueKey('nav-tab-$i'),
                  borderRadius: BorderRadius.circular(22),
                  onTap: () => onSelect(i),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 48),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 220),
                      curve: Curves.easeOutCubic,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 3,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: selected
                            ? AppColors.teal.withValues(
                                alpha: isDark ? .24 : .14,
                              )
                            : Colors.transparent,
                        border: selected
                            ? Border.all(
                                color: AppColors.teal.withValues(
                                  alpha: isDark ? .35 : .22,
                                ),
                                width: 1,
                              )
                            : null,
                        borderRadius: BorderRadius.circular(22),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Stack(
                            clipBehavior: Clip.none,
                            children: [
                              Icon(
                                selected ? _activeIcons[i] : _inactiveIcons[i],
                                size: isCompact ? 21 : 23,
                                color: iconColor,
                              ),
                              if (i == 3 && unreadMessages > 0)
                                Positioned(
                                  right: -9,
                                  top: -6,
                                  child: IgnorePointer(
                                    child: CountBadge(
                                      key: const ValueKey('nav-chat-badge'),
                                      count: unreadMessages,
                                      compact: true,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 3),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              labels[i],
                              maxLines: 1,
                              softWrap: false,
                              style: TextStyle(
                                fontSize: isCompact ? 10.5 : 11,
                                fontWeight: selected
                                    ? FontWeight.w800
                                    : FontWeight.w600,
                                color: iconColor,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          }),
        ),
      ),
    );
  }
}
