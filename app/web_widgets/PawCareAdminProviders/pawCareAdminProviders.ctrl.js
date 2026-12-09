function PawCareAdminProvidersCtrl($scope, $http, $timeout) {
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
  vm.detailTarget = null;
  vm.decisionTarget = null;
  vm.decisionStatus = '';
  vm.rejectionReason = '';
  vm.stats = { total: 0, scopeTotal: 0, pending: 0, approved: 0, rejected: 0, globalPending: 0 };

  vm.formatDateTime = function (v) { return U.formatDateTime ? U.formatDateTime(v) : String(v || '—'); };
  vm.statusLabel = function (s) { return U.statusLabel ? U.statusLabel(s) : s; };
  vm.statusClass = function (s) { return U.statusClass ? U.statusClass(s) : 'pc-badge'; };

  function err(r) {
    vm.error = true;
    vm.message = U.errorText ? U.errorText(r, 'Không thể tải Provider.') : 'Không thể tải Provider.';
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

    return $http.get('/bonita/API/extension/providers', { params: params }).then(function (r) {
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
        vm.stats = {
          total: Number(st.total || 0),
          scopeTotal: Number(st.scopeTotal !== undefined ? st.scopeTotal : (payload.scopeTotal || st.total || 0)),
          pending: Number(st.pending || 0),
          approved: Number(st.approved || 0),
          rejected: Number(st.rejected || 0),
          globalPending: Number(st.globalPending !== undefined ? st.globalPending : (st.pending || 0))
        };
      }
    }, function (r) {
      if (reqId !== latestRequestId) return;
      err(r);
    }).finally(function () {
      if (reqId === latestRequestId) vm.loading = false;
    });
  };

  vm.openDetail = function (p) {
    vm.detailTarget = p;
  };

  vm.openApprove = function (p) {
    vm.detailTarget = null;
    vm.decisionTarget = p;
    vm.decisionStatus = 'APPROVED';
    vm.rejectionReason = '';
  };

  vm.openReject = function (p) {
    vm.detailTarget = null;
    vm.decisionTarget = p;
    vm.decisionStatus = 'REJECTED';
    vm.rejectionReason = p.rejection_reason || '';
  };

  vm.confirmDecision = function () {
    if (!vm.decisionTarget) return;
    var body = { id: vm.decisionTarget.id, status: vm.decisionStatus };
    if (vm.decisionStatus === 'REJECTED') {
      body.rejection_reason = vm.rejectionReason || '';
    }
    vm.saving = true;
    $http.put('/bonita/API/extension/providers', body).then(function () {
      vm.error = false;
      vm.message = vm.decisionStatus === 'APPROVED'
        ? 'Đã duyệt Provider ' + vm.decisionTarget.name + '.'
        : 'Đã từ chối hồ sơ Provider ' + vm.decisionTarget.name + '.';
      vm.decisionTarget = null;
      vm.load(true);
      try { if (window.parent && window.parent !== window) window.parent.postMessage(JSON.stringify({ message: 'pawcareBadgesDirty' }), '*'); } catch (e) {}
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
