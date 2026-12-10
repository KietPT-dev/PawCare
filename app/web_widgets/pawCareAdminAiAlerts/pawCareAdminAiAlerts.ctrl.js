function PawCareAdminAiAlertsCtrl($scope, $http, $timeout) {
  var vm = this;
  var U = window.PawCareAdmin || {};
  var searchTimer = null;

  vm.rows = [];
  vm.page = 0;
  vm.size = 20;
  vm.query = '';
  vm.totalElements = 0;
  vm.totalPages = 1;
  vm.from = 0;
  vm.to = 0;
  vm.hasMore = false;
  vm.filter = { riskLevel: '', reviewStatus: '', type: '' };
  vm.loading = false;
  vm.detailLoading = false;
  vm.saving = false;
  vm.message = '';
  vm.error = false;
  vm.detailError = '';
  vm.selected = null;
  vm.selectedDetail = null;
  vm.safeFeatures = [];
  vm.reviewerNote = '';
  vm.pendingDecision = '';
  vm.stats = { total: 0, open: 0, high: 0, reviewed: 0 };

  vm.unknown = function (v, fallback) {
    return v === null || v === undefined || v === '' ? (fallback || 'Không có dữ liệu') : v;
  };
  vm.money = function (v) {
    if (v === null || v === undefined || v === '') return '';
    return U.formatMoney ? U.formatMoney(v) : (Number(v || 0).toLocaleString('vi-VN') + ' ₫');
  };
  vm.formatDateTime = function (v) { return v ? (U.formatDateTime ? U.formatDateTime(v) : String(v)) : 'Chưa có dữ liệu'; };
  vm.statusLabel = function (s) { return s ? (U.statusLabel ? U.statusLabel(s) : s) : 'Chưa có dữ liệu'; };
  vm.statusClass = function (s) { return U.statusClass ? U.statusClass(s) : 'pc-badge'; };
  vm.safeRef = function (t, id) {
    if (id === null || id === undefined || id === '') return 'Chưa có tham chiếu an toàn';
    return U.safeAiRef ? U.safeAiRef(t, id) : ((t || 'REF') + '-#' + id);
  };
  vm.go = function (token) { if (U.navigate) U.navigate(token); };

  function hasNumericValue(val) {
    if (val === null || val === undefined || typeof val === 'boolean') return false;
    if (typeof val === 'string' && val.trim() === '') return false;
    var n = Number(val);
    return !isNaN(n) && isFinite(n);
  }

  vm.formatScore = function (val) {
    if (!hasNumericValue(val)) return 'Chưa có dữ liệu';
    return Number(val).toFixed(4);
  };

  vm.formatConfidence = function (val) {
    if (val === null || val === undefined) return 'Chưa có dữ liệu';
    if (typeof val === 'string' && val.trim() === '') return 'Chưa có dữ liệu';
    if (hasNumericValue(val)) return (Number(val) * 100).toFixed(1) + '%';
    return String(val);
  };

  vm.scorePercent = function (val) {
    var n = Number(val);
    if (isNaN(n)) return 0;
    return Math.max(4, Math.min(100, Math.round(n * 100)));
  };

  vm.scoreBarColor = function (level) {
    var k = String(level || '').toUpperCase();
    if (k === 'HIGH') return '#E11D48';
    if (k === 'MEDIUM') return '#F59E0B';
    return '#10B981';
  };

  vm.eventLabel = function (item) {
    if (!item) return 'Chưa xác định bối cảnh giao dịch';
    if (item.payment_context === 'BOOKING_ESCROW_PAYMENT') return 'Thanh toán booking (Escrow)';
    if (item.payment_context === 'WALLET_TOP_UP') return 'Nạp tiền ví';
    return 'Chưa xác định bối cảnh giao dịch';
  };

  function unwrapDetail(raw) {
    // Current extension returns a score object directly. Older deployed
    // artifacts wrapped it in { data: ... }; accepting both avoids an empty
    // modal during rolling Bonita deployments.
    if (raw && raw.data && typeof raw.data === 'object' && !Array.isArray(raw.data)) return raw.data;
    return raw || {};
  }

  function mergeDetailWithRow(detail, row) {
    var merged = {};
    var selected = row || {};
    var resolved = unwrapDetail(detail);
    Object.keys(selected).forEach(function (key) { merged[key] = selected[key]; });
    Object.keys(resolved).forEach(function (key) {
      if (resolved[key] !== null && resolved[key] !== undefined && resolved[key] !== '') merged[key] = resolved[key];
    });
    return merged;
  }

  vm.isLowConfidence = function (item) {
    if (!item) return false;
    var explicit = String(item.confidence_level || item.confidenceLevel || '').toUpperCase();
    if (explicit === 'LOW') return true;
    if (typeof item.confidence === 'string' && item.confidence.trim().toUpperCase() === 'LOW') return true;
    if (!hasNumericValue(item.confidence)) return false;
    return Number(item.confidence) < 0.5;
  };

  vm.isHighLowConfidence = function (item) {
    return String((item || {}).risk_level || '').toUpperCase() === 'HIGH' && vm.isLowConfidence(item);
  };

  function notifyBadgesDirty() {
    try {
      if (window.parent && window.parent !== window) {
        window.parent.postMessage(JSON.stringify({ message: 'pawcareBadgesDirty' }), '*');
      }
    } catch (e) {}
  }

  function errText(r, fallback) {
    return U.errorText ? U.errorText(r, fallback) : (fallback || 'Không thể tải dữ liệu AI.');
  }

  function computeStats() {
    var open = 0, high = 0, reviewed = 0;
    vm.rows.forEach(function (item) {
      var rst = String(item.review_status || '').toUpperCase();
      var lvl = String(item.risk_level || '').toUpperCase();
      if (rst === 'OPEN') open++;
      if (rst === 'REVIEWED' || rst === 'DISMISSED') reviewed++;
      if (lvl === 'HIGH') high++;
    });
    vm.stats = {
      total: vm.rows.length,
      open: open,
      high: high,
      reviewed: reviewed
    };
  }

  vm.load = function (pageIndex, keepMessage) {
    if (typeof pageIndex === 'number' && pageIndex >= 0) {
      vm.page = pageIndex;
    }
    vm.loading = true;
    var params = { page: vm.page, size: Number(vm.size) || 20 };
    if (vm.filter.riskLevel) params.riskLevel = vm.filter.riskLevel;
    if (vm.filter.reviewStatus) params.reviewStatus = vm.filter.reviewStatus;
    if (vm.filter.type) params.type = vm.filter.type;
    if ((vm.query || '').trim()) params.q = vm.query.trim();

    return $http.get('/bonita/API/extension/ai-risk-scores', {
      params: params,
      withCredentials: true
    }).then(function (r) {
      var d = unwrapDetail(r.data);
      vm.error = false;
      if (!keepMessage) vm.message = '';
      vm.rows = Array.isArray(d.items) ? d.items : (Array.isArray(d) ? d : []);
      var size = Number(params.size) || 20;
      var totalElements = d.totalElements !== undefined ? Number(d.totalElements) : vm.rows.length;
      var totalPages = d.totalPages !== undefined
        ? Math.max(1, Number(d.totalPages))
        : Math.max(1, Math.ceil(totalElements / size));
      vm.totalElements = totalElements;
      vm.totalPages = totalPages;
      vm.from = totalElements > 0 ? (vm.page * size + 1) : 0;
      vm.to = totalElements > 0 ? (vm.page * size + vm.rows.length) : 0;
      vm.hasMore = (vm.page + 1) < totalPages;

      if (d.summary && typeof d.summary === 'object') {
        vm.stats = {
          total: Number(d.summary.total !== undefined ? d.summary.total : totalElements),
          open: Number(d.summary.open_count !== undefined ? d.summary.open_count : (d.summary.open || 0)),
          high: Number(d.summary.high_count !== undefined ? d.summary.high_count : (d.summary.high || 0)),
          reviewed: Number(d.summary.reviewed_count !== undefined ? d.summary.reviewed_count : (d.summary.reviewed || 0))
        };
      } else {
        computeStats();
      }
    }, function (r) {
      vm.error = true;
      vm.rows = [];
      vm.totalElements = 0;
      vm.totalPages = 1;
      vm.from = 0;
      vm.to = 0;
      vm.hasMore = false;
      computeStats();
      vm.message = errText(r, 'Không thể tải danh sách cảnh báo AI.');
    }).finally(function () { vm.loading = false; });
  };

  vm.onQueryChange = function () {
    if (searchTimer) $timeout.cancel(searchTimer);
    searchTimer = $timeout(function () {
      vm.load(0);
    }, 250);
  };

  vm.setRiskLevel = function (level) {
    vm.filter.riskLevel = level;
    vm.load(0);
  };

  vm.clearFilters = function () {
    if (searchTimer) $timeout.cancel(searchTimer);
    vm.query = '';
    vm.filter = { riskLevel: '', reviewStatus: '', type: '' };
    vm.load(0);
  };

  vm.prevPage = function () {
    if (vm.page > 0) vm.load(vm.page - 1);
  };

  vm.nextPage = function () {
    if (vm.hasMore) vm.load(vm.page + 1);
  };

  vm.goToPage = function (targetPage) {
    var totalPages = vm.totalPages || 1;
    var next = Math.max(0, Math.min(Number(targetPage) || 0, totalPages - 1));
    if (next === vm.page && !vm.error) return;
    vm.load(next);
  };

  vm.loadDetail = function (id) {
    if (!id) return;
    vm.detailLoading = true;
    vm.detailError = '';
    vm.selectedDetail = null;
    vm.safeFeatures = [];
    $http.get('/bonita/API/extension/ai-risk-score', {
      params: { id: id },
      withCredentials: true
    }).then(function (r) {
      var d = unwrapDetail(r.data);
      vm.selectedDetail = mergeDetailWithRow(d, vm.selected);
      vm.reviewerNote = vm.selectedDetail.reviewer_note || '';
      vm.safeFeatures = U.safeRiskFeatures ? U.safeRiskFeatures(vm.selectedDetail.feature_snapshot) : [];
    }, function (r) {
      vm.detailError = errText(r, 'Không thể tải chi tiết cảnh báo AI.');
    }).finally(function () { vm.detailLoading = false; });
  };

  vm.openDetail = function (item) {
    if (!item || !item.id) return;
    vm.selected = item;
    vm.pendingDecision = '';
    vm.reviewerNote = item.reviewer_note || '';
    vm.loadDetail(item.id);
  };

  vm.closeDetail = function () {
    vm.selected = null;
    vm.selectedDetail = null;
    vm.safeFeatures = [];
    vm.detailError = '';
    vm.reviewerNote = '';
    vm.pendingDecision = '';
  };

  vm.chooseDecision = function (status) {
    vm.pendingDecision = status;
  };

  vm.cancelDecision = function () {
    vm.pendingDecision = '';
  };

  vm.submitReview = function () {
    if (!vm.selected || !vm.pendingDecision) return;
    var targetId = vm.selected.id;
    var targetStatus = vm.pendingDecision;
    vm.saving = true;
    vm.detailError = '';
    $http.put('/bonita/API/extension/ai-risk-scores', {
      id: targetId,
      status: targetStatus,
      reviewerNote: (vm.reviewerNote || '').slice(0, 1000)
    }, {
      withCredentials: true
    }).then(function (r) {
      var resStatus = (r.data && r.data.status) || targetStatus;
      vm.error = false;
      vm.message = 'Đã cập nhật cảnh báo AI #' + targetId + ' sang trạng thái ' + vm.statusLabel(resStatus) + '.';
      vm.closeDetail();
      notifyBadgesDirty();
      return vm.load(vm.page, true);
    }, function (r) {
      vm.detailError = errText(r, 'Không thể gửi kết quả duyệt cảnh báo AI.');
    }).finally(function () { vm.saving = false; });
  };

  $scope.$on('$destroy', function () {
    if (searchTimer) $timeout.cancel(searchTimer);
  });

  if (U.bindShellRefresh) {
    U.bindShellRefresh($scope, function () { vm.load(vm.page); });
  }
  vm.load(0);
}
