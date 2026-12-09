function PawCareAdminDashboardCtrl($scope, $http, $q, $window) {
  var vm = this;

  function utils() {
    return ($window && $window.PawCareAdmin) || window.PawCareAdmin || {};
  }

  vm.loading = false;
  vm.error = false;
  vm.message = '';
  vm.preset = 'all';
  vm.filter = { from: '', to: '' };

  vm.kpi = {
    totalUsers: 0, customers: 0, providerUsers: 0, admins: 0, totalProviders: 0,
    pendingProviders: 0, approvedProviders: 0,
    totalBookings: 0, completedBookings: 0, activeBookings: 0, cancelledBookings: 0,
    reviewCount: 0, avgRating: '0.0', openComplaints: 0, disputes: 0, unreadSupportThreads: 0
  };
  vm.finance = {};
  vm.bookingSeries = [];
  vm.statusBreakdown = [];
  vm.roleBreakdown = [];
  vm.providerBreakdown = [];
  vm.workQueue = [];
  vm.totalWorkCount = 0;
  vm.recentBookings = [];

  var financeData = {};
  var unreadSupportTotal = 0;

  vm.money = function (v) { var U = utils(); return U.formatMoney ? U.formatMoney(v) : (Number(v || 0).toLocaleString('vi-VN') + ' ₫'); };
  vm.formatDateTime = function (v) { var U = utils(); return U.formatDateTime ? U.formatDateTime(v) : String(v || '—'); };
  vm.statusLabel = function (s) { var U = utils(); return U.statusLabel ? U.statusLabel(s) : s; };
  vm.statusClass = function (s) { var U = utils(); return U.statusClass ? U.statusClass(s) : 'pc-badge'; };
  vm.go = function (token, params) {
    if (!token) return;
    var U = utils();
    if (U.navigate) {
      U.navigate(token, params);
      return;
    }
    var normalized = token === 'conversation-reports' ? 'support-chat' : token;
    try {
      if ($window.parent && $window.parent !== $window) {
        if ($window.parent.__PAWCARE_ADMIN_SHELL__ && typeof $window.parent.pawcareDisplayPage === 'function') {
          $window.parent.pawcareDisplayPage(normalized, params || null);
          return;
        }
        $window.parent.location.assign('/bonita/apps/pawcare-admin/' + encodeURIComponent(normalized) + '/');
        return;
      }
    } catch (e) {}
    $window.location.assign('/bonita/apps/pawcare-admin/' + encodeURIComponent(normalized) + '/');
  };

  function safeGet(url, params) {
    return $http.get(url, params ? { params: params } : undefined).then(
      function (r) { return { ok: true, data: r.data }; },
      function (r) { return { ok: false, response: r }; }
    );
  }

  function recompute() {
    var db = (financeData && financeData.dashboard) || {};
    var uStats = db.users || {};
    var pStats = db.providers || {};
    var bStats = db.bookings || {};
    var rStats = db.reviews || {};
    var cStats = db.complaints || {};

    var totalUsers = Number(uStats.total || 0);
    var customers = Number(uStats.customers || 0);
    var providerUsers = Number(uStats.providers || 0);
    var admins = Number(uStats.admins || 0);

    var totalProviders = Number(pStats.total !== undefined ? pStats.total : providerUsers);
    var pendingProv = Number(pStats.pending || 0);
    var approvedProv = Number(pStats.approved || 0);

    var totalBookings = Number(bStats.total || 0);
    var completedB = Number(bStats.completed || 0);
    var activeB = Number(bStats.active || 0);
    var cancelledB = Number(bStats.cancelled || 0);

    var reviewCount = Number(rStats.count || 0);
    var avg = reviewCount > 0 ? Number(rStats.avgRating || 0).toFixed(1) : '0.0';
    var openComp = Number(cStats.openCount || 0);

    var finSummary = (financeData && financeData.summary) || {};
    var disputesCount = Number(
      (financeData && financeData.disputesStats && financeData.disputesStats.total !== undefined)
        ? financeData.disputesStats.total
        : ((financeData && financeData.disputes && financeData.disputes.length) || 0)
    );
    var pendingWithdrawals = Number(finSummary.pending_count || 0);

    vm.kpi = {
      totalUsers: totalUsers,
      customers: customers,
      providerUsers: providerUsers,
      admins: admins,
      totalProviders: totalProviders,
      pendingProviders: pendingProv,
      approvedProviders: approvedProv,
      totalBookings: totalBookings,
      completedBookings: completedB,
      activeBookings: activeB,
      cancelledBookings: cancelledB,
      reviewCount: reviewCount,
      avgRating: avg,
      openComplaints: openComp,
      disputes: disputesCount,
      unreadSupportThreads: unreadSupportTotal
    };

    vm.finance = finSummary;

    // Booking series across full DB date range (up to 12 most recent active days)
    var rawDaily = Array.isArray(bStats.dailySeries) ? bStats.dailySeries : [];
    var maxCount = rawDaily.reduce(function (m, item) {
      return Math.max(m, Number(item.count || 0));
    }, 1);
    vm.bookingSeries = rawDaily.map(function (item) {
      var k = String(item.day_key || '');
      var pts = k.split('-');
      var cnt = Number(item.count || 0);
      return {
        fullDate: pts.length === 3 ? (pts[2] + '/' + pts[1] + '/' + pts[0]) : k,
        label: pts.length === 3 ? (pts[2] + '/' + pts[1]) : k,
        count: cnt,
        amount: Number(item.amount || 0),
        pct: Math.max(6, Math.round((cnt / maxCount) * 100))
      };
    });

    // Status breakdown across full DB date range
    var toneColors = {
      success: '#10B981',
      warning: '#F59E0B',
      info: '#167CB7',
      danger: '#E11D48',
      neutral: '#64748B'
    };
    var totalForPct = Math.max(totalBookings, 1);
    var rawBreakdown = Array.isArray(bStats.statusBreakdown) ? bStats.statusBreakdown : [];
    vm.statusBreakdown = rawBreakdown.map(function (item) {
      var st = String(item.status || 'UNKNOWN').toUpperCase();
      var cnt = Number(item.count || 0);
      var U = utils();
      var tone = U.statusTone ? U.statusTone(st) : 'neutral';
      return {
        status: st,
        count: cnt,
        pct: Math.round((cnt / totalForPct) * 100),
        color: toneColors[tone] || '#64748B'
      };
    });

    // Role breakdown across full user_profiles table
    var totalUsersSafe = Math.max(totalUsers, 1);
    vm.roleBreakdown = [
      { label: 'Khách hàng (CUSTOMER)', count: customers, pct: Math.round((customers / totalUsersSafe) * 100), color: '#167CB7' },
      { label: 'Đối tác (PROVIDER)', count: providerUsers, pct: Math.round((providerUsers / totalUsersSafe) * 100), color: '#0F766E' },
      { label: 'Quản trị viên (ADMIN)', count: admins, pct: Math.round((admins / totalUsersSafe) * 100), color: '#0B3557' }
    ].filter(function (r) { return r.count > 0 || totalUsers === 0; });

    // Provider status breakdown across full providers table
    vm.providerBreakdown = (Array.isArray(pStats.breakdown) ? pStats.breakdown : []).map(function (item) {
      return {
        status: String(item.status || 'PENDING').toUpperCase(),
        count: Number(item.count || 0)
      };
    });

    // Action Queue
    var queue = [];
    if (pendingProv > 0) {
      queue.push({
        page: 'providers',
        title: 'Hồ sơ Provider chờ xét duyệt',
        subtitle: 'Kiểm tra thông tin cơ sở mới đăng ký và phê duyệt hoạt động',
        countLabel: pendingProv + ' hồ sơ',
        badgeClass: 'pc-badge--warning'
      });
    }
    if (pendingWithdrawals > 0) {
      queue.push({
        page: 'finance',
        title: 'Yêu cầu rút tiền chờ xét duyệt',
        subtitle: 'Tổng giá trị đang chờ duyệt: ' + vm.money(finSummary.pending_amount),
        countLabel: pendingWithdrawals + ' lệnh rút',
        badgeClass: 'pc-badge--warning'
      });
    }
    if (disputesCount > 0) {
      queue.push({
        page: 'disputes',
        title: 'Tranh chấp Booking đang giữ Escrow',
        subtitle: 'Cần Admin xem lịch sử và quyết định hoàn tiền hoặc giải ngân',
        countLabel: disputesCount + ' tranh chấp',
        badgeClass: 'pc-badge--danger'
      });
    }
    if (openComp > 0) {
      queue.push({
        page: 'complaints',
        title: 'Khiếu nại khách hàng cần phản hồi',
        subtitle: 'Theo dõi và cập nhật tiến độ giải quyết khiếu nại',
        countLabel: openComp + ' khiếu nại',
        badgeClass: 'pc-badge--info'
      });
    }
    if (unreadSupportTotal > 0) {
      queue.push({
        page: 'support-chat',
        title: 'Tin nhắn hỗ trợ tranh chấp chưa đọc',
        subtitle: 'Phản hồi trao đổi riêng từ Customer hoặc Provider trong hồ sơ tranh chấp',
        countLabel: unreadSupportTotal + ' luồng',
        badgeClass: 'pc-badge--info'
      });
    }
    vm.workQueue = queue;
    vm.totalWorkCount = pendingProv + pendingWithdrawals + disputesCount + openComp + unreadSupportTotal;

    // Recent bookings (top 6 latest from SQL)
    vm.recentBookings = Array.isArray(bStats.recent) ? bStats.recent : [];
  }

  vm.applyPreset = function (preset) {
    vm.preset = preset;
    var U = utils();
    if (U.presetDateRange) {
      vm.filter = U.presetDateRange(preset);
    }
    vm.load();
  };

  vm.load = function () {
    vm.loading = true;
    vm.error = false;
    vm.message = '';

    var finParams = {
      includeDashboard: 'true',
      wSize: 1,
      lSize: 1,
      dSize: 1
    };
    if (vm.filter.from) finParams.from = vm.filter.from;
    if (vm.filter.to) finParams.to = vm.filter.to;

    $q.all([
      safeGet('/bonita/API/extension/finance', finParams),
      safeGet('/bonita/API/extension/dispute-evidence', { mode: 'threads', page: 0, size: 1 })
    ]).then(function (res) {
      if (!res[0].ok) {
        vm.error = true;
        var U = utils();
        vm.message = U.errorText ? U.errorText(res[0].response, 'Không thể kết nối API quản trị.') : 'Không thể tải số liệu.';
        return;
      }
      financeData = res[0].data || {};
      unreadSupportTotal = res[1].ok && res[1].data && res[1].data.summary ? Number(res[1].data.summary.unreadThreads || 0) : 0;

      recompute();
    }).finally(function () {
      vm.loading = false;
    });
  };

  var UBind = utils();
  if (UBind.bindShellRefresh) {
    UBind.bindShellRefresh($scope, vm.load);
  }
  vm.load();
}
