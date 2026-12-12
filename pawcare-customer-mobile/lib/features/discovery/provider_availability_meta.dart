enum ProviderAcceptingStatus {
  accepting,
  closed,
  unknown,
}

class ProviderAvailabilityMeta {
  const ProviderAvailabilityMeta({
    required this.providerType,
    required this.acceptingStatus,
  });

  /// Normalized type: `'SHOP'`, `'INDIVIDUAL'`, or `''` if unknown.
  final String providerType;
  final ProviderAcceptingStatus acceptingStatus;

  bool get isShop => providerType == 'SHOP';
  bool get isIndividual => providerType == 'INDIVIDUAL';
  bool get isAccepting => acceptingStatus == ProviderAcceptingStatus.accepting;
  bool get isClosed => acceptingStatus == ProviderAcceptingStatus.closed;
  bool get isStatusKnown => acceptingStatus != ProviderAcceptingStatus.unknown;

  String? get typeBadgeLabel => switch (providerType) {
        'SHOP' => 'Cơ sở',
        'INDIVIDUAL' => 'Cá nhân',
        _ => null,
      };

  String? get acceptingBadgeLabel => switch (acceptingStatus) {
        ProviderAcceptingStatus.accepting => 'Đang nhận khách',
        ProviderAcceptingStatus.closed => 'Tạm đóng',
        ProviderAcceptingStatus.unknown => null,
      };

  factory ProviderAvailabilityMeta.fromMap(Map<String, dynamic>? map) {
    if (map == null) {
      return const ProviderAvailabilityMeta(
        providerType: '',
        acceptingStatus: ProviderAcceptingStatus.unknown,
      );
    }
    final rawType = '${map['provider_type'] ?? map['providerType'] ?? ''}'
        .trim()
        .toUpperCase();
    final normalizedType =
        (rawType == 'SHOP' || rawType == 'INDIVIDUAL') ? rawType : '';

    final rawAccepting =
        map.containsKey('accepting_bookings') ? map['accepting_bookings'] : map['acceptingBookings'];
    final status = parseAcceptingStatus(rawAccepting);

    return ProviderAvailabilityMeta(
      providerType: normalizedType,
      acceptingStatus: status,
    );
  }

  static ProviderAcceptingStatus parseAcceptingStatus(Object? raw) {
    if (raw == null) return ProviderAcceptingStatus.unknown;
    if (raw is bool) {
      return raw
          ? ProviderAcceptingStatus.accepting
          : ProviderAcceptingStatus.closed;
    }
    if (raw is num) {
      return raw.toInt() != 0
          ? ProviderAcceptingStatus.accepting
          : ProviderAcceptingStatus.closed;
    }
    final text = '$raw'.trim().toLowerCase();
    if (text == 'true' || text == '1') {
      return ProviderAcceptingStatus.accepting;
    }
    if (text == 'false' || text == '0') {
      return ProviderAcceptingStatus.closed;
    }
    return ProviderAcceptingStatus.unknown;
  }
}
