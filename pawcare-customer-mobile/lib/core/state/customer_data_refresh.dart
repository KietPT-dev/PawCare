import 'dart:async';

import 'package:flutter/foundation.dart';

/// A short-lived invalidation signal for private Customer data. It never stores
/// response data: listening screens must revalidate from the API.
enum CustomerResource {
  pets,
  wallet,
  walletTransactions,
  bookings,
  notifications,
  careNotes,
  complaints,
  reviews,
  profile,
  providers,
}

class CustomerDataRefresh extends ChangeNotifier {
  CustomerDataRefresh._();
  static final instance = CustomerDataRefresh._();

  final Map<CustomerResource, int> _versions = {
    for (final key in CustomerResource.values) key: 0,
  };
  bool _scheduled = false;

  int version(CustomerResource resource) => _versions[resource] ?? 0;

  void invalidate(Iterable<CustomerResource> resources) {
    for (final resource in resources) {
      _versions[resource] = version(resource) + 1;
    }
    if (_scheduled) return;
    _scheduled = true;
    scheduleMicrotask(() {
      _scheduled = false;
      notifyListeners();
    });
  }

  void revalidateImportant() => invalidate(const [
        CustomerResource.pets,
        CustomerResource.wallet,
        CustomerResource.walletTransactions,
        CustomerResource.bookings,
        CustomerResource.notifications,
        CustomerResource.careNotes,
        CustomerResource.complaints,
        CustomerResource.reviews,
        CustomerResource.profile,
        CustomerResource.providers,
      ]);
}
