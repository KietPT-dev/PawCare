function PawCareAdminBookingsCtrl($scope, $http, $timeout) {
  var vm = this;
  var U = window.PawCareAdmin || {};
  var searchTimer = null;
  var latestRequestId = 0;

  vm.rows = [];
  vm.paged = { items: [], page: 0, size: 15, total: 0, totalPages: 1, from: 0, to: 0 };
  vm.statuses = ['PENDING', 'CONFIRMED', 'CHECKED_IN', 'IN_SERVICE', 'COMPLETED', 'CANCELLED', 'REJECTED'];
  vm.query = '';
  vm.statusFilter = '';
  vm.dateFilter = '';
  vm.page = 0;
  vm.pageSize = 15;
  vm.loading = false;
  vm.message = '';
  vm.error = false;
  vm.selected = null;
  vm.hasActiveFilter = false;
  vm.stats = { total: 0, scopeTotal: 0, active: 0, completed: 0, cancelledOrDisputed: 0, totalAmount: 0 };

  vm.money = function (v) { return U.formatMoney ? U.formatMoney(v) : (Number(v || 0).toLocaleString('vi-VN') + ' ₫'); };
  vm.formatDateTime = function (v) { return U.formatDateTime ? U.formatDateTime(v) : String(v || '—'); };
  vm.formatDateOnly = function (v) { return U.formatDateOnly ? U.formatDateOnly(v) : String(v || '—'); };
  vm.formatTimeOnly = function (v) { return U.formatTimeOnly ? U.formatTimeOnly(v) : ''; };
  vm.statusLabel = function (s) { return U.statusLabel ? U.statusLabel(s) : s; };
  vm.statusClass = function (s) { return U.statusClass ? U.statusClass(s) : 'pc-badge'; };

  vm.statusesForRow = function (b) {
    if (!b || !b.status) return vm.statuses;
    if (vm.statuses.indexOf(b.status) !== -1) return vm.statuses;
    return [b.status].concat(vm.statuses);
  };

  function resolveDateFilterParam() {
    if (!vm.dateFilter) return '';
    if (typeof vm.dateFilter === 'string') {
      var trimmed = vm.dateFilter.trim();
      if (/^\d{4}-\d{2}-\d{2}$/.test(trimmed)) return trimmed;
      return U.toDateKey ? U.toDateKey(trimmed) : '';
    }
    if (vm.dateFilter instanceof Date && !isNaN(vm.dateFilter.getTime())) {
      if (U.toDateKey) return U.toDateKey(vm.dateFilter.getTime());
      var y = vm.dateFilter.getFullYear();
      var m = vm.dateFilter.getMonth() + 1;
      var d = vm.dateFilter.getDate();
      return y + '-' + (m < 10 ? '0' + m : m) + '-' + (d < 10 ? '0' + d : d);
    }
    return '';
  }

  function err(r) {
    vm.error = true;
    vm.message = U.errorText ? U.errorText(r, 'Không thể tải booking.') : 'Không thể tải booking.';
  }

  vm.onQueryChange = function () {
    if (searchTimer) $timeout.cancel(searchTimer);
    searchTimer = $timeout(function () {
      vm.applyFilter(true);
    }, 250);
  };

  vm.applyFilter = function (resetPage) {
    if (searchTimer) {
      $timeout.cancel(searchTimer);
      searchTimer = null;
    }
    if (resetPage) vm.page = 0;
    vm.load(true);
  };

  vm.clearFilters = function () {
    if (searchTimer) {
      $timeout.cancel(searchTimer);
      searchTimer = null;
    }
    vm.query = '';
    vm.statusFilter = '';
    vm.dateFilter = '';
    vm.page = 0;
    vm.load(false);
  };

  vm.goToPage = function (targetPage) {
    var totalPages = vm.paged.totalPages || 1;
    var next = Math.max(0, Math.min(Number(targetPage) || 0, totalPages - 1));
    if (next === vm.page && !vm.error) return;
    vm.page = next;
    vm.load(true);
  };

  vm.onPageSizeChange = function () {
    vm.page = 0;
    vm.load(true);
  };

  vm.load = function (keepMessage) {
    var reqId = ++latestRequestId;
    var q = (vm.query || '').trim();
    var dateParam = resolveDateFilterParam();
    var statusParam = (vm.statusFilter || '').trim();
    var size = Number(vm.pageSize) || 15;

    vm.hasActiveFilter = Boolean(q || dateParam || statusParam);
    vm.loading = true;

    var params = {
      p: vm.page,
      c: size
    };
    if (q) params.q = q;
    if (statusParam) params.status = statusParam;
    if (dateParam) params.date = dateParam;

    return $http.get('/bonita/API/extension/bookings', { params: params }).then(function (r) {
      if (reqId !== latestRequestId) return;
      var payload = (r && r.data) || {};
      var items = Array.isArray(payload.data) ? payload.data : [];
      items.forEach(function (b) { b.nextStatus = b.status; });

      vm.error = false;
      if (!keepMessage) vm.message = '';
      vm.rows = items;

      var total = payload.total !== undefined ? Number(payload.total) : items.length;
      var effectivePage = payload.page !== undefined ? Number(payload.page) : vm.page;
      var totalPages = payload.totalPages !== undefined
        ? Math.max(1, Number(payload.totalPages))
        : Math.max(1, Math.ceil(total / size));
      var from = payload.from !== undefined ? Number(payload.from) : (total > 0 ? effectivePage * size + 1 : 0);
      var to = payload.to !== undefined ? Number(payload.to) : (total > 0 ? effectivePage * size + items.length : 0);

      vm.page = effectivePage;
      vm.paged = {
        items: items,
        page: effectivePage,
        size: size,
        total: total,
        totalPages: totalPages,
        from: from,
        to: to
      };

      if (payload.stats && typeof payload.stats === 'object') {
        vm.stats = {
          total: Number(payload.stats.total || 0),
          scopeTotal: Number(payload.stats.scopeTotal !== undefined ? payload.stats.scopeTotal : (payload.scopeTotal || payload.stats.total || 0)),
          active: Number(payload.stats.active || 0),
          completed: Number(payload.stats.completed || 0),
          cancelledOrDisputed: Number(payload.stats.cancelledOrDisputed || 0),
          totalAmount: Number(payload.stats.totalAmount || 0)
        };
      } else {
        var active = 0, completed = 0, cancelledOrDisputed = 0, totalAmount = 0;
        items.forEach(function (b) {
          var st = String(b.status || '').toUpperCase();
          totalAmount += Number(b.estimated_price || 0);
          if (st === 'COMPLETED') completed++;
          else if (st === 'CANCELLED' || st === 'REJECTED' || st === 'DISPUTED' || st === 'EXPIRED') cancelledOrDisputed++;
          else active++;
        });
        vm.stats = {
          total: total,
          scopeTotal: total,
          active: active,
          completed: completed,
          cancelledOrDisputed: cancelledOrDisputed,
          totalAmount: totalAmount
        };
      }
    }, function (r) {
      if (reqId !== latestRequestId) return;
      err(r);
    }).finally(function () {
      if (reqId === latestRequestId) vm.loading = false;
    });
  };

  vm.save = function (b) {
    if (b.nextStatus === b.status) {
      vm.error = true;
      vm.message = 'Chọn trạng thái mới trước khi lưu.';
      return;
    }
    $http.put('/bonita/API/extension/bookings', {
      id: b.id,
      status: b.nextStatus,
      note: 'Updated by PawCare Admin'
    }).then(function () {
      vm.error = false;
      vm.message = 'Đã cập nhật Booking #' + b.id + ' sang ' + vm.statusLabel(b.nextStatus) + '.';
      vm.load(true);
    }, err);
  };

  $scope.$on('$destroy', function () {
    if (searchTimer) $timeout.cancel(searchTimer);
  });

  if (U.bindShellRefresh) {
    U.bindShellRefresh($scope, function () { vm.load(false); });
  }
  vm.load(false);
}
