function PawCareAdminDisputesCtrl($scope, $http, $window, $timeout) {
  var vm = this;
  var searchTimer = null;
  var latestRequestId = 0;

  function utils() {
    return $window.PawCareAdmin || {};
  }

  vm.rows = [];
  vm.histories = [];
  vm.paged = { items: [], page: 0, size: 15, total: 0, totalPages: 1, from: 0, to: 0 };
  vm.query = '';
  vm.scopeFilter = '';
  vm.page = 0;
  vm.pageSize = 15;
  vm.hasActiveFilter = false;
  vm.loading = false;
  vm.saving = false;
  vm.message = '';
  vm.error = false;
  vm.selected = null;
  vm.adminNote = '';
  vm.pendingAction = '';
  vm.stats = { total: 0, filteredTotal: 0, disputed: 0, activeComplaints: 0, frozenEscrow: 0 };

  vm.evidenceLoading = false;
  vm.evidenceError = '';
  vm.evidenceFiles = [];
  vm.evidenceStats = { customerMessages: 0, providerMessages: 0 };
  vm.busyFileId = null;

  vm.money = function (v) {
    var U = utils();
    return U.formatMoney ? U.formatMoney(v) : (Number(v || 0).toLocaleString('vi-VN') + ' ₫');
  };
  vm.formatDateTime = function (v) {
    var U = utils();
    return U.formatDateTime ? U.formatDateTime(v) : String(v || '—');
  };
  vm.statusLabel = function (s) {
    var U = utils();
    return U.statusLabel ? U.statusLabel(s) : (s || '—');
  };
  vm.statusClass = function (s) {
    var U = utils();
    return U.statusClass ? U.statusClass(s) : 'pc-badge';
  };
  vm.formatBytes = function (b) {
    var U = utils();
    return U.formatByteSize ? U.formatByteSize(b) : ((Number(b || 0) / 1024).toFixed(1) + ' KB');
  };

  function notifyBadgesDirty() {
    try {
      if ($window.parent && $window.parent !== $window) {
        $window.parent.postMessage(JSON.stringify({ message: 'pawcareBadgesDirty' }), '*');
      }
    } catch (e) {}
  }

  function errText(r, fallback) {
    var U = utils();
    return U.errorText ? U.errorText(r, fallback) : (fallback || 'Không thể tải tranh chấp.');
  }

  function err(r) {
    vm.error = true;
    vm.message = errText(r, 'Không thể tải tranh chấp.');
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
    vm.load(null, true);
  };

  vm.clearFilters = function () {
    if (searchTimer) {
      $timeout.cancel(searchTimer);
      searchTimer = null;
    }
    vm.query = '';
    vm.scopeFilter = '';
    vm.page = 0;
    vm.load(null, false);
  };

  vm.goToPage = function (targetPage) {
    var totalPages = vm.paged.totalPages || 1;
    var next = Math.max(0, Math.min(Number(targetPage) || 0, totalPages - 1));
    if (next === vm.page && !vm.error) return;
    vm.page = next;
    vm.load(null, true);
  };

  vm.onPageSizeChange = function () {
    vm.page = 0;
    vm.load(null, true);
  };

  vm.history = function (bookingId) {
    return vm.histories.filter(function (h) {
      return String(h.booking_id) === String(bookingId);
    });
  };

  vm.load = function (afterLoad, keepMessage) {
    var reqId = ++latestRequestId;
    var q = (vm.query || '').trim();
    var scope = (vm.scopeFilter || '').trim();
    var size = Number(vm.pageSize) || 15;

    vm.hasActiveFilter = Boolean(q || scope);
    vm.loading = true;

    var params = {
      status: 'PENDING',
      dPage: vm.page,
      dSize: size,
      wSize: 1,
      lSize: 1
    };
    if (q) params.dQuery = q;
    if (scope) params.dScope = scope;

    return $http.get('/bonita/API/extension/finance', { params: params }).then(function (r) {
      if (reqId !== latestRequestId) return;
      var data = (r && r.data) || {};
      var items = Array.isArray(data.disputes) ? data.disputes : [];
      vm.error = false;
      if (!keepMessage) vm.message = '';
      vm.rows = items;
      vm.histories = Array.isArray(data.histories) ? data.histories : [];

      var dm = data.disputesMeta || {};
      var total = dm.total !== undefined ? Number(dm.total) : items.length;
      var effectivePage = dm.page !== undefined ? Number(dm.page) : vm.page;
      var totalPages = dm.totalPages !== undefined ? Math.max(1, Number(dm.totalPages)) : Math.max(1, Math.ceil(total / size));

      vm.page = effectivePage;
      vm.paged = {
        items: items,
        page: effectivePage,
        size: size,
        total: total,
        totalPages: totalPages,
        from: dm.from !== undefined ? Number(dm.from) : (total > 0 ? effectivePage * size + 1 : 0),
        to: dm.to !== undefined ? Number(dm.to) : (total > 0 ? effectivePage * size + items.length : 0)
      };

      if (data.disputesStats && typeof data.disputesStats === 'object') {
        var ds = data.disputesStats;
        vm.stats = {
          total: Number(ds.total || 0),
          filteredTotal: Number(ds.filteredTotal !== undefined ? ds.filteredTotal : total),
          disputed: Number(ds.disputed || 0),
          activeComplaints: Number(ds.activeComplaints || 0),
          frozenEscrow: Number(ds.frozenEscrow || 0)
        };
      }

      if (typeof afterLoad === 'function') afterLoad();
    }, function (r) {
      if (reqId !== latestRequestId) return;
      err(r);
    }).finally(function () {
      if (reqId === latestRequestId) vm.loading = false;
    });
  };

  vm.loadEvidenceFiles = function () {
    if (!vm.selected || !vm.selected.complaint_id) return;
    var id = vm.selected.complaint_id;
    vm.evidenceLoading = true;
    vm.evidenceError = '';
    $http.get('/bonita/API/extension/dispute-evidence', {
      params: { mode: 'detail', id: id },
      cache: false
    }).then(function (r) {
      if (!vm.selected || vm.selected.complaint_id !== id) return;
      var data = r.data || {};
      var msgs = Array.isArray(data.messages) ? data.messages : [];
      var files = [];
      var custCount = 0;
      var provCount = 0;
      msgs.forEach(function (m) {
        var aud = String(m.audience || '').toUpperCase();
        if (aud === 'CUSTOMER') custCount++;
        else if (aud === 'PROVIDER') provCount++;
        (m.attachments || []).forEach(function (att) {
          files.push({
            id: att.id,
            filename: att.filename,
            mediaType: att.mediaType,
            byteSize: att.byteSize,
            senderRole: m.senderRole,
            audience: aud,
            createdAt: m.createdAt
          });
        });
      });
      vm.evidenceFiles = files;
      vm.evidenceStats = { customerMessages: custCount, providerMessages: provCount };
    }, function (r) {
      if (!vm.selected || vm.selected.complaint_id !== id) return;
      vm.evidenceError = errText(r, 'Không thể tải danh sách tệp bằng chứng.');
    }).finally(function () {
      if (vm.selected && vm.selected.complaint_id === id) {
        vm.evidenceLoading = false;
      }
    });
  };

  vm.openDetail = function (d) {
    vm.selected = d;
    vm.adminNote = d.admin_response || '';
    vm.pendingAction = '';
    vm.evidenceFiles = [];
    vm.evidenceStats = { customerMessages: 0, providerMessages: 0 };
    vm.evidenceError = '';
    vm.loadEvidenceFiles();
  };

  vm.downloadEvidence = function (file) {
    if (!file || !file.id || vm.busyFileId) return;
    vm.busyFileId = file.id;
    vm.evidenceError = '';
    $http.get('/bonita/API/extension/dispute-evidence', {
      params: { mode: 'attachment', id: file.id },
      cache: false
    }).then(function (r) {
      var bytes = $window.atob((r.data && r.data.data) || '');
      var array = new Uint8Array(bytes.length);
      for (var i = 0; i < bytes.length; i++) array[i] = bytes.charCodeAt(i);
      var url = $window.URL.createObjectURL(new Blob([array], { type: (r.data && r.data.mediaType) || 'application/octet-stream' }));
      var a = document.createElement('a');
      a.href = url;
      a.download = (r.data && r.data.filename) || file.filename || 'evidence';
      document.body.appendChild(a);
      a.click();
      a.remove();
      $timeout(function () { $window.URL.revokeObjectURL(url); }, 1000);
    }, function (r) {
      vm.evidenceError = errText(r, 'Không thể tải tệp bằng chứng.');
    }).finally(function () {
      vm.busyFileId = null;
    });
  };

  vm.openSupportChat = function (d, audience) {
    var target = d || vm.selected;
    if (!target) return;
    if (!target.complaint_id && !target.booking_id) {
      vm.error = true;
      vm.message = 'Hồ sơ hiện chưa có định danh tranh chấp hợp lệ để mở hội thoại.';
      return;
    }
    var targetAudience = String(audience || '').toUpperCase();
    if (targetAudience !== 'CUSTOMER' && targetAudience !== 'PROVIDER') return;

    var U = utils();
    if (U.navigate) {
      U.navigate('support-chat', {
        complaintId: target.complaint_id,
        bookingId: target.booking_id,
        audience: targetAudience
      });
    }
  };

  vm.closeDetail = function () {
    vm.selected = null;
    vm.evidenceFiles = [];
    vm.evidenceError = '';
    vm.adminNote = '';
    vm.pendingAction = '';
  };

  vm.chooseAction = function (action) {
    vm.pendingAction = action;
  };

  vm.cancelAction = function () {
    vm.pendingAction = '';
  };

  vm.executeResolve = function () {
    if (!vm.selected || !vm.pendingAction) return;
    vm.saving = true;
    var bookingId = vm.selected.booking_id;
    $http.post('/bonita/API/extension/finance', {
      complaint_id: vm.selected.complaint_id,
      action: vm.pendingAction,
      admin_note: vm.adminNote || ''
    }).then(function () {
      vm.error = false;
      vm.message = 'Đã xử lý tranh chấp Booking #' + bookingId + '. Số dư ví, ledger và trạng thái booking đã được cập nhật.';
      vm.closeDetail();
      vm.load(null, true);
      notifyBadgesDirty();
    }, err).finally(function () { vm.saving = false; });
  };

  $scope.$on('$destroy', function () {
    if (searchTimer) $timeout.cancel(searchTimer);
  });

  var UInit = utils();
  if (UInit.bindShellRefresh) {
    UInit.bindShellRefresh($scope, function () { vm.load(null, false); });
  }

  var initialRouteParams = UInit.consumeRouteParams ? UInit.consumeRouteParams('disputes') : {};
  var targetComplaintId = initialRouteParams.complaintId;
  var targetBookingId = initialRouteParams.bookingId;
  if (targetComplaintId || targetBookingId) {
    vm.query = '#' + (targetComplaintId || targetBookingId);
  }

  vm.load(function () {
    if (targetComplaintId || targetBookingId) {
      var found = null;
      for (var i = 0; i < vm.rows.length; i++) {
        var row = vm.rows[i];
        if ((targetComplaintId && String(row.complaint_id) === String(targetComplaintId)) ||
            (!targetComplaintId && targetBookingId && String(row.booking_id) === String(targetBookingId))) {
          found = row;
          break;
        }
      }
      if (found) {
        vm.openDetail(found);
      }
    }
  });
}
