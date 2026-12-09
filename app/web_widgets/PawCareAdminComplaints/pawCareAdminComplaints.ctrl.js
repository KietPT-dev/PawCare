function PawCareAdminComplaintsCtrl($scope, $http, $timeout) {
  var vm = this;
  var U = window.PawCareAdmin || {};
  var searchTimer = null;
  var latestRequestId = 0;

  vm.rows = [];
  vm.paged = { items: [], page: 0, size: 15, total: 0, totalPages: 1, from: 0, to: 0 };
  vm.query = '';
  vm.statusFilter = '';
  vm.page = 0;
  vm.pageSize = 15;
  vm.hasActiveFilter = false;
  vm.loading = false;
  vm.saving = false;
  vm.message = '';
  vm.error = false;
  vm.selected = null;
  vm.draftResponse = '';
  vm.stats = {
    total: 0, scopeTotal: 0, open: 0, inProgress: 0, resolved: 0, rejected: 0,
    globalTotal: 0, globalOpen: 0, globalInProgress: 0, globalResolved: 0, globalRejected: 0
  };

  vm.formatDateTime = function (v) { return U.formatDateTime ? U.formatDateTime(v) : String(v || '—'); };
  vm.statusLabel = function (s) { return U.statusLabel ? U.statusLabel(s) : (s || '—'); };
  vm.statusClass = function (s) { return U.statusClass ? U.statusClass(s) : 'pc-badge'; };

  function notifyBadgesDirty() {
    try {
      if (window.parent && window.parent !== window) {
        window.parent.postMessage(JSON.stringify({ message: 'pawcareBadgesDirty' }), '*');
      }
    } catch (e) {}
  }

  function err(r) {
    vm.error = true;
    vm.message = U.errorText ? U.errorText(r, 'Không thể tải danh sách khiếu nại.') : 'Không thể tải danh sách khiếu nại.';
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
    var statusParam = (vm.statusFilter || '').trim();
    var size = Number(vm.pageSize) || 15;

    vm.hasActiveFilter = Boolean(q || statusParam);
    vm.loading = true;

    var params = { p: vm.page, c: size };
    if (q) params.q = q;
    if (statusParam) params.status = statusParam;

    return $http.get('/bonita/API/extension/complaints', { params: params }).then(function (r) {
      if (reqId !== latestRequestId) return;
      var payload = (r && r.data) || {};
      var items = Array.isArray(payload.data) ? payload.data : [];
      items.forEach(function (c) { c.admin_response = c.admin_response || ''; });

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
        var scopeTotal = Number(st.scopeTotal !== undefined ? st.scopeTotal : (st.globalTotal || st.total || 0));
        vm.stats = {
          total: Number(st.total || 0),
          scopeTotal: scopeTotal,
          open: Number(st.open || 0),
          inProgress: Number(st.inProgress || 0),
          resolved: Number(st.resolved || 0),
          rejected: Number(st.rejected || 0),
          globalTotal: Number(st.globalTotal !== undefined ? st.globalTotal : scopeTotal),
          globalOpen: Number(st.globalOpen !== undefined ? st.globalOpen : (st.open || 0)),
          globalInProgress: Number(st.globalInProgress !== undefined ? st.globalInProgress : (st.inProgress || 0)),
          globalResolved: Number(st.globalResolved !== undefined ? st.globalResolved : (st.resolved || 0)),
          globalRejected: Number(st.globalRejected !== undefined ? st.globalRejected : (st.rejected || 0))
        };
      }
    }, function (r) {
      if (reqId !== latestRequestId) return;
      err(r);
    }).finally(function () {
      if (reqId === latestRequestId) vm.loading = false;
    });
  };

  vm.openDetail = function (c) {
    vm.selected = c;
    vm.draftResponse = c.admin_response || '';
  };

  vm.closeDetail = function () {
    vm.selected = null;
    vm.draftResponse = '';
  };

  vm.save = function (status) {
    if (!vm.selected) return;
    vm.saving = true;
    var targetId = vm.selected.id;
    $http.put('/bonita/API/extension/complaints', {
      id: targetId,
      status: status,
      admin_response: vm.draftResponse || ''
    }).then(function () {
      vm.error = false;
      vm.message = 'Đã cập nhật khiếu nại #' + targetId + ' sang ' + vm.statusLabel(status) + '.';
      vm.closeDetail();
      vm.load(true);
      notifyBadgesDirty();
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
