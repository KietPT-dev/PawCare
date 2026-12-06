function PawCareAdminSupportChatCtrl($scope, $http, $timeout, $interval, $window, $sce) {
  var vm = this;

  function utils() {
    return $window.PawCareAdmin || {};
  }

  var MAX_CONTENT_LEN = 5000;
  var MAX_FILES = 3;
  var MAX_FILE_BYTES = 2 * 1024 * 1024;

  vm.maxContentLen = MAX_CONTENT_LEN;
  vm.maxFiles = MAX_FILES;

  // Inbox state
  vm.threads = [];
  vm.page = 0;
  vm.size = 15;
  vm.totalElements = 0;
  vm.totalPages = 0;
  vm.summary = {
    totalThreads: 0,
    customerThreads: 0,
    providerThreads: 0,
    unreadThreads: 0,
    totalUnreadMessages: 0,
    openThreads: 0
  };
  vm.query = '';
  vm.audienceFilter = '';
  vm.statusFilter = '';
  vm.unreadOnly = false;
  vm.inboxLoading = false;
  vm.inboxError = '';

  // Active thread state
  vm.selectedKey = '';
  vm.activeTarget = null; // { complaintId, bookingId, audience }
  vm.thread = null;
  vm.threadLoading = false;
  vm.threadError = '';
  vm.mobileThreadOpen = false;
  vm.showComplaintDetail = false;

  // Per-thread isolated composer drafts so Customer & Provider drafts never mix
  var draftsByKey = {};
  vm.draft = { content: '', messageType: 'MESSAGE', attachments: [], clientMessageId: null };
  vm.encodingFiles = false;
  vm.fileError = '';
  vm.sending = false;
  vm.sendError = '';
  vm.sendSuccess = '';

  // Attachment download / preview state
  vm.busyAttachmentId = null;
  vm.attachmentError = '';
  vm.previewItem = null;
  var previewObjectUrl = '';

  var inboxSeq = 0;
  var threadSeq = 0;
  var sendingLock = false;
  var searchTimer = null;
  var pollHandle = null;

  vm.money = function (v) {
    var U = utils();
    return U.formatMoney ? U.formatMoney(v) : (Math.round(Number(v || 0)).toLocaleString('vi-VN') + ' ₫');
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

  vm.formatBytes = function (bytes) {
    var U = utils();
    if (U.formatByteSize) return U.formatByteSize(bytes);
    var n = Number(bytes || 0);
    if (!isFinite(n) || n <= 0) return '0 B';
    if (n < 1024) return Math.round(n) + ' B';
    if (n < 1024 * 1024) return (n / 1024).toFixed(1) + ' KB';
    return (n / (1024 * 1024)).toFixed(2) + ' MiB';
  };

  vm.roleDisplay = function (role) {
    var r = String(role || '').toUpperCase();
    if (r === 'CUSTOMER') return 'Customer (Khách hàng)';
    if (r === 'PROVIDER') return 'Provider (Đối tác)';
    if (r === 'ADMIN') return 'Admin PawCare';
    return r || '—';
  };

  vm.roleShort = function (role) {
    var r = String(role || '').toUpperCase();
    if (r === 'CUSTOMER') return 'Customer';
    if (r === 'PROVIDER') return 'Provider';
    if (r === 'ADMIN') return 'Admin';
    return r || '—';
  };

  vm.roleBadgeClass = function (role) {
    var r = String(role || '').toUpperCase();
    if (r === 'CUSTOMER') return 'pc-badge pc-badge--info';
    if (r === 'PROVIDER') return 'pc-badge pc-badge--success';
    return 'pc-badge pc-badge--neutral';
  };

  vm.previewSnippet = function (t) {
    if (!t) return '';
    if (!t.lastMessageContent) {
      return 'Chưa có tin nhắn trong luồng này';
    }
    var prefix = String(t.lastMessageSenderRole || '').toUpperCase() === 'ADMIN'
      ? 'Admin: '
      : (vm.roleShort(t.audience) + ': ');
    return prefix + t.lastMessageContent;
  };

  vm.isThreadWritable = function () {
    if (!vm.thread) return false;
    var st = String(vm.thread.complaintStatus || vm.thread.status || '').toUpperCase();
    return st === 'OPEN' || st === 'IN_PROGRESS';
  };

  function errText(r, fallback) {
    var U = utils();
    return U.errorText ? U.errorText(r, fallback) : (fallback || 'Không thể hoàn tất yêu cầu.');
  }

  function notifyBadgesDirty() {
    try {
      if ($window.parent && $window.parent !== $window) {
        $window.parent.postMessage(JSON.stringify({ message: 'pawcareBadgesDirty' }), '*');
      }
    } catch (e) {}
  }

  function makeThreadKey(complaintId, audience) {
    if (!complaintId || !audience) return '';
    return String(complaintId) + ':' + String(audience).toUpperCase();
  }

  function ensureDraftForKey(key) {
    if (!key) {
      return { content: '', messageType: 'MESSAGE', attachments: [], clientMessageId: null };
    }
    if (!draftsByKey[key]) {
      draftsByKey[key] = {
        content: '',
        messageType: 'MESSAGE',
        attachments: [],
        clientMessageId: null
      };
    }
    return draftsByKey[key];
  }

  function scrollMessagesToBottom() {
    $timeout(function () {
      var el = document.getElementById('pc-support-messages-box');
      if (el) {
        el.scrollTop = el.scrollHeight;
      }
    }, 30);
  }

  function newClientMessageId(complaintId, audience) {
    var rand = Date.now().toString(36) + '-' + Math.random().toString(36).slice(2, 10);
    var prefix = String(audience || 'ADM').slice(0, 3).toLowerCase();
    return ('adm-' + prefix + '-' + String(complaintId || 0) + '-' + rand).slice(0, 80);
  }

  vm.onDraftChange = function () {
    vm.sendError = '';
    if (vm.draft) {
      vm.draft.clientMessageId = null;
    }
  };

  vm.onSearchChange = function () {
    if (searchTimer) $timeout.cancel(searchTimer);
    searchTimer = $timeout(function () {
      vm.loadThreads(0, { keepSelection: true });
    }, 240);
  };

  vm.clearSearch = function () {
    if (searchTimer) $timeout.cancel(searchTimer);
    vm.query = '';
    vm.loadThreads(0, { keepSelection: true });
  };

  vm.setAudienceTab = function (aud, unreadFlag) {
    vm.audienceFilter = aud || '';
    vm.unreadOnly = !!unreadFlag;
    vm.loadThreads(0, { keepSelection: true });
  };

  vm.resetFilters = function () {
    vm.query = '';
    vm.audienceFilter = '';
    vm.statusFilter = '';
    vm.unreadOnly = false;
    vm.loadThreads(0, { keepSelection: true });
  };

  vm.hasActiveFilters = function () {
    return !!(vm.query || vm.audienceFilter || vm.statusFilter || vm.unreadOnly);
  };

  vm.prevPage = function () {
    if (vm.page > 0 && !vm.inboxLoading) {
      vm.loadThreads(vm.page - 1, { keepSelection: true });
    }
  };

  vm.nextPage = function () {
    if (vm.page + 1 < vm.totalPages && !vm.inboxLoading) {
      vm.loadThreads(vm.page + 1, { keepSelection: true });
    }
  };

  vm.loadThreads = function (pageIndex, opts) {
    var options = opts || {};
    if (typeof pageIndex === 'number' && pageIndex >= 0) {
      vm.page = pageIndex;
    }
    var seq = ++inboxSeq;
    if (!options.silent) {
      vm.inboxLoading = true;
    }
    vm.inboxError = '';

    var params = {
      mode: 'threads',
      page: vm.page,
      size: vm.size
    };
    if (vm.audienceFilter) params.audience = vm.audienceFilter;
    if (vm.statusFilter) params.status = vm.statusFilter;
    if (vm.unreadOnly) params.unreadOnly = 'true';
    if (vm.query && vm.query.trim()) params.q = vm.query.trim();

    return $http.get('/bonita/API/extension/dispute-evidence', {
      params: params,
      cache: false
    }).then(function (r) {
      if (seq !== inboxSeq) return;
      var d = r.data || {};
      vm.threads = Array.isArray(d.items) ? d.items : [];
      vm.totalElements = Number(d.totalElements || 0);
      vm.totalPages = Number(d.totalPages || 0);
      if (d.summary) {
        vm.summary = d.summary;
      }
      if (!options.keepSelection && !vm.selectedKey && !vm.activeTarget && vm.threads.length > 0 && $window.innerWidth > 960) {
        vm.selectThread(vm.threads[0], { skipMobileOpen: true });
      }
    }, function (r) {
      if (seq !== inboxSeq) return;
      vm.inboxError = errText(r, 'Không thể tải danh sách hội thoại hỗ trợ tranh chấp.');
    }).finally(function () {
      if (seq === inboxSeq) {
        vm.inboxLoading = false;
      }
    });
  };

  function markActiveStreamRead(complaintId, audience) {
    if (!complaintId || !audience) return;
    $http.post('/bonita/API/extension/dispute-evidence?mode=read&id=' + encodeURIComponent(complaintId), {
      audience: audience
    }).then(function (r) {
      var key = makeThreadKey(complaintId, audience);
      var hadUnread = false;
      vm.threads.forEach(function (item) {
        if (item.threadKey === key && Number(item.unreadCount || 0) > 0) {
          hadUnread = true;
          item.unreadCount = 0;
        }
      });
      if (vm.thread && vm.thread.threadKey === key) {
        vm.thread.unreadCount = 0;
      }
      if (hadUnread || (r.data && Number(r.data.markedReadCount || 0) > 0)) {
        vm.loadThreads(vm.page, { silent: true, keepSelection: true });
        notifyBadgesDirty();
      }
    }, function () {});
  }

  vm.openByTarget = function (target, opts) {
    var options = opts || {};
    if (!target || !target.audience) return;
    var audience = String(target.audience).toUpperCase();
    if (audience !== 'CUSTOMER' && audience !== 'PROVIDER') return;

    var complaintId = target.complaintId ? Number(target.complaintId) : null;
    var bookingId = target.bookingId ? Number(target.bookingId) : null;
    if (!complaintId && !bookingId) return;

    var prevKey = vm.selectedKey;
    var provisionalKey = complaintId ? makeThreadKey(complaintId, audience) : ('booking-' + bookingId + ':' + audience);
    vm.selectedKey = provisionalKey;
    vm.activeTarget = {
      complaintId: complaintId,
      bookingId: bookingId,
      audience: audience
    };
    if (!options.skipMobileOpen) {
      vm.mobileThreadOpen = true;
    }

    if (prevKey !== provisionalKey) {
      vm.sendError = '';
      vm.sendSuccess = '';
      vm.fileError = '';
      vm.attachmentError = '';
      vm.showComplaintDetail = false;
      vm.closePreview();
    }

    var seq = ++threadSeq;
    if (!options.silent) {
      vm.threadLoading = true;
      if (prevKey !== provisionalKey) {
        vm.thread = null;
      }
    }
    vm.threadError = '';

    var params = {
      mode: 'thread',
      audience: audience
    };
    if (complaintId) params.id = complaintId;
    else if (bookingId) params.bookingId = bookingId;

    return $http.get('/bonita/API/extension/dispute-evidence', {
      params: params,
      cache: false
    }).then(function (r) {
      if (seq !== threadSeq) return;
      var detail = r.data || {};
      var prevCount = vm.thread && Array.isArray(vm.thread.messages) ? vm.thread.messages.length : -1;
      vm.thread = detail;
      var canonicalKey = makeThreadKey(detail.complaintId, detail.audience);
      vm.selectedKey = canonicalKey;
      vm.activeTarget = {
        complaintId: detail.complaintId,
        bookingId: detail.bookingId,
        audience: detail.audience
      };
      vm.draft = ensureDraftForKey(canonicalKey);

      if (Number(detail.unreadCount || 0) > 0) {
        markActiveStreamRead(detail.complaintId, detail.audience);
      }

      var newCount = Array.isArray(detail.messages) ? detail.messages.length : 0;
      if (!options.silent || newCount !== prevCount) {
        scrollMessagesToBottom();
      }
    }, function (r) {
      if (seq !== threadSeq) return;
      if (!options.silent) {
        vm.thread = null;
      }
      vm.threadError = errText(r, 'Không thể tải lịch sử hội thoại.');
    }).finally(function () {
      if (seq === threadSeq) {
        vm.threadLoading = false;
      }
    });
  };

  vm.selectThread = function (item, opts) {
    if (!item) return;
    vm.openByTarget({
      complaintId: item.complaintId,
      bookingId: item.bookingId,
      audience: item.audience
    }, opts);
  };

  vm.retryActiveThread = function () {
    if (vm.activeTarget) {
      vm.openByTarget(vm.activeTarget);
    }
  };

  vm.switchCounterpartStream = function () {
    if (!vm.thread || !vm.thread.complaintId) return;
    var nextAud = vm.thread.audience === 'CUSTOMER' ? 'PROVIDER' : 'CUSTOMER';
    vm.openByTarget({
      complaintId: vm.thread.complaintId,
      bookingId: vm.thread.bookingId,
      audience: nextAud
    });
  };

  vm.backToInboxMobile = function () {
    vm.mobileThreadOpen = false;
  };

  vm.openDisputeDossier = function () {
    if (!vm.thread) return;
    var U = utils();
    if (U.navigate) {
      U.navigate('disputes', {
        complaintId: vm.thread.complaintId,
        bookingId: vm.thread.bookingId
      });
    }
  };

  vm.refreshAll = function () {
    vm.loadThreads(vm.page, { keepSelection: true });
    if (vm.activeTarget) {
      vm.openByTarget(vm.activeTarget, { skipMobileOpen: true });
    }
  };

  // File attachment helpers (PNG, JPEG, PDF <= 2 MiB, max 3 files)
  function detectAllowedMime(bytes) {
    if (!bytes || !bytes.length) return null;
    if (bytes.length >= 8 &&
        bytes[0] === 0x89 && bytes[1] === 0x50 && bytes[2] === 0x4E && bytes[3] === 0x47 &&
        bytes[4] === 0x0D && bytes[5] === 0x0A && bytes[6] === 0x1A && bytes[7] === 0x0A) {
      return 'image/png';
    }
    if (bytes.length >= 4 &&
        bytes[0] === 0xFF && bytes[1] === 0xD8 && bytes[2] === 0xFF &&
        bytes[bytes.length - 2] === 0xFF && bytes[bytes.length - 1] === 0xD9) {
      return 'image/jpeg';
    }
    if (bytes.length >= 10 &&
        bytes[0] === 0x25 && bytes[1] === 0x50 && bytes[2] === 0x44 && bytes[3] === 0x46 && bytes[4] === 0x2D) {
      var tailStart = Math.max(0, bytes.length - 1024);
      var tail = '';
      for (var i = tailStart; i < bytes.length; i++) {
        tail += String.fromCharCode(bytes[i]);
      }
      if (tail.indexOf('%%EOF') !== -1) return 'application/pdf';
    }
    return null;
  }

  function uint8ToBase64(bytes) {
    var binary = '';
    var chunk = 0x8000;
    for (var i = 0; i < bytes.length; i += chunk) {
      var sub = bytes.subarray(i, i + chunk);
      binary += String.fromCharCode.apply(null, sub);
    }
    return $window.btoa(binary);
  }

  function sanitizeFilename(name) {
    var base = String(name || '').split(/[\\/]/).pop().trim();
    if (!base || base.length > 200 || base.indexOf('/') !== -1 || base.indexOf('\\') !== -1) return '';
    for (var i = 0; i < base.length; i++) {
      var code = base.charCodeAt(i);
      if (code <= 31 || code === 127) return '';
    }
    return base;
  }

  vm.triggerFileInput = function () {
    if (vm.sending || vm.encodingFiles || !vm.isThreadWritable()) return;
    var input = document.getElementById('pc-support-file-input');
    if (input) {
      input.value = '';
      input.click();
    }
  };

  function handleSelectedFiles(fileList) {
    if (!fileList || !fileList.length || !vm.draft || vm.sending) return;
    var incoming = Array.prototype.slice.call(fileList);
    vm.fileError = '';
    vm.sendError = '';
    vm.draft.clientMessageId = null;

    if (vm.draft.attachments.length + incoming.length > MAX_FILES) {
      $scope.$applyAsync(function () {
        vm.fileError = 'Chỉ được đính kèm tối đa ' + MAX_FILES + ' tệp mỗi lần gửi.';
      });
      return;
    }

    vm.encodingFiles = true;
    var errors = [];
    var remaining = incoming.length;

    function finishOne() {
      remaining--;
      if (remaining <= 0) {
        $scope.$applyAsync(function () {
          vm.encodingFiles = false;
          if (errors.length) {
            vm.fileError = errors.join(' ');
          }
        });
      }
    }

    incoming.forEach(function (file) {
      var safeName = sanitizeFilename(file && file.name);
      if (!safeName) {
        errors.push('Tên tệp không hợp lệ.');
        finishOne();
        return;
      }
      if (!file.size || file.size <= 0) {
        errors.push('Tệp "' + safeName + '" đang rỗng.');
        finishOne();
        return;
      }
      if (file.size > MAX_FILE_BYTES) {
        errors.push('Tệp "' + safeName + '" vượt giới hạn 2 MiB.');
        finishOne();
        return;
      }
      var reader = new FileReader();
      reader.onerror = function () {
        errors.push('Không thể đọc tệp "' + safeName + '".');
        finishOne();
      };
      reader.onload = function () {
        try {
          var bytes = new Uint8Array(reader.result);
          var mime = detectAllowedMime(bytes);
          if (!mime) {
            errors.push('Tệp "' + safeName + '" không đúng định dạng (chỉ chấp nhận PNG, JPEG hoặc PDF hợp lệ).');
            finishOne();
            return;
          }
          var b64 = uint8ToBase64(bytes);
          $scope.$applyAsync(function () {
            if (vm.draft && vm.draft.attachments.length < MAX_FILES) {
              vm.draft.attachments.push({
                localId: safeName + '-' + Date.now() + '-' + Math.random().toString(36).slice(2, 6),
                filename: safeName,
                mediaType: mime,
                byteSize: bytes.length,
                data: b64
              });
            }
          });
        } catch (e) {
          errors.push('Không thể mã hóa tệp "' + safeName + '".');
        }
        finishOne();
      };
      reader.readAsArrayBuffer(file);
    });
  }

  function onFileInputChange(ev) {
    if (ev && ev.target && ev.target.files) {
      handleSelectedFiles(ev.target.files);
    }
  }

  $timeout(function () {
    document.addEventListener('change', function (ev) {
      if (ev && ev.target && ev.target.id === 'pc-support-file-input') {
        onFileInputChange(ev);
      }
    });
  }, 0);

  vm.removeDraftFile = function (localId) {
    if (vm.sending || !vm.draft) return;
    vm.draft.attachments = vm.draft.attachments.filter(function (f) {
      return f.localId !== localId;
    });
    vm.draft.clientMessageId = null;
    vm.fileError = '';
  };

  vm.onComposerKeydown = function ($event) {
    if (!$event) return;
    if (($event.metaKey || $event.ctrlKey) && $event.keyCode === 13) {
      $event.preventDefault();
      vm.sendMessage();
    }
  };

  vm.sendMessage = function () {
    if (sendingLock || vm.sending || vm.encodingFiles || !vm.thread || !vm.isThreadWritable()) {
      return;
    }
    var targetComplaintId = vm.thread.complaintId;
    var targetAudience = String(vm.thread.audience || '').toUpperCase();
    var targetKey = makeThreadKey(targetComplaintId, targetAudience);
    if (targetAudience !== 'CUSTOMER' && targetAudience !== 'PROVIDER') {
      vm.sendError = 'Đối tượng người nhận không hợp lệ.';
      return;
    }

    var currentDraft = ensureDraftForKey(targetKey);
    var trimmed = String(currentDraft.content || '').trim();
    if (!trimmed) {
      vm.sendError = 'Vui lòng nhập nội dung tin nhắn trước khi gửi.';
      return;
    }
    if (trimmed.length > MAX_CONTENT_LEN) {
      vm.sendError = 'Nội dung vượt quá 5.000 ký tự.';
      return;
    }

    var clientKey = currentDraft.clientMessageId || newClientMessageId(targetComplaintId, targetAudience);
    currentDraft.clientMessageId = clientKey;

    var payload = {
      clientMessageId: clientKey,
      audience: targetAudience,
      messageType: currentDraft.messageType === 'REQUEST' ? 'REQUEST' : 'MESSAGE',
      content: trimmed,
      attachments: (currentDraft.attachments || []).map(function (a) {
        return { filename: a.filename, data: a.data };
      })
    };

    sendingLock = true;
    vm.sending = true;
    vm.sendError = '';
    vm.sendSuccess = '';

    $http.post('/bonita/API/extension/dispute-evidence?mode=message&id=' + encodeURIComponent(targetComplaintId), payload).then(function (r) {
      var res = r.data || {};
      currentDraft.content = '';
      currentDraft.attachments = [];
      currentDraft.clientMessageId = null;
      currentDraft.messageType = 'MESSAGE';

      if (vm.selectedKey === targetKey) {
        vm.sendSuccess = res.idempotent
          ? ('Tin nhắn đã được ghi nhận trước đó cho ' + vm.roleShort(targetAudience) + ' (không tạo bản trùng).')
          : ('Đã gửi tin nhắn tới ' + vm.roleShort(targetAudience) + ' · ' + (vm.thread ? vm.thread.contactName : '') + '.');
        vm.openByTarget({
          complaintId: targetComplaintId,
          bookingId: vm.thread ? vm.thread.bookingId : null,
          audience: targetAudience
        }, { silent: true, skipMobileOpen: true });
      }
      vm.loadThreads(0, { silent: true, keepSelection: true });
      notifyBadgesDirty();
    }, function (r) {
      if (vm.selectedKey === targetKey) {
        vm.sendError = errText(r, 'Gửi tin nhắn thất bại. Bạn có thể bấm "Thử lại gửi" mà không lo gửi trùng.');
      }
    }).finally(function () {
      sendingLock = false;
      vm.sending = false;
    });
  };

  function revokePreviewUrl() {
    if (previewObjectUrl && $window.URL && $window.URL.revokeObjectURL) {
      $window.URL.revokeObjectURL(previewObjectUrl);
      previewObjectUrl = '';
    }
  }

  vm.closePreview = function () {
    revokePreviewUrl();
    vm.previewItem = null;
  };

  vm.isPreviewable = function (att) {
    if (!att) return false;
    var m = String(att.mediaType || '').toLowerCase();
    return m === 'image/png' || m === 'image/jpeg' || m === 'application/pdf';
  };

  vm.handleAttachment = function (att, mode) {
    if (!att || !att.id || vm.busyAttachmentId || !vm.thread) return;
    vm.busyAttachmentId = att.id;
    vm.attachmentError = '';

    $http.get('/bonita/API/extension/dispute-evidence', {
      params: {
        mode: 'attachment',
        id: att.id,
        audience: vm.thread.audience
      },
      cache: false
    }).then(function (r) {
      var d = r.data || {};
      var raw = $window.atob(d.data || '');
      var arr = new Uint8Array(raw.length);
      for (var i = 0; i < raw.length; i++) {
        arr[i] = raw.charCodeAt(i);
      }
      var mediaType = d.mediaType || att.mediaType || 'application/octet-stream';
      var filename = d.filename || att.filename || ('bang-chung-' + att.id);
      var blob = new Blob([arr], { type: mediaType });

      if (mode === 'preview' && $window.URL && $window.URL.createObjectURL) {
        revokePreviewUrl();
        previewObjectUrl = $window.URL.createObjectURL(blob);
        vm.previewItem = {
          filename: filename,
          mediaType: mediaType,
          url: $sce.trustAsResourceUrl(previewObjectUrl),
          rawUrl: previewObjectUrl
        };
        return;
      }

      if ($window.URL && $window.URL.createObjectURL) {
        var dlUrl = $window.URL.createObjectURL(blob);
        var a = document.createElement('a');
        a.href = dlUrl;
        a.download = filename;
        a.rel = 'noopener';
        document.body.appendChild(a);
        a.click();
        a.remove();
        $timeout(function () {
          $window.URL.revokeObjectURL(dlUrl);
        }, 1000);
      }
    }, function (r) {
      vm.attachmentError = errText(r, 'Không thể tải tệp đính kèm.');
    }).finally(function () {
      vm.busyAttachmentId = null;
    });
  };

  function applyInitialRouteTarget() {
    var U = utils();
    var routeParams = U.consumeRouteParams ? U.consumeRouteParams('support-chat') : {};
    var cid = routeParams.complaintId || routeParams.id;
    var bid = routeParams.bookingId;
    var aud = String(routeParams.audience || '').toUpperCase();

    if ((cid || bid) && (aud === 'CUSTOMER' || aud === 'PROVIDER')) {
      vm.loadThreads(0, { keepSelection: true });
      vm.openByTarget({
        complaintId: cid ? Number(cid) : null,
        bookingId: bid ? Number(bid) : null,
        audience: aud
      });
      return;
    }

    if (cid || bid) {
      vm.query = cid ? ('#' + cid) : ('#' + bid);
      vm.loadThreads(0, { keepSelection: false });
      return;
    }

    vm.loadThreads(0, { keepSelection: false });
  }

  function onWindowMessage(event) {
    if (!event || !event.data) return;
    try {
      var payload = typeof event.data === 'string' ? JSON.parse(event.data) : event.data;
      if (payload && payload.message === 'pawcareRouteParams' && payload.params) {
        $scope.$applyAsync(function () {
          var p = payload.params;
          var aud = String(p.audience || '').toUpperCase();
          if ((p.complaintId || p.bookingId) && (aud === 'CUSTOMER' || aud === 'PROVIDER')) {
            vm.openByTarget({
              complaintId: p.complaintId ? Number(p.complaintId) : null,
              bookingId: p.bookingId ? Number(p.bookingId) : null,
              audience: aud
            });
            vm.loadThreads(vm.page, { silent: true, keepSelection: true });
          }
        });
      }
    } catch (e) {}
  }

  $window.addEventListener('message', onWindowMessage, false);

  pollHandle = $interval(function () {
    if (document.hidden || vm.sending || vm.inboxLoading || vm.threadLoading) return;
    vm.loadThreads(vm.page, { silent: true, keepSelection: true });
    if (vm.activeTarget) {
      vm.openByTarget(vm.activeTarget, { silent: true, skipMobileOpen: true });
    }
  }, 8000);

  var UInit = utils();
  if (UInit.bindShellRefresh) {
    UInit.bindShellRefresh($scope, vm.refreshAll);
  }

  $scope.$on('$destroy', function () {
    if (searchTimer) $timeout.cancel(searchTimer);
    if (pollHandle) $interval.cancel(pollHandle);
    $window.removeEventListener('message', onWindowMessage, false);
    revokePreviewUrl();
  });

  applyInitialRouteTarget();
}
