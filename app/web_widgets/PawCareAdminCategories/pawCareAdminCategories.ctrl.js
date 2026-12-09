function PawCareAdminCategoriesCtrl($scope, $http, $timeout) {
  var vm = this;
  var U = window.PawCareAdmin || {};
  var searchTimer = null;
  var latestRequestId = 0;

  vm.rows = [];
  vm.paged = { items: [], page: 0, size: 15, total: 0, totalPages: 1, from: 0, to: 0 };
  vm.draft = { name: '', description: '', is_active: true };
  vm.query = '';
  vm.page = 0;
  vm.pageSize = 15;
  vm.activeCount = 0;
  vm.stats = { total: 0, scopeTotal: 0, activeCount: 0, inactiveCount: 0 };
  vm.loading = false;
  vm.saving = false;
  vm.formOpen = false;
  vm.deleteTarget = null;
  vm.message = '';
  vm.error = false;

  function err(r) {
    vm.error = true;
    vm.message = U.errorText ? U.errorText(r, 'Không thể tải danh mục.') : 'Không thể tải danh mục.';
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
    var size = Number(vm.pageSize) || 15;
    vm.loading = true;

    var params = { p: vm.page, c: size };
    if (q) params.q = q;

    return $http.get('/bonita/API/extension/categories', { params: params }).then(function (r) {
      if (reqId !== latestRequestId) return;
      var payload = (r && r.data) || {};
      var items = Array.isArray(payload.data) ? payload.data : [];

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
        var st = payload.stats;
        var act = Number(st.activeCount || 0);
        vm.stats = {
          total: Number(st.total || 0),
          scopeTotal: Number(st.scopeTotal !== undefined ? st.scopeTotal : (st.total || 0)),
          activeCount: act,
          inactiveCount: Number(st.inactiveCount !== undefined ? st.inactiveCount : Math.max(0, Number(st.total || 0) - act))
        };
        vm.activeCount = act;
      } else {
        var fallbackAct = items.filter(function (c) {
          return c.is_active === 1 || c.is_active === true || c.is_active === undefined;
        }).length;
        vm.stats = { total: total, scopeTotal: total, activeCount: fallbackAct, inactiveCount: Math.max(0, total - fallbackAct) };
        vm.activeCount = fallbackAct;
      }
    }, function (r) {
      if (reqId !== latestRequestId) return;
      err(r);
    }).finally(function () {
      if (reqId === latestRequestId) vm.loading = false;
    });
  };

  vm.openCreate = function () {
    vm.draft = { name: '', description: '', is_active: true };
    vm.formOpen = true;
  };

  vm.openEdit = function (c) {
    vm.draft = angular.copy(c);
    vm.draft.is_active = (c.is_active === 1 || c.is_active === true || c.is_active === undefined);
    vm.formOpen = true;
  };

  vm.save = function () {
    vm.saving = true;
    var payload = {
      id: vm.draft.id,
      name: vm.draft.name,
      description: vm.draft.description,
      is_active: vm.draft.is_active ? 1 : 0
    };
    var q = vm.draft.id
      ? $http.put('/bonita/API/extension/categories', payload)
      : $http.post('/bonita/API/extension/categories', payload);
    q.then(function () {
      vm.error = false;
      vm.message = vm.draft.id ? 'Đã cập nhật danh mục.' : 'Đã thêm danh mục mới.';
      vm.formOpen = false;
      vm.draft = { name: '', description: '', is_active: true };
      vm.load(true);
    }, err).finally(function () { vm.saving = false; });
  };

  vm.askRemove = function (c) {
    vm.deleteTarget = c;
  };

  vm.confirmRemove = function () {
    if (!vm.deleteTarget) return;
    vm.saving = true;
    $http.delete('/bonita/API/extension/categories?id=' + encodeURIComponent(vm.deleteTarget.id)).then(function () {
      vm.error = false;
      vm.message = 'Đã xóa danh mục ' + vm.deleteTarget.name + '.';
      vm.deleteTarget = null;
      vm.load(true);
    }, err).finally(function () { vm.saving = false; });
  };

  $scope.$on('$destroy', function () {
    if (searchTimer) $timeout.cancel(searchTimer);
  });

  if (U.bindShellRefresh) {
    U.bindShellRefresh($scope, function () { vm.load(false); });
  }
  vm.load(false);
}
