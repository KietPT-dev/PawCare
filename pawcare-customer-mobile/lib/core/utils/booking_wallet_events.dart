/// Identifies wallet events using the explicit descriptions written by the API.
/// Booking status alone cannot distinguish an on-time deposit from a late one.
class BookingWalletEvents {
  const BookingWalletEvents._();

  static bool isLateCredit(Map<String, dynamic> transaction) {
    final type = '${transaction['type'] ?? ''}'.toUpperCase();
    final description =
        '${transaction['description'] ?? ''}'.trim().toLowerCase();
    final amount = num.tryParse('${transaction['amount'] ?? ''}');
    return type == 'DEPOSIT' &&
        amount != null &&
        amount > 0 &&
        description.startsWith('late vietqr payment credited to wallet');
  }

  static bool isEscrowRefund(Map<String, dynamic> transaction) {
    final type = '${transaction['type'] ?? ''}'.toUpperCase();
    final description =
        '${transaction['description'] ?? ''}'.trim().toLowerCase();
    final amount = num.tryParse('${transaction['amount'] ?? ''}');
    return type == 'ESCROW_RELEASE' &&
        amount != null &&
        amount > 0 &&
        description.startsWith('escrow released:');
  }
}
