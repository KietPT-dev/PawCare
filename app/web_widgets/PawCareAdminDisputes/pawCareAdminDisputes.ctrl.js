function PawCareAdminDisputesCtrl($scope, $http) {
  var vm = this;
  var U = window.PawCareAdmin || {};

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

  vm.money = function (v) { return U.formatMoney ? U.formatMoney(v) : (Number(v || 0).toLocaleString('vi-VN') + ' ₫'); };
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
    vm.message = U.errorText ? U.errorText(r, 'Không thể tải tranh chấp.') : 'Không thể tải tranh chấp.';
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

  vm.load = function () {
    vm.loading = true;
    $http.get('/bonita/API/extension/finance?status=PENDING').then(function (r) {
      vm.error = false;
      vm.rows = (r.data && r.data.disputes) || [];
      vm.histories = (r.data && r.data.histories) || [];
      computeStats();
      vm.applyFilter(false);
    }, err).finally(function () { vm.loading = false; });
  };

  vm.openDetail = function (d) {
    vm.selected = d;
    vm.adminNote = d.admin_response || '';
    vm.pendingAction = '';
    vm.evidence = null; vm.evidenceError = ''; vm.evidenceResult = ''; vm.reply = {audience:'CUSTOMER', messageType:'MESSAGE', content:''};
    vm.loadEvidence();
  };

  vm.loadEvidence = function () {
    if (!vm.selected) return;
    var id = vm.selected.complaint_id; vm.evidenceLoading = true; vm.evidenceError = '';
    $http.get('/bonita/API/extension/dispute-evidence', {params:{mode:'detail', id:id}, cache:false}).then(function(r) {
      if (vm.selected && vm.selected.complaint_id === id) vm.evidence = r.data;
    }, function(r) { vm.evidenceError = U.errorText ? U.errorText(r, 'Không thể tải trao đổi.') : 'Không thể tải trao đổi.'; }).finally(function(){vm.evidenceLoading = false;});
  };
  vm.sendEvidence = function () {
    if (!vm.selected || !vm.reply.content || vm.replySaving) return;
    var id = vm.selected.complaint_id;
    var key = vm.replyKey || (Date.now().toString(36) + '-' + Math.random().toString(36).slice(2)); vm.replyKey = key;
    vm.replySaving = true; vm.evidenceError = ''; vm.evidenceResult = '';
    $http.post('/bonita/API/extension/dispute-evidence?mode=message&id=' + encodeURIComponent(id), {clientMessageId:key, audience:vm.reply.audience, messageType:vm.reply.messageType, content:vm.reply.content, attachments:[]}).then(function(){
      vm.reply.content = ''; vm.replyKey = null; vm.evidenceResult = 'Đã gửi phản hồi.'; vm.loadEvidence();
    }, function(r){vm.evidenceError = U.errorText ? U.errorText(r, 'Không thể gửi phản hồi.') : 'Không thể gửi phản hồi.';}).finally(function(){vm.replySaving = false;});
  };
  vm.downloadEvidence = function (file) {
    vm.evidenceError = '';
    $http.get('/bonita/API/extension/dispute-evidence', {params:{mode:'attachment',id:file.id},cache:false}).then(function(r){
      var bytes = atob(r.data.data), array = new Uint8Array(bytes.length);
      for (var i=0;i<bytes.length;i++) array[i]=bytes.charCodeAt(i);
      var url = URL.createObjectURL(new Blob([array], {type:r.data.mediaType || 'application/octet-stream'}));
      var a = document.createElement('a'); a.href=url; a.download=r.data.filename || 'evidence'; document.body.appendChild(a); a.click(); a.remove(); setTimeout(function(){URL.revokeObjectURL(url);},1000);
    }, function(r){vm.evidenceError = U.errorText ? U.errorText(r, 'Không thể tải tệp.') : 'Không thể tải tệp.';});
  };

  vm.closeDetail = function () {
    vm.selected = null;
    vm.evidence = null; vm.replyKey = null;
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

  if (U.bindShellRefresh) {
    U.bindShellRefresh($scope, vm.load);
  }
  vm.load();
}
