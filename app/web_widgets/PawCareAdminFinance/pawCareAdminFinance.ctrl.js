function PawCareAdminFinanceCtrl($scope, $http, $timeout) {
  var vm = this;
  var U = window.PawCareAdmin || {};
  var wSearchTimer = null;
  var lSearchTimer = null;
  var latestRequestId = 0;

  vm.data = { summary: {}, ledger: [], ledgerDailySeries: [], withdrawals: [], disputes: [], histories: [], bookingStatuses: [] };
  vm.filter = { type: '', status: 'PENDING', from: '', to: '' };
  vm.preset = 'all';
  vm.chartTab = 'timeline';
  vm.loading = false;
  vm.message = '';
  vm.error = false;
  vm.selected = null;
  vm.selectedLedger = null;
  vm.note = '';
  vm.payoutReference = '';
  vm.pendingDecision = '';
  vm.saving = false;

  vm.withdrawalQuery = '';
  vm.ledgerQuery = '';
  vm.wPage = 0;
  vm.wSize = 10;
  vm.lPage = 0;
  vm.lSize = 15;

  vm.pagedWithdrawals = { items: [], page: 0, size: 10, total: 0, totalPages: 1, from: 0, to: 0 };
  vm.pagedLedger = { items: [], page: 0, size: 15, total: 0, totalPages: 1, from: 0, to: 0 };
  vm.ledgerSeries = [];
  vm.flowBars = [];
  vm.donutSegments = [];
  vm.totalStatusBookings = 0;

  vm.money = function (v) { return U.formatMoney ? U.formatMoney(v) : (Number(v || 0).toLocaleString('vi-VN') + ' ₫'); };
  vm.compactMoney = function (v) { return U.formatCompactMoney ? U.formatCompactMoney(v) : vm.money(v); };
  vm.formatDateTime = function (v) { return U.formatDateTime ? U.formatDateTime(v) : String(v || '—'); };
  vm.statusLabel = function (s) { return U.statusLabel ? U.statusLabel(s) : s; };
  vm.statusClass = function (s) { return U.statusClass ? U.statusClass(s) : 'pc-badge'; };
  vm.withdrawalStatusLabel = function (s) {
    var k = String(s || '').toUpperCase();
    var map = {
      PENDING: 'Chờ duyệt',
      APPROVED: 'Đã duyệt · Chờ chi trả',
      PROCESSING: 'Đang chuyển khoản',
      PAID: 'Đã chi trả',
      REJECTED: 'Đã từ chối · Hoàn ví',
      FAILED: 'Chi trả thất bại · Hoàn ví'
    };
    return map[k] || vm.statusLabel(s);
  };
  vm.withdrawalStatusClass = function (s) {
    var k = String(s || '').toUpperCase();
    if (k === 'APPROVED' || k === 'PROCESSING') return 'pc-badge pc-badge--info';
    if (k === 'PAID') return 'pc-badge pc-badge--success';
    if (k === 'PENDING') return 'pc-badge pc-badge--warning';
    if (k === 'REJECTED' || k === 'FAILED') return 'pc-badge pc-badge--danger';
    return vm.statusClass(s);
  };
  vm.canProcessWithdrawal = function (w) {
    var k = String((w && w.status) || '').toUpperCase();
    return k === 'PENDING' || k === 'APPROVED' || k === 'PROCESSING';
  };
  vm.errorText = function (r) { return U.errorText ? U.errorText(r, 'Không thể tải dữ liệu tài chính.') : 'Không thể tải dữ liệu.'; };

  function buildCharts() {
    // 1. Ledger daily trend across full DB date range (from server ledgerDailySeries)
    if (Array.isArray(vm.data.ledgerDailySeries)) {
      var rawSeries = vm.data.ledgerDailySeries;
      var maxVal = rawSeries.reduce(function (m, row) {
        return Math.max(m, Number(row.payout || 0), Number(row.fee || 0));
      }, 1);
      vm.ledgerSeries = rawSeries.map(function (row) {
        var k = String(row.day_key || '');
        var pts = k.split('-');
        var payout = Number(row.payout || 0);
        var fee = Number(row.fee || 0);
        return {
          fullDate: pts.length === 3 ? (pts[2] + '/' + pts[1] + '/' + pts[0]) : k,
          label: pts.length === 3 ? (pts[2] + '/' + pts[1]) : k,
          payout: payout,
          fee: fee,
          payoutPct: payout > 0 ? Math.max(6, Math.round((payout / maxVal) * 100)) : 0,
          feePct: fee > 0 ? Math.max(6, Math.round((fee / maxVal) * 100)) : 0
        };
      });
    } else {
      var ledger = vm.data.ledger || [];
      var dayMap = {};
      ledger.forEach(function (t) {
        var dKey = U.toDateKey ? U.toDateKey(t.created_at) : '';
        if (!dKey) return;
        if (!dayMap[dKey]) dayMap[dKey] = { fullDate: dKey, payout: 0, fee: 0 };
        var amt = Math.max(0, Number(t.amount || 0));
        if (t.type === 'PROVIDER_PAYOUT') dayMap[dKey].payout += amt;
        else if (t.type === 'COMMISSION_FEE') dayMap[dKey].fee += amt;
      });
      var keys = Object.keys(dayMap).filter(function (k) {
        return dayMap[k].payout > 0 || dayMap[k].fee > 0;
      }).sort().slice(-12);

      var maxDayVal = keys.reduce(function (m, k) {
        return Math.max(m, dayMap[k].payout, dayMap[k].fee);
      }, 1);

      vm.ledgerSeries = keys.map(function (k) {
        var pts = k.split('-');
        return {
          fullDate: pts[2] + '/' + pts[1] + '/' + pts[0],
          label: pts[2] + '/' + pts[1],
          payout: dayMap[k].payout,
          fee: dayMap[k].fee,
          payoutPct: dayMap[k].payout > 0 ? Math.max(6, Math.round((dayMap[k].payout / maxDayVal) * 100)) : 0,
          feePct: dayMap[k].fee > 0 ? Math.max(6, Math.round((dayMap[k].fee / maxDayVal) * 100)) : 0
        };
      });
    }

    // 2. Flow Comparison
    var s = vm.data.summary || {};
    var flows = [
      { label: 'GMV (Tổng giá trị Booking)', amount: Number(s.gmv || 0), color: '#167CB7' },
      { label: 'Đã payout cho Provider', amount: Number(s.provider_payout || 0), color: '#0F766E' },
      { label: 'Escrow đang khóa bảo chứng', amount: Number(s.escrow_held || 0), color: '#F59E0B' },
      { label: 'Phí nền tảng (10%)', amount: Number(s.commission_revenue || 0), color: '#10B981' },
      { label: 'Tổng ví Provider', amount: Number(s.provider_wallets || 0), color: '#0B3557' },
      { label: 'Tổng ví User', amount: Number(s.user_wallets || 0), color: '#0891B2' },
      { label: 'Rút tiền đã duyệt (chờ chi trả)', amount: Number(s.approved_amount || 0), color: '#64748B' },
      { label: 'Rút tiền đã chi trả (PAID)', amount: Number(s.paid_amount || 0), color: '#059669' }
    ];
    var maxFlow = flows.reduce(function (m, f) { return Math.max(m, f.amount); }, 1);
    vm.flowBars = flows.map(function (f) {
      return {
        label: f.label,
        amount: f.amount,
        color: f.color,
        pct: f.amount > 0 ? Math.max(3, Math.round((f.amount / maxFlow) * 100)) : 0
      };
    });

    // 3. Booking Statuses Donut
    var statuses = (vm.data.bookingStatuses || []).slice().sort(function (a, b) {
      return Number(b.booking_count || 0) - Number(a.booking_count || 0);
    });
    var total = statuses.reduce(function (sum, item) { return sum + Number(item.booking_count || 0); }, 0);
    vm.totalStatusBookings = total;

    var toneColors = { success: '#10B981', warning: '#F59E0B', info: '#167CB7', danger: '#E11D48', neutral: '#64748B' };
    var circumference = 2 * Math.PI * 42;
    var accOffset = 0;

    vm.donutSegments = total > 0 ? statuses.map(function (st) {
      var cnt = Number(st.booking_count || 0);
      var ratio = cnt / total;
      var segLen = Math.max(2, ratio * circumference);
      var tone = U.statusTone ? U.statusTone(st.status) : 'neutral';
      var seg = {
        status: st.status,
        booking_count: cnt,
        pct: Math.round(ratio * 100),
        color: toneColors[tone] || '#64748B',
        dashArray: segLen.toFixed(2) + ' ' + circumference.toFixed(2),
        dashOffset: (-accOffset).toFixed(2)
      };
      accOffset += segLen;
      return seg;
    }) : [];
  }

  function syncServerPages() {
    var wItems = Array.isArray(vm.data.withdrawals) ? vm.data.withdrawals : [];
    var wm = vm.data.withdrawalsMeta || {};
    var wSize = Number(wm.size || vm.wSize || 10);
    var wTotal = wm.total !== undefined ? Number(wm.total) : wItems.length;
    var wPage = wm.page !== undefined ? Number(wm.page) : vm.wPage;
    var wTotalPages = wm.totalPages !== undefined ? Math.max(1, Number(wm.totalPages)) : Math.max(1, Math.ceil(wTotal / wSize));
    vm.wPage = wPage;
    vm.pagedWithdrawals = {
      items: wItems,
      page: wPage,
      size: wSize,
      total: wTotal,
      totalPages: wTotalPages,
      from: wm.from !== undefined ? Number(wm.from) : (wTotal > 0 ? wPage * wSize + 1 : 0),
      to: wm.to !== undefined ? Number(wm.to) : (wTotal > 0 ? wPage * wSize + wItems.length : 0)
    };

    var lItems = Array.isArray(vm.data.ledger) ? vm.data.ledger : [];
    var lm = vm.data.ledgerMeta || {};
    var lSize = Number(lm.size || vm.lSize || 15);
    var lTotal = lm.total !== undefined ? Number(lm.total) : lItems.length;
    var lPage = lm.page !== undefined ? Number(lm.page) : vm.lPage;
    var lTotalPages = lm.totalPages !== undefined ? Math.max(1, Number(lm.totalPages)) : Math.max(1, Math.ceil(lTotal / lSize));
    vm.lPage = lPage;
    vm.pagedLedger = {
      items: lItems,
      page: lPage,
      size: lSize,
      total: lTotal,
      totalPages: lTotalPages,
      from: lm.from !== undefined ? Number(lm.from) : (lTotal > 0 ? lPage * lSize + 1 : 0),
      to: lm.to !== undefined ? Number(lm.to) : (lTotal > 0 ? lPage * lSize + lItems.length : 0)
    };
  }

  vm.onWithdrawalQueryChange = function () {
    if (wSearchTimer) $timeout.cancel(wSearchTimer);
    wSearchTimer = $timeout(function () {
      vm.wPage = 0;
      vm.load(true);
    }, 250);
  };

  vm.clearWithdrawalQuery = function () {
    if (wSearchTimer) {
      $timeout.cancel(wSearchTimer);
      wSearchTimer = null;
    }
    vm.withdrawalQuery = '';
    vm.wPage = 0;
    vm.load(true);
  };

  vm.onWithdrawalStatusChange = function () {
    vm.wPage = 0;
    vm.load(true);
  };

  vm.goToWithdrawalPage = function (targetPage) {
    var totalPages = vm.pagedWithdrawals.totalPages || 1;
    var next = Math.max(0, Math.min(Number(targetPage) || 0, totalPages - 1));
    if (next === vm.wPage && !vm.error) return;
    vm.wPage = next;
    vm.load(true);
  };

  vm.onLedgerQueryChange = function () {
    if (lSearchTimer) $timeout.cancel(lSearchTimer);
    lSearchTimer = $timeout(function () {
      vm.lPage = 0;
      vm.load(true);
    }, 250);
  };

  vm.clearLedgerQuery = function () {
    if (lSearchTimer) {
      $timeout.cancel(lSearchTimer);
      lSearchTimer = null;
    }
    vm.ledgerQuery = '';
    vm.lPage = 0;
    vm.load(true);
  };

  vm.onLedgerTypeChange = function () {
    vm.lPage = 0;
    vm.load(true);
  };

  vm.goToLedgerPage = function (targetPage) {
    var totalPages = vm.pagedLedger.totalPages || 1;
    var next = Math.max(0, Math.min(Number(targetPage) || 0, totalPages - 1));
    if (next === vm.lPage && !vm.error) return;
    vm.lPage = next;
    vm.load(true);
  };

  vm.applyPreset = function (preset) {
    vm.preset = preset;
    if (U.presetDateRange) {
      var range = U.presetDateRange(preset);
      vm.filter.from = range.from;
      vm.filter.to = range.to;
    }
    vm.wPage = 0;
    vm.lPage = 0;
    vm.load();
  };

  vm.applyDateRange = function () {
    vm.wPage = 0;
    vm.lPage = 0;
    vm.load();
  };

  vm.load = function (keepMessage) {
    var reqId = ++latestRequestId;
    var params = {
      wPage: vm.wPage,
      wSize: Number(vm.wSize) || 10,
      lPage: vm.lPage,
      lSize: Number(vm.lSize) || 15,
      dSize: 1
    };
    ['type', 'status', 'from', 'to'].forEach(function (k) {
      if (vm.filter[k]) params[k] = vm.filter[k];
    });
    if ((vm.withdrawalQuery || '').trim()) params.wQuery = vm.withdrawalQuery.trim();
    if ((vm.ledgerQuery || '').trim()) params.lQuery = vm.ledgerQuery.trim();

    vm.loading = true;
    return $http.get('/bonita/API/extension/finance', { params: params })
      .then(function (r) {
        if (reqId !== latestRequestId) return;
        vm.error = false;
        if (!keepMessage) vm.message = '';
        vm.data = r.data || vm.data;
        buildCharts();
        syncServerPages();
        return r.data;
      }, function (r) {
        if (reqId !== latestRequestId) return;
        vm.error = true;
        vm.message = vm.errorText(r);
      })
      .finally(function () {
        if (reqId === latestRequestId) vm.loading = false;
      });
  };

  vm.refresh = function () { vm.load(false); };

  vm.open = function (w) {
    vm.selected = w;
    vm.note = w.admin_note || '';
    vm.payoutReference = w.payout_reference || '';
    vm.pendingDecision = '';
    vm.saving = false;
  };

  vm.chooseDecision = function (decision) {
    vm.pendingDecision = decision;
  };

  vm.cancelDecision = function () {
    vm.pendingDecision = '';
  };

  function decisionSuccessMessage(decision, id) {
    var map = {
      APPROVED: 'Đã duyệt lệnh rút #' + id + ' (số tiền vẫn giữ khóa để chờ chuyển khoản thủ công).',
      REJECTED: 'Đã từ chối lệnh rút #' + id + ' và hoàn số dư về ví khả dụng.',
      PROCESSING: 'Đã chuyển lệnh rút #' + id + ' sang trạng thái Đang chuyển khoản.',
      PAID: 'Đã xác nhận chi trả & đối soát hoàn tất cho lệnh rút #' + id + '.',
      FAILED: 'Đã đánh dấu chi trả thất bại cho lệnh rút #' + id + ' và hoàn số dư về ví khả dụng.'
    };
    return map[decision] || ('Đã cập nhật lệnh rút #' + id + '.');
  }

  vm.decide = function (decision) {
    var targetDecision = decision || vm.pendingDecision;
    if (!vm.selected || !targetDecision || vm.saving) return;
    var targetId = vm.selected.id;
    vm.saving = true;
    $http.put('/bonita/API/extension/finance', {
      id: targetId,
      decision: targetDecision,
      admin_note: vm.note,
      payout_reference: vm.payoutReference
    }).then(function () {
      vm.error = false;
      vm.message = decisionSuccessMessage(targetDecision, targetId);
      vm.selected = null;
      vm.pendingDecision = '';
      vm.load(true);
      try { if (window.parent && window.parent !== window) window.parent.postMessage(JSON.stringify({ message: 'pawcareBadgesDirty' }), '*'); } catch (e) {}
    }, function (r) {
      vm.error = true;
      vm.message = vm.errorText(r);
    }).finally(function () { vm.saving = false; });
  };

  vm.history = function (bookingId) {
    return (vm.data.histories || []).filter(function (x) {
      return String(x.booking_id) === String(bookingId);
    });
  };

  $scope.$on('$destroy', function () {
    if (wSearchTimer) $timeout.cancel(wSearchTimer);
    if (lSearchTimer) $timeout.cancel(lSearchTimer);
  });

  if (U.bindShellRefresh) {
    U.bindShellRefresh($scope, function () { vm.load(false); });
  }
  vm.load(false);
}
