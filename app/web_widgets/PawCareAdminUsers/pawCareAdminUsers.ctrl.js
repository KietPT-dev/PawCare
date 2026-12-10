function PawCareAdminUsersCtrl($scope, $http, $timeout) {
  var vm = this;
  var U = window.PawCareAdmin || {};
  var searchTimer = null;
  var toastTimer = null;
  var savedTimer = null;
  var latestRequestId = 0;

  vm.rows = [];
  vm.paged = { items: [], page: 0, size: 15, total: 0, totalPages: 1, from: 0, to: 0 };
  vm.query = '';
  vm.roleFilter = '';
  vm.activeFilter = '';
  vm.page = 0;
  vm.pageSize = 15;
  vm.hasActiveFilter = false;
  vm.loading = false;
  vm.savingId = null;
  vm.savedId = null;
  vm.message = '';
  vm.error = false;
  vm.toast = '';
  vm.toastError = false;
  vm.selected = null;
  vm.stats = { total: 0, scopeTotal: 0, customers: 0, providers: 0, admins: 0, active: 0 };

  vm.formatDateTime = function (v) { return U.formatDateTime ? U.formatDateTime(v) : String(v || '—'); };
  vm.statusClass = function (s) { return U.statusClass ? U.statusClass(s) : 'pc-badge'; };

  function showToast(msg, isError) {
    vm.toast = msg || '';
    vm.toastError = !!isError;
    if (toastTimer) $timeout.cancel(toastTimer);
    if (vm.toast) {
      toastTimer = $timeout(function () {
        vm.toast = '';
      }, 4000);
    }
  }

  function err(r) {
    vm.error = true;
    vm.message = U.errorText ? U.errorText(r, 'Không thể tải hoặc cập nhật người dùng.') : 'Không thể tải hoặc cập nhật người dùng.';
    showToast(vm.message, true);
  }

  vm.isDirty = function (u) {
    if (!u) return false;
    return Number(u.is_active) !== Number(u._origActive) || u.role_code !== u._origRole;
  };

  vm.onRowEdit = function (u) {
    if (u && vm.savedId === u.id) {
      vm.savedId = null;
    }
  };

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
    vm.roleFilter = '';
    vm.activeFilter = '';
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

  vm.load = function (keepMessage, silentRefresh) {
    var reqId = ++latestRequestId;
    var q = (vm.query || '').trim();
    var roleParam = (vm.roleFilter || '').trim();
    var activeParam = vm.activeFilter !== '' && vm.activeFilter !== null && vm.activeFilter !== undefined
      ? String(vm.activeFilter)
      : '';
    var size = Number(vm.pageSize) || 15;

    vm.hasActiveFilter = Boolean(q || roleParam || activeParam !== '');
    if (!silentRefresh) vm.loading = true;

    var params = { p: vm.page, c: size };
    if (q) params.q = q;
    if (roleParam) params.role_code = roleParam;
    if (activeParam !== '') params.is_active = activeParam;

    return $http.get('/bonita/API/extension/users', { params: params }).then(function (r) {
      if (reqId !== latestRequestId) return;
      var payload = (r && r.data) || {};
      var items = Array.isArray(payload.data) ? payload.data : [];
      items.forEach(function (u) {
        u.is_active = (Number(u.is_active) === 1 || u.is_active === true) ? 1 : 0;
        u._origActive = u.is_active;
        u._origRole = u.role_code;
      });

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
          customers: Number(payload.stats.customers || 0),
          providers: Number(payload.stats.providers || 0),
          admins: Number(payload.stats.admins || 0),
          active: Number(payload.stats.active || 0)
        };
      }
    }, function (r) {
      if (reqId !== latestRequestId) return;
      err(r);
    }).finally(function () {
      if (reqId === latestRequestId) vm.loading = false;
    });
  };

  vm.save = function (u) {
    if (!u || vm.savingId === u.id) return;
    var nextActive = (Number(u.is_active) === 1 || u.is_active === true) ? 1 : 0;
    vm.savingId = u.id;
    vm.savedId = null;

    $http.put('/bonita/API/extension/users', {
      id: u.id,
      full_name: u.full_name,
      phone: u.phone,
      email: u.email,
      address: u.address,
      role_code: u.role_code,
      is_active: nextActive
    }).then(function () {
      vm.error = false;
      u.is_active = nextActive;
      u._origActive = nextActive;
      u._origRole = u.role_code;
      var statusText = nextActive === 1 ? 'Đang hoạt động' : 'Đã vô hiệu hóa (Đã khóa)';
      vm.message = 'Đã lưu người dùng #' + u.id + ' (' + (u.full_name || u.email || '') + ') · Vai trò: ' + u.role_code + ' · Trạng thái: ' + statusText + '.';
      showToast(vm.message, false);
      vm.savedId = u.id;
      if (savedTimer) $timeout.cancel(savedTimer);
      savedTimer = $timeout(function () {
        if (vm.savedId === u.id) vm.savedId = null;
      }, 3500);
      vm.load(true, true);
    }, err).finally(function () {
      vm.savingId = null;
    });
  };

  $scope.$on('$destroy', function () {
    if (searchTimer) $timeout.cancel(searchTimer);
    if (toastTimer) $timeout.cancel(toastTimer);
    if (savedTimer) $timeout.cancel(savedTimer);
  });

  if (U.bindShellRefresh) {
    U.bindShellRefresh($scope, function () { vm.load(false); });
  }
  vm.load(false);
}
