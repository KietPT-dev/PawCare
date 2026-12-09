function PawCareAdminShellCtrl($scope, $http, $window, $timeout, $sce) {
  var vm = this;

  vm.collapsed = false;
  try {
    vm.collapsed = $window.localStorage.getItem('pawcareAdminSidebarCollapsed') === '1';
  } catch (e) {}

  vm.mobileOpen = false;
  vm.notifOpen = false;
  vm.userOpen = false;
  vm.showProfileModal = false;
  vm.syncing = false;

  vm.application = null;
  vm.applicationToken = 'pawcare-admin';
  vm.homePageToken = 'dashboard';
  vm.pageToken = 'dashboard';
  vm.menus = [];
  vm.navGroups = [];
  vm.notifications = [];
  vm.unreadNotifCount = 0;
  vm.badges = {};

  vm.userName = 'Admin PawCare';
  vm.userInitials = 'AD';
  vm.userEmail = '';
  vm.sessionUserName = '';
  vm.logoutHidden = false;
  vm.logoutUrl = '/bonita/logoutservice?redirect=true';

  var ICONS = {
    dashboard: '<svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect width="7" height="9" x="3" y="3" rx="1"/><rect width="7" height="5" x="14" y="3" rx="1"/><rect width="7" height="9" x="14" y="12" rx="1"/><rect width="7" height="5" x="3" y="16" rx="1"/></svg>',
    users: '<svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M16 21v-2a4 4 0 0 0-4-4H6a4 4 0 0 0-4 4v2"/><circle cx="9" cy="7" r="4"/><path d="M22 21v-2a4 4 0 0 0-3-3.87"/><path d="M16 3.13a4 4 0 0 1 0 7.75"/></svg>',
    providers: '<svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M3 9l9-7 9 7v11a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/><path d="m9 14 2 2 4-4"/></svg>',
    categories: '<svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M12 2H2v10l9.29 9.29c.94.94 2.48.94 3.42 0l6.58-6.58c.94-.94.94-2.48 0-3.42L12 2Z"/><path d="M7 7h.01"/></svg>',
    bookings: '<svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect width="18" height="18" x="3" y="4" rx="2" ry="2"/><line x1="16" x2="16" y1="2" y2="6"/><line x1="8" x2="8" y1="2" y2="6"/><line x1="3" x2="21" y1="10" y2="10"/></svg>',
    complaints: '<svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="12" r="10"/><line x1="12" x2="12" y1="8" y2="12"/><line x1="12" x2="12.01" y1="16" y2="16"/></svg>',
    finance: '<svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M21 12V7H5a2 2 0 0 1 0-4h14v4"/><path d="M3 5v14a2 2 0 0 0 2 2h16v-5"/><path d="M18 12a2 2 0 0 0 0 4h4v-4Z"/></svg>',
    disputes: '<svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="m16 16 3-8 3 8c-.87.65-1.92 1-3 1s-2.13-.35-3-1Z"/><path d="m2 16 3-8 3 8c-.87.65-1.92 1-3 1s-2.13-.35-3-1Z"/><path d="M7 21h10"/><path d="M12 3v18"/><path d="M3 7h2c2 0 5-1 7-2 2 1 5 2 7 2h2"/></svg>',
    'support-chat': '<svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M21 15a2 2 0 0 1-2 2H7l-4 4V5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2z"/><path d="M8 9h8"/><path d="M8 13h5"/></svg>',
    'conversation-reports': '<svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M21 15a2 2 0 0 1-2 2H7l-4 4V5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2z"/><path d="M8 9h8"/><path d="M8 13h5"/></svg>',
    'ai-alerts': '<svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M10.29 3.86 1.82 18a2 2 0 0 0 1.71 3h16.94a2 2 0 0 0 1.71-3L13.71 3.86a2 2 0 0 0-3.42 0z"/><line x1="12" x2="12" y1="9" y2="13"/><line x1="12" x2="12.01" y1="17" y2="17"/></svg>',
    'ai-recommendations': '<svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><ellipse cx="12" cy="5" rx="9" ry="3"/><path d="M3 5v14a9 3 0 0 0 18 0V5"/><path d="M3 12a9 3 0 0 0 18 0"/></svg>',
    defaultIcon: '<svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="12" r="9"/></svg>'
  };

  function normalizeToken(token) {
    var t = String(token || '').trim();
    if (t === 'conversation-reports') return 'support-chat';
    return t;
  }

  function serializeParams(params) {
    if (!params || typeof params !== 'object') return '';
    var pairs = [];
    Object.keys(params).forEach(function (k) {
      var v = params[k];
      if (v !== undefined && v !== null && v !== '') {
        pairs.push(encodeURIComponent(k) + '=' + encodeURIComponent(String(v)));
      }
    });
    return pairs.length ? ('?' + pairs.join('&')) : '';
  }

  vm.iconFor = function (token) {
    var key = normalizeToken(token);
    return $sce.trustAsHtml(ICONS[key] || ICONS.defaultIcon);
  };

  vm.badgeFor = function (token) {
    var key = normalizeToken(token);
    return Number(vm.badges[key] || 0);
  };

  vm.toggleCollapse = function () {
    vm.collapsed = !vm.collapsed;
    try {
      $window.localStorage.setItem('pawcareAdminSidebarCollapsed', vm.collapsed ? '1' : '0');
    } catch (e) {}
  };

  vm.toggleNotif = function () {
    vm.notifOpen = !vm.notifOpen;
    vm.userOpen = false;
  };

  vm.toggleUser = function () {
    vm.userOpen = !vm.userOpen;
    vm.notifOpen = false;
  };

  vm.formatDate = function (val) {
    if ($window.PawCareAdmin && $window.PawCareAdmin.formatDateTime) {
      return $window.PawCareAdmin.formatDateTime(val);
    }
    if (!val) return '';
    return String(val);
  };

  function parseUrlTokens() {
    var parts = ($window.location.pathname || '').split('/').filter(Boolean);
    var appsIdx = parts.indexOf('apps');
    if (appsIdx !== -1 && parts[appsIdx + 1]) {
      vm.applicationToken = parts[appsIdx + 1];
      vm.pageToken = normalizeToken(parts[appsIdx + 2] || vm.homePageToken || 'dashboard');
      return;
    }
    if (parts.length >= 2) {
      vm.applicationToken = parts[parts.length - 2] || vm.applicationToken;
      vm.pageToken = normalizeToken(parts[parts.length - 1] || vm.pageToken);
    }
  }

  function buildNavGroups(menus) {
    var seen = {};
    var normalized = (menus || []).map(function (m) {
      var rawToken = m.applicationPageId && m.applicationPageId.token ? m.applicationPageId.token : '';
      var token = normalizeToken(rawToken);
      var label = m.displayName || 'Trang';
      if (rawToken === 'conversation-reports' || label === 'Báo cáo hội thoại') {
        label = 'Trò chuyện';
      }
      return {
        token: token,
        rawToken: rawToken || token,
        displayName: label
      };
    }).filter(function (m) {
      if (!m.token || seen[m.token]) return false;
      seen[m.token] = true;
      return true;
    });

    if (!normalized.length) {
      normalized = [
        { token: 'dashboard', rawToken: 'dashboard', displayName: 'Tổng quan' },
        { token: 'users', rawToken: 'users', displayName: 'Người dùng' },
        { token: 'providers', rawToken: 'providers', displayName: 'Duyệt Provider' },
        { token: 'categories', rawToken: 'categories', displayName: 'Danh mục' },
        { token: 'bookings', rawToken: 'bookings', displayName: 'Booking' },
        { token: 'complaints', rawToken: 'complaints', displayName: 'Khiếu nại' },
        { token: 'finance', rawToken: 'finance', displayName: 'Tài chính sàn' },
        { token: 'disputes', rawToken: 'disputes', displayName: 'Tranh chấp' },
        { token: 'support-chat', rawToken: 'support-chat', displayName: 'Trò chuyện' },
        { token: 'ai-alerts', rawToken: 'ai-alerts', displayName: 'Cảnh báo AI' },
        { token: 'ai-recommendations', rawToken: 'ai-recommendations', displayName: 'Khuyến nghị vận hành AI' }
      ];
    }

    var overviewTokens = ['dashboard'];
    var opsTokens = ['users', 'providers', 'categories', 'bookings'];
    var financeTokens = ['finance', 'complaints', 'disputes', 'support-chat'];
    var aiTokens = ['ai-alerts', 'ai-recommendations'];

    var overview = [];
    var ops = [];
    var finance = [];
    var ai = [];
    var others = [];

    normalized.forEach(function (item) {
      if (overviewTokens.indexOf(item.token) !== -1) overview.push(item);
      else if (opsTokens.indexOf(item.token) !== -1) ops.push(item);
      else if (financeTokens.indexOf(item.token) !== -1) finance.push(item);
      else if (aiTokens.indexOf(item.token) !== -1) ai.push(item);
      else others.push(item);
    });

    var groups = [];
    if (overview.length) groups.push({ label: '', items: overview });
    if (ops.length) groups.push({ label: 'Vận hành & Đối tác', items: ops });
    if (finance.length) groups.push({ label: 'Tài chính & Kiểm soát', items: finance });
    if (ai.length) groups.push({ label: 'Giám sát AI', items: ai });
    if (others.length) groups.push({ label: 'Mở rộng', items: others });
    vm.navGroups = groups;
  }

  function resolveActualRouteToken(normalizedToken) {
    for (var i = 0; i < vm.navGroups.length; i++) {
      var items = vm.navGroups[i].items || [];
      for (var j = 0; j < items.length; j++) {
        if (items[j].token === normalizedToken && items[j].rawToken) {
          return items[j].rawToken;
        }
      }
    }
    return normalizedToken;
  }

  vm.currentPageLabel = function () {
    for (var i = 0; i < vm.navGroups.length; i++) {
      var items = vm.navGroups[i].items || [];
      for (var j = 0; j < items.length; j++) {
        if (items[j].token === vm.pageToken) return items[j].displayName;
      }
    }
    if (vm.pageToken === 'support-chat') return 'Trò chuyện';
    return 'Tổng quan';
  };

  function mountIframe(explicitSearch) {
    $timeout(function () {
      var host = document.getElementById('pawcare-frame-host');
      if (!host) return;
      while (host.firstChild) host.removeChild(host.firstChild);
      var routeToken = resolveActualRouteToken(vm.pageToken);
      var search = explicitSearch !== undefined ? explicitSearch : ($window.location.search || '');
      var sep = search ? '&' : '?';
      var src = '/bonita/portal/resource/app/' + encodeURIComponent(vm.applicationToken) + '/' + encodeURIComponent(routeToken) + '/content/' + search + sep + 'app=' + encodeURIComponent(vm.applicationToken);
      var iframe = document.createElement('iframe');
      iframe.id = 'bonitaframe';
      iframe.title = vm.currentPageLabel();
      iframe.src = $sce.trustAsResourceUrl(src);
      host.appendChild(iframe);
    }, 0);
  }

  vm.displayPage = function (token, params) {
    var nextToken = normalizeToken(token);
    if (!nextToken) return;
    vm.mobileOpen = false;
    vm.notifOpen = false;
    vm.userOpen = false;

    var samePage = (vm.pageToken === nextToken);
    vm.pageToken = nextToken;
    var routeToken = resolveActualRouteToken(nextToken);
    var qs = params ? serializeParams(params) : '';
    var nextPath = '/bonita/apps/' + encodeURIComponent(vm.applicationToken) + '/' + encodeURIComponent(routeToken) + '/' + qs;

    if ($window.history && $window.history.pushState) {
      $window.history.pushState({ pageToken: nextToken, params: params || null }, nextToken, nextPath);
    }

    try {
      if (params && typeof params === 'object') {
        $window.sessionStorage.setItem('pawcareAdminRouteParams', JSON.stringify({
          pageToken: nextToken,
          params: params,
          ts: Date.now()
        }));
      }
    } catch (e) {}

    if (samePage && params) {
      try {
        var existingFrame = document.getElementById('bonitaframe');
        if (existingFrame && existingFrame.contentWindow) {
          existingFrame.contentWindow.postMessage(JSON.stringify({
            message: 'pawcareRouteParams',
            params: params
          }), '*');
          return;
        }
      } catch (e) {}
    }

    $http.get('/bonita/API/system/session/unusedId').then(function () {
      mountIframe(qs);
    }, function () {
      $window.location.assign(nextPath);
    });
  };

  vm.onMenuClick = function ($event, token) {
    if ($event && $event.preventDefault) $event.preventDefault();
    vm.displayPage(token);
    return false;
  };

  vm.refreshActive = function () {
    vm.syncing = true;
    try {
      var frame = document.getElementById('bonitaframe');
      if (frame && frame.contentWindow) {
        frame.contentWindow.postMessage(JSON.stringify({ message: 'pawcareRefresh' }), '*');
      }
    } catch (e) {}
    loadMetaBadges();
    $timeout(function () {
      vm.syncing = false;
    }, 600);
  };

  vm.openNotification = function (n) {
    vm.notifOpen = false;
    var notifType = String((n && n.notification_type) || '').toUpperCase();
    var refType = String((n && (n.reference_type || n.notification_type)) || '').toUpperCase();
    if (notifType.indexOf('DISPUTE') !== -1) {
      vm.displayPage('support-chat', n && n.reference_id ? { complaintId: n.reference_id } : null);
    } else if (refType.indexOf('AI_RISK') !== -1) {
      vm.displayPage('ai-alerts');
    } else if (refType.indexOf('BOOKING') !== -1) {
      vm.displayPage('bookings');
    } else if (refType.indexOf('COMPLAINT') !== -1) {
      vm.displayPage('complaints');
    } else if (refType.indexOf('CONVERSATION') !== -1) {
      vm.displayPage('support-chat');
    } else if (refType.indexOf('PAYMENT') !== -1 || refType.indexOf('WITHDRAWAL') !== -1) {
      vm.displayPage('finance');
    } else {
      vm.displayPage('dashboard');
    }
  };

  function loadMetaBadges() {
    $http.get('/bonita/API/extension/notifications', { params: { all: 'true', c: 20 } }).then(function (r) {
      var rows = (r.data && r.data.data) || [];
      vm.notifications = rows;
      vm.unreadNotifCount = (r.data && r.data.unreadCount !== undefined)
        ? Number(r.data.unreadCount || 0)
        : rows.filter(function (x) { return !x.is_read || x.is_read === 0; }).length;
    }, function () {});

    $http.get('/bonita/API/extension/providers', { params: { c: 1 } }).then(function (r) {
      var st = r.data && r.data.stats;
      if (st && (st.globalPending !== undefined || st.pending !== undefined)) {
        vm.badges.providers = Number(st.globalPending !== undefined ? st.globalPending : st.pending) || 0;
      } else {
        var rows = (r.data && r.data.data) || [];
        vm.badges.providers = rows.filter(function (p) { return p.status === 'PENDING' || p.status === 'NEED_MORE_INFO'; }).length;
      }
    }, function () {});

    $http.get('/bonita/API/extension/finance', { params: { status: 'PENDING', wSize: 1, lSize: 1, dSize: 1 } }).then(function (r) {
      var d = r.data || {};
      vm.badges.finance = (d.summary && d.summary.pending_count !== undefined)
        ? Number(d.summary.pending_count || 0)
        : ((d.withdrawals || []).filter(function (w) { return w.status === 'PENDING'; }).length);
      vm.badges.disputes = (d.disputesStats && d.disputesStats.total !== undefined)
        ? Number(d.disputesStats.total || 0)
        : (d.disputes || []).length;
    }, function () {});

    $http.get('/bonita/API/extension/complaints', { params: { c: 1 } }).then(function (r) {
      var st = r.data && r.data.stats;
      if (st && (st.globalOpen !== undefined || st.open !== undefined)) {
        var openCount = Number(st.globalOpen !== undefined ? st.globalOpen : st.open) || 0;
        var inProgCount = Number(st.globalInProgress !== undefined ? st.globalInProgress : st.inProgress) || 0;
        vm.badges.complaints = openCount + inProgCount;
      } else {
        var rows = (r.data && r.data.data) || [];
        vm.badges.complaints = rows.filter(function (c) { return c.status === 'OPEN' || c.status === 'IN_PROGRESS'; }).length;
      }
    }, function () {});

    $http.get('/bonita/API/extension/dispute-evidence', { params: { mode: 'threads', page: 0, size: 1 }, cache: false }).then(function (r) {
      var summary = (r.data && r.data.summary) || {};
      vm.badges['support-chat'] = Number(summary.unreadThreads || 0);
    }, function () {});

    $http.get('/bonita/API/extension/ai-risk-scores', { params: { reviewStatus: 'OPEN', page: 0, size: 1 }, withCredentials: true }).then(function (r) {
      var d = r.data || {};
      if (d.totalElements !== undefined) {
        vm.badges['ai-alerts'] = Number(d.totalElements || 0);
      } else if (d.summary && d.summary.open_count !== undefined) {
        vm.badges['ai-alerts'] = Number(d.summary.open_count || 0);
      } else {
        vm.badges['ai-alerts'] = ((d.items) || []).length;
      }
    }, function () {});
  }

  function init() {
    $window.__PAWCARE_ADMIN_SHELL__ = true;
    $window.pawcareDisplayPage = function (token, params) {
      $scope.$applyAsync(function () {
        vm.displayPage(token, params);
      });
    };

    parseUrlTokens();
    buildNavGroups([]);

    $http.get('/bonita/API/system/session/unusedId').then(function (resp) {
      var s = resp.data || {};
      vm.sessionUserName = s.user_name || 'admin';
      try {
        vm.logoutHidden = JSON.parse(s.conf || '[]').indexOf('logout.link.hidden') !== -1;
      } catch (e) {}
      if (s.user_id && s.is_technical_user !== 'true') {
        $http.get('/bonita/API/identity/user/' + s.user_id + '?d=professional_data').then(function (uResp) {
          var u = uResp.data || {};
          var full = [u.firstname, u.lastname].filter(Boolean).join(' ').trim();
          vm.userName = full || vm.sessionUserName;
          vm.userEmail = u.professional_data ? u.professional_data.email : '';
          var initials = vm.userName.split(' ').map(function (w) { return w[0]; }).join('').slice(0, 2).toUpperCase();
          vm.userInitials = initials || 'AD';
        });
      } else {
        vm.userName = s.is_technical_user === 'true' ? 'Super Administrator' : vm.sessionUserName;
        vm.userInitials = 'SA';
      }
    });

    $http.get('/bonita/API/living/application?c=1&f=token%3D' + encodeURIComponent(vm.applicationToken)).then(function (resp) {
      var apps = resp.data || [];
      if (apps[0]) {
        vm.application = apps[0];
        if (apps[0].displayName) $window.document.title = apps[0].displayName;
        $http.get('/bonita/API/living/application-menu/?c=100&f=applicationId%3D' + apps[0].id + '&d=applicationPageId&o=menuIndex+ASC').then(function (mResp) {
          buildNavGroups(mResp.data || []);
          mountIframe();
        }, function () {
          mountIframe();
        });
      } else {
        mountIframe();
      }
    }, function () {
      mountIframe();
    });

    loadMetaBadges();
  }

  function onMessage(event) {
    if (!event || !event.data) return;
    try {
      var payload = typeof event.data === 'string' ? JSON.parse(event.data) : event.data;
      if (payload && payload.message === 'pawcareNavigate' && payload.pageToken) {
        $scope.$applyAsync(function () {
          vm.displayPage(payload.pageToken, payload.params || null);
        });
      } else if (payload && payload.message === 'pawcareBadgesDirty') {
        loadMetaBadges();
      }
    } catch (e) {}
  }

  function onWindowClick() {
    $scope.$applyAsync(function () {
      vm.notifOpen = false;
      vm.userOpen = false;
    });
  }

  function onPopState() {
    parseUrlTokens();
    $scope.$applyAsync(function () {
      mountIframe();
    });
  }

  $window.addEventListener('message', onMessage, false);
  $window.addEventListener('click', onWindowClick, false);
  $window.addEventListener('popstate', onPopState, false);

  $scope.$on('$destroy', function () {
    $window.__PAWCARE_ADMIN_SHELL__ = false;
    delete $window.pawcareDisplayPage;
    $window.removeEventListener('message', onMessage, false);
    $window.removeEventListener('click', onWindowClick, false);
    $window.removeEventListener('popstate', onPopState, false);
  });

  init();
}
