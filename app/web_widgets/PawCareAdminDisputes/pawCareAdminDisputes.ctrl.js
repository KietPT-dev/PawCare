function PawCareAdminDisputesCtrl($scope, $http, $window, $timeout) {
  var vm = this;

  function utils() {
    return $window.PawCareAdmin || {};
  }

  vm.rows = [];
  vm.histories = [];
  vm.filtered = [];
  vm.paged = { items: [], page: 0, size: 15, total: 0, totalPages: 1, from: 0, to: 0 };
  vm.query = '';
  vm.scopeFilter = '';
  vm.page = 0;
  vm.loading = false;
  vm.saving = false;
  vm.message = '';
  vm.error = false;
  vm.selected = null;
  vm.adminNote = '';
  vm.pendingAction = '';
  vm.stats = { total: 0, disputed: 0, activeComplaints: 0, frozenEscrow: 0 };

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

  function computeStats() {
    var disputed = 0, activeComplaints = 0, frozenEscrow = 0;
    vm.rows.forEach(function (d) {
      var bst = String(d.booking_status || '').toUpperCase();
      var cst = String(d.complaint_status || '').toUpperCase();
      if (bst === 'DISPUTED') {
        disputed++;
        frozenEscrow += Number(d.escrow_amount || d.estimated_price || 0);
      }
      if (cst === 'OPEN' || cst === 'IN_PROGRESS') {
        activeComplaints++;
      }
    });
    vm.stats = {
      total: vm.rows.length,
      disputed: disputed,
      activeComplaints: activeComplaints,
      frozenEscrow: frozenEscrow
    };
  }

  vm.updatePage = function () {
    var U = utils();
    vm.paged = U.paginate ? U.paginate(vm.filtered, vm.page, 15) : {
      items: vm.filtered, page: 0, size: 15, total: vm.filtered.length, totalPages: 1, from: 1, to: vm.filtered.length
    };
    vm.page = vm.paged.page;
  };

  vm.applyFilter = function (resetPage) {
    if (resetPage) vm.page = 0;
    var q = (vm.query || '').toLowerCase().trim();
    vm.filtered = vm.rows.filter(function (d) {
      var bst = String(d.booking_status || '').toUpperCase();
      if (vm.scopeFilter === 'DISPUTED' && bst !== 'DISPUTED') return false;
      if (vm.scopeFilter === 'OTHER' && bst === 'DISPUTED') return false;
      if (q) {
        var hay = [
          d.booking_id, d.complaint_id, d.customer_name, d.provider_name,
          d.content, d.booking_status, d.complaint_status, d.escrow_status
        ].join(' ').toLowerCase();
        if (hay.indexOf(q) === -1) return false;
      }
      return true;
    });
    vm.updatePage();
  };

  vm.clearFilters = function () {
    vm.query = '';
    vm.scopeFilter = '';
    vm.applyFilter(true);
  };

  vm.history = function (bookingId) {
    return vm.histories.filter(function (h) {
      return String(h.booking_id) === String(bookingId);
    });
  };

  vm.load = function (afterLoad) {
    vm.loading = true;
    return $http.get('/bonita/API/extension/finance?status=PENDING').then(function (r) {
      vm.error = false;
      vm.rows = (r.data && r.data.disputes) || [];
      vm.histories = (r.data && r.data.histories) || [];
      computeStats();
      vm.applyFilter(false);
      if (typeof afterLoad === 'function') afterLoad();
    }, err).finally(function () { vm.loading = false; });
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
      vm.load();
      notifyBadgesDirty();
    }, err).finally(function () { vm.saving = false; });
  };

  var UInit = utils();
  if (UInit.bindShellRefresh) {
    UInit.bindShellRefresh($scope, vm.load);
  }

  vm.load(function () {
    var U = utils();
    var routeParams = U.consumeRouteParams ? U.consumeRouteParams('disputes') : {};
    var targetComplaintId = routeParams.complaintId;
    var targetBookingId = routeParams.bookingId;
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
