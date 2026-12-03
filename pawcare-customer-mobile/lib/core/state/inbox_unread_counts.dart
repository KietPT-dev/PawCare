import 'package:flutter/foundation.dart';

import '../../features/chat/chat_sync_controller.dart';
import '../../features/notifications/notification_center.dart';

/// Read-only unread counters scoped to the active Customer session.
///
/// UI widgets (such as the bottom navigation bar, Home bell button, and
/// Profile menu tiles) can subscribe with [ValueListenableBuilder] so badge
/// updates rebuild only the badge subtree instead of the whole shell.
class InboxUnreadCounts {
  const InboxUnreadCounts._();

  /// Authoritative unread notifications count for the logged-in Customer.
  static ValueListenable<int> get notifications =>
      NotificationCenter.instance.unreadCount;

  /// Authoritative incoming unread chat messages count for the logged-in
  /// Customer (excludes self-sent messages).
  static ValueListenable<int> get chatMessages =>
      ChatSyncController.instance.unreadCount;
}
