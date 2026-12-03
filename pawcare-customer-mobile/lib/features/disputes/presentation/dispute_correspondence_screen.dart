import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';

import '../../../core/network/api_messages.dart';
import '../../../core/network/pawcare_api.dart';
import '../../../core/state/customer_data_refresh.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/app_formatters.dart';
import '../../../core/widgets/ui.dart';
import '../dispute_file_picker.dart';

class DisputeCorrespondenceScreen extends StatefulWidget {
  const DisputeCorrespondenceScreen({
    super.key,
    required this.api,
    this.complaintId,
    this.bookingId,
    this.bookingSummary,
    this.fallbackNotification,
    this.filePicker,
  }) : assert(
          complaintId != null || bookingId != null,
          'Either complaintId or bookingId must be provided.',
        );

  final PawCareApi api;
  final int? complaintId;
  final int? bookingId;
  final Map<String, dynamic>? bookingSummary;
  final Map<String, dynamic>? fallbackNotification;
  final EvidencePickerCallback? filePicker;

  @override
  State<DisputeCorrespondenceScreen> createState() =>
      _DisputeCorrespondenceScreenState();
}

class _DisputeCorrespondenceScreenState
    extends State<DisputeCorrespondenceScreen> with WidgetsBindingObserver {
  final TextEditingController _contentController = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  final List<PickedEvidenceFile> _draftFiles = <PickedEvidenceFile>[];
  final Set<int> _downloadingAttachmentIds = <int>{};
  final Map<int, String> _attachmentErrors = <int, String>{};
  final Map<int, DisputeAttachmentBinary> _downloadedInMemory =
      <int, DisputeAttachmentBinary>{};

  Map<String, dynamic>? _dossier;
  Object? _loadError;
  bool _loading = true;
  bool _notFound = false;
  bool _pickingFiles = false;
  bool _sending = false;

  String? _sendError;
  String? _validationWarning;
  String? _lastServerSuccess;
  String? _activeClientMessageId;
  String? _activePayloadSignature;

  int? _resolvedComplaintId;
  Future<void>? _loadInFlight;
  late int _complaintsVersion;
  late int _bookingsVersion;
  late int _notificationsVersion;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _resolvedComplaintId = widget.complaintId;
    _complaintsVersion =
        CustomerDataRefresh.instance.version(CustomerResource.complaints);
    _bookingsVersion =
        CustomerDataRefresh.instance.version(CustomerResource.bookings);
    _notificationsVersion =
        CustomerDataRefresh.instance.version(CustomerResource.notifications);
    CustomerDataRefresh.instance.addListener(_onDataInvalidated);
    widget.api.connectionRestored.addListener(_onConnectionRestored);
    _contentController.addListener(_onDraftChanged);
    _loadDossier(silent: false);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    CustomerDataRefresh.instance.removeListener(_onDataInvalidated);
    widget.api.connectionRestored.removeListener(_onConnectionRestored);
    _contentController.removeListener(_onDraftChanged);
    _contentController.dispose();
    _scrollController.dispose();
    _downloadedInMemory.clear();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      unawaited(_loadDossier(silent: _dossier != null));
    }
  }

  void _onConnectionRestored() {
    if (mounted) {
      unawaited(_loadDossier(silent: _dossier != null));
    }
  }

  void _onDataInvalidated() {
    final c = CustomerDataRefresh.instance.version(CustomerResource.complaints);
    final b = CustomerDataRefresh.instance.version(CustomerResource.bookings);
    final n =
        CustomerDataRefresh.instance.version(CustomerResource.notifications);
    if (c != _complaintsVersion ||
        b != _bookingsVersion ||
        n != _notificationsVersion) {
      _complaintsVersion = c;
      _bookingsVersion = b;
      _notificationsVersion = n;
      if (mounted) {
        unawaited(_loadDossier(silent: true));
      }
    }
  }

  void _onDraftChanged() {
    if (!mounted) {
      return;
    }
    setState(() {
      if (_lastServerSuccess != null &&
          _contentController.text.trim().isNotEmpty) {
        _lastServerSuccess = null;
      }
    });
  }

  static int? _tryInt(Object? value) {
    if (value == null) {
      return null;
    }
    if (value is num) {
      return value.toInt();
    }
    return int.tryParse('$value');
  }

  static bool _isTruthy(Object? value) =>
      value == true || value == 1 || value == '1' || value == 'true';

  String get _disputeStatus =>
      '${_dossier?['status'] ?? 'OPEN'}'.trim().toUpperCase();

  bool get _canSubmit => {'OPEN', 'IN_PROGRESS'}.contains(_disputeStatus);

  bool get _awaitingCustomerResponse {
    final states = _dossier?['responseStates'];
    if (states is! List) {
      return false;
    }
    for (final raw in states) {
      if (raw is Map) {
        final audience = '${raw['audience'] ?? ''}'.trim().toUpperCase();
        if (audience == 'CUSTOMER' && _isTruthy(raw['awaitingResponse'])) {
          return true;
        }
      }
    }
    return false;
  }

  List<Map<String, dynamic>> get _visibleMessages {
    final rawList = _dossier?['messages'];
    if (rawList is! List) {
      return const [];
    }
    final result = <Map<String, dynamic>>[];
    for (final entry in rawList) {
      if (entry is! Map) {
        continue;
      }
      final map = Map<String, dynamic>.from(entry);
      final audience = '${map['audience'] ?? 'CUSTOMER'}'.trim().toUpperCase();
      // Defense-in-depth: Customer UI only renders the Customer <-> Admin branch.
      if (audience.isEmpty || audience == 'CUSTOMER') {
        result.add(map);
      }
    }
    return result;
  }

  Future<void> _loadDossier({required bool silent}) {
    if (_loadInFlight != null) {
      return _loadInFlight!;
    }
    if (!silent && mounted) {
      setState(() {
        _loading = _dossier == null;
        _loadError = null;
        _notFound = false;
      });
    }

    final future = () async {
      try {
        final data = _resolvedComplaintId != null
            ? await widget.api.disputeDetail(_resolvedComplaintId!)
            : await widget.api.disputeByBooking(widget.bookingId!);
        if (!mounted) {
          return;
        }
        setState(() {
          _dossier = data;
          _resolvedComplaintId = _tryInt(data['id']) ?? _resolvedComplaintId;
          _loading = false;
          _loadError = null;
          _notFound = false;
        });
      } on PawCareApiException catch (error) {
        if (!mounted) {
          return;
        }
        if (error.statusCode == 404 && _dossier == null) {
          setState(() {
            _loading = false;
            _notFound = true;
            _loadError = error;
          });
          return;
        }
        if (!silent || _dossier == null) {
          setState(() {
            _loading = false;
            _loadError = error;
          });
        }
      } catch (error) {
        if (!mounted) {
          return;
        }
        if (!silent || _dossier == null) {
          setState(() {
            _loading = false;
            _loadError = error;
          });
        }
      }
    }();

    _loadInFlight = future.whenComplete(() {
      _loadInFlight = null;
    });
    return _loadInFlight!;
  }

  Future<void> _pickEvidence(EvidencePickSource source) async {
    if (_sending || _pickingFiles || !_canSubmit) {
      return;
    }
    final remaining = DisputeFilePicker.maxFilesPerMessage - _draftFiles.length;
    if (remaining <= 0) {
      setState(() {
        _validationWarning = 'Mỗi lần gửi tối đa 3 tệp bằng chứng.';
      });
      return;
    }

    setState(() {
      _pickingFiles = true;
      _validationWarning = null;
    });
    try {
      final rawPicked = widget.filePicker != null
          ? await widget.filePicker!(source, remaining)
          : await DisputeFilePicker.pickRawFiles(source, maxCount: remaining);
      if (!mounted || rawPicked.isEmpty) {
        return;
      }
      final validated = DisputeFilePicker.validateCandidates(
        rawPicked,
        currentCount: _draftFiles.length,
      );
      setState(() {
        _draftFiles.addAll(validated.accepted);
        _validationWarning =
            validated.errors.isEmpty ? null : validated.errors.join('\n');
        _lastServerSuccess = null;
      });
    } on Exception catch (error) {
      if (mounted) {
        setState(() {
          _validationWarning =
              'Không thể mở bộ chọn tệp trên thiết bị: ${ApiMessages.friendly(error)}';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _pickingFiles = false);
      }
    }
  }

  void _removeDraftFile(int index) {
    if (_sending || index < 0 || index >= _draftFiles.length) {
      return;
    }
    setState(() {
      _draftFiles.removeAt(index);
      _validationWarning = null;
    });
  }

  String _computePayloadSignature(String trimmedContent) {
    final filesSig = _draftFiles.map((f) => f.signature).join('|');
    return '$trimmedContent||$filesSig';
  }

  String _mintClientMessageId(int complaintId) {
    final now = DateTime.now().microsecondsSinceEpoch;
    final rand = Random().nextInt(1 << 24).toRadixString(16);
    final raw = 'dsp-$complaintId-$now-$rand';
    return raw.length <= DisputeFilePicker.maxClientMessageIdLength
        ? raw
        : raw.substring(0, DisputeFilePicker.maxClientMessageIdLength);
  }

  Future<void> _submitCorrespondence() async {
    if (_sending || !_canSubmit) {
      return;
    }
    final complaintId = _resolvedComplaintId ?? _tryInt(_dossier?['id']);
    if (complaintId == null) {
      return;
    }

    final trimmed = _contentController.text.trim();
    if (trimmed.isEmpty) {
      setState(() {
        _sendError =
            'Vui lòng nhập nội dung giải trình (từ 1 đến 5.000 ký tự).';
      });
      return;
    }
    if (trimmed.length > DisputeFilePicker.maxContentLength) {
      setState(() {
        _sendError =
            'Nội dung giải trình vượt quá ${DisputeFilePicker.maxContentLength} ký tự.';
      });
      return;
    }
    if (_draftFiles.length > DisputeFilePicker.maxFilesPerMessage) {
      setState(() {
        _sendError = 'Tối đa 3 tệp bằng chứng mỗi lần gửi.';
      });
      return;
    }

    final signature = _computePayloadSignature(trimmed);
    if (_activeClientMessageId == null ||
        _activePayloadSignature != signature) {
      _activeClientMessageId = _mintClientMessageId(complaintId);
      _activePayloadSignature = signature;
    }
    final clientMessageId = _activeClientMessageId!;

    FocusScope.of(context).unfocus();
    setState(() {
      _sending = true;
      _sendError = null;
      _validationWarning = null;
      _lastServerSuccess = null;
    });

    try {
      final attachmentsPayload =
          _draftFiles.map((file) => file.toApiAttachment()).toList();
      final result = await widget.api.sendDisputeMessage(
        complaintId: complaintId,
        clientMessageId: clientMessageId,
        content: trimmed,
        attachments: attachmentsPayload,
      );
      if (!mounted) {
        return;
      }
      final ids = result['ids'] is List ? (result['ids'] as List) : const [];
      final replay = _isTruthy(result['idempotent']);
      final idSuffix = ids.isNotEmpty ? ' (#${ids.first})' : '';
      final feedback = replay
          ? 'Nội dung$idSuffix đã được hệ thống ghi nhận trước đó (không tạo bản trùng).'
          : 'Đã gửi giải trình${attachmentsPayload.isNotEmpty ? ' và ${attachmentsPayload.length} tệp bằng chứng' : ''}$idSuffix tới Admin.';

      setState(() {
        _sending = false;
        _contentController.clear();
        _draftFiles.clear();
        _activeClientMessageId = null;
        _activePayloadSignature = null;
        _sendError = null;
        _lastServerSuccess = feedback;
      });

      await _loadDossier(silent: true);
      CustomerDataRefresh.instance.invalidate(const [
        CustomerResource.bookings,
        CustomerResource.complaints,
        CustomerResource.notifications,
      ]);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scrollController.hasClients) {
          _scrollController.animateTo(
            _scrollController.position.maxScrollExtent,
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
          );
        }
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _sending = false;
        _sendError = ApiMessages.friendly(error);
      });
      if (error is PawCareApiException && error.statusCode == 409) {
        unawaited(_loadDossier(silent: true));
      }
    }
  }

  Future<void> _openAttachment(Map<String, dynamic> attachment) async {
    final attId = _tryInt(attachment['id']);
    if (attId == null || _downloadingAttachmentIds.contains(attId)) {
      return;
    }
    final filename = '${attachment['filename'] ?? 'bang-chung-$attId'}';

    DisputeAttachmentBinary? binary = _downloadedInMemory[attId];
    if (binary == null) {
      setState(() {
        _downloadingAttachmentIds.add(attId);
        _attachmentErrors.remove(attId);
      });
      try {
        binary = await widget.api.downloadDisputeAttachment(
          attId,
          fallbackFilename: filename,
        );
        if (!mounted) {
          return;
        }
        setState(() {
          _downloadingAttachmentIds.remove(attId);
          _downloadedInMemory[attId] = binary!;
        });
      } catch (error) {
        if (!mounted) {
          return;
        }
        setState(() {
          _downloadingAttachmentIds.remove(attId);
          _attachmentErrors[attId] = ApiMessages.friendly(error);
        });
        return;
      }
    }

    if (!mounted) {
      return;
    }
    if (binary.mediaType == 'image/png' || binary.mediaType == 'image/jpeg') {
      await _showImagePreviewDialog(binary);
      return;
    }
    await _showDocumentPreviewDialog(binary);
  }

  Future<void> _showImagePreviewDialog(DisputeAttachmentBinary file) {
    return showDialog<void>(
      context: context,
      builder: (dialogContext) => Dialog(
        insetPadding: const EdgeInsets.all(16),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(Icons.image_outlined,
                      color: AppColors.teal, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      file.filename,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 15,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Đóng',
                    onPressed: () => Navigator.of(dialogContext).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(dialogContext).height * 0.62,
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: InteractiveViewer(
                    minScale: 0.8,
                    maxScale: 4.0,
                    child: Image.memory(
                      file.bytes,
                      fit: BoxFit.contain,
                      errorBuilder: (_, __, ___) => const Padding(
                        padding: EdgeInsets.all(24),
                        child: Center(
                          child: Text('Không thể hiển thị dữ liệu ảnh này.'),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    DisputeFilePicker.formatBytes(file.bytes.length),
                    style: const TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                  TextButton.icon(
                    onPressed: () async {
                      await DisputeFilePicker.openExternalViewer(
                        filename: file.filename,
                        mediaType: file.mediaType,
                        bytes: file.bytes,
                      );
                    },
                    icon: const Icon(Icons.ios_share_rounded, size: 18),
                    label: const Text('Mở / Lưu tệp'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showDocumentPreviewDialog(DisputeAttachmentBinary file) async {
    final openedExternally = await DisputeFilePicker.openExternalViewer(
      filename: file.filename,
      mediaType: file.mediaType,
      bytes: file.bytes,
    );
    if (!mounted || openedExternally) {
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Row(
          children: [
            Icon(Icons.picture_as_pdf_rounded, color: AppColors.coral),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'Tài liệu PDF đã tải',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 17),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              file.filename,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            Text(
              'Định dạng: ${file.mediaType} • Dung lượng: ${DisputeFilePicker.formatBytes(file.bytes.length)}',
              style: const TextStyle(fontSize: 13),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Đóng'),
          ),
        ],
      ),
    );
  }

  (String, Color) _statusPresentation(String raw) => switch (raw) {
        'OPEN' => ('Đang mở', AppColors.coral),
        'IN_PROGRESS' => ('Đang xem xét', const Color(0xFFD97706)),
        'RESOLVED' => ('Đã giải quyết', AppColors.success),
        'CLOSED' || 'DISMISSED' => ('Đã đóng', const Color(0xFF64748B)),
        _ => (raw, AppColors.teal),
      };

  Widget _buildDeletedOrNotFound(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final fallback = widget.fallbackNotification;
    final title = '${fallback?['title'] ?? 'Hồ sơ tranh chấp'}';
    final rawContent = '${fallback?['content'] ?? fallback?['message'] ?? ''}';
    final content = AppFormatters.replaceRawStatusInNotification(rawContent);
    final time = AppFormatters.relativeTime(
      fallback?['created_at'] ?? fallback?['createdAt'],
    );

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 40),
      children: [
        LiquidGlassCard(
          radius: 22,
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (fallback != null) ...[
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: onSurface,
                  ),
                ),
                if (time.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    time,
                    style: TextStyle(
                      fontSize: 12,
                      color: isDark
                          ? const Color(0xFF94A3B8)
                          : const Color(0xFF64748B),
                    ),
                  ),
                ],
                if (content.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(
                    content,
                    style: TextStyle(
                      fontSize: 14,
                      height: 1.45,
                      color: onSurface,
                    ),
                  ),
                ],
                const SizedBox(height: 16),
              ],
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.coral.withValues(alpha: .10),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: AppColors.coral.withValues(alpha: .28),
                  ),
                ),
                child: const Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.info_outline_rounded,
                      size: 18,
                      color: AppColors.coral,
                    ),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Không tìm thấy hồ sơ tranh chấp tương ứng cho lịch hẹn này.',
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.35,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildMessageCard(BuildContext context, Map<String, dynamic> msg) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final senderRole = '${msg['senderRole'] ?? msg['sender_role'] ?? ''}'
        .trim()
        .toUpperCase();
    final messageType =
        '${msg['messageType'] ?? msg['message_type'] ?? 'MESSAGE'}'
            .trim()
            .toUpperCase();
    final isCustomer = senderRole == 'CUSTOMER';
    final isAdminRequest = senderRole == 'ADMIN' && messageType == 'REQUEST';
    final attachments = msg['attachments'] is List
        ? (msg['attachments'] as List)
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList()
        : const <Map<String, dynamic>>[];

    final accentColor = isCustomer
        ? AppColors.teal
        : (isAdminRequest ? AppColors.coral : const Color(0xFF0284C7));
    final roleLabel = isCustomer
        ? 'Bạn đã gửi'
        : (isAdminRequest
            ? 'Admin • Yêu cầu bổ sung'
            : 'Admin • Phản hồi riêng cho bạn');
    final roleIcon = isCustomer
        ? Icons.person_outline_rounded
        : (isAdminRequest
            ? Icons.campaign_outlined
            : Icons.verified_user_outlined);

    return Container(
      key: ValueKey<String>('dispute-msg-${msg['id']}'),
      margin: EdgeInsets.only(
        bottom: 12,
        left: isCustomer ? 18 : 0,
        right: isCustomer ? 0 : 18,
      ),
      child: LiquidGlassCard(
        radius: 18,
        padding: const EdgeInsets.all(14),
        blur: 14,
        tintColor: isAdminRequest
            ? AppColors.coral.withValues(alpha: isDark ? .18 : .10)
            : (isCustomer
                ? AppColors.teal.withValues(alpha: isDark ? .20 : .10)
                : null),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(roleIcon, size: 16, color: accentColor),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    roleLabel,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                      color: accentColor,
                    ),
                  ),
                ),
                Text(
                  AppFormatters.dateTime(msg['createdAt'] ?? msg['created_at']),
                  style: TextStyle(
                    fontSize: 11,
                    color: isDark
                        ? const Color(0xFF94A3B8)
                        : const Color(0xFF64748B),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              '${msg['content'] ?? ''}',
              style: TextStyle(
                fontSize: 14,
                height: 1.42,
                color: onSurface,
              ),
            ),
            if (attachments.isNotEmpty) ...[
              const SizedBox(height: 10),
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: attachments.map((att) {
                  final attId = _tryInt(att['id']);
                  final mediaType =
                      '${att['mediaType'] ?? att['media_type'] ?? ''}'
                          .toLowerCase();
                  final isPdf = mediaType == 'application/pdf' ||
                      '${att['filename'] ?? ''}'.toLowerCase().endsWith('.pdf');
                  final downloading =
                      attId != null && _downloadingAttachmentIds.contains(attId);
                  final attError =
                      attId != null ? _attachmentErrors[attId] : null;
                  final sizeText = DisputeFilePicker.formatBytes(
                    att['byteSize'] is num
                        ? att['byteSize'] as num
                        : num.tryParse('${att['byteSize'] ?? att['byte_size']}'),
                  );

                  return Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        InkWell(
                          key: attId != null
                              ? ValueKey<String>('dispute-att-$attId')
                              : null,
                          borderRadius: BorderRadius.circular(12),
                          onTap:
                              downloading ? null : () => _openAttachment(att),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 9,
                            ),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? const Color(0xFF1E293B).withValues(alpha: .7)
                                  : Colors.white.withValues(alpha: .85),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: accentColor.withValues(alpha: .28),
                              ),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  isPdf
                                      ? Icons.picture_as_pdf_rounded
                                      : Icons.image_outlined,
                                  size: 20,
                                  color:
                                      isPdf ? AppColors.coral : AppColors.teal,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        '${att['filename'] ?? 'Tệp đính kèm'}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      Text(
                                        sizeText,
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: isDark
                                              ? const Color(0xFF94A3B8)
                                              : const Color(0xFF64748B),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                if (downloading)
                                  const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                else
                                  Text(
                                    isPdf ? 'Mở PDF' : 'Xem ảnh',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: accentColor,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        if (attError != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 4, left: 4),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    attError,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: AppColors.coral,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                TextButton(
                                  onPressed: () => _openAttachment(att),
                                  style: TextButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                  ),
                                  child: const Text('Thử lại'),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  );
                }).toList(),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildComposer(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final charCount = _contentController.text.trim().length;
    final slotsLeft = DisputeFilePicker.maxFilesPerMessage - _draftFiles.length;

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkSurface : Colors.white,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? .35 : .08),
            blurRadius: 20,
            offset: const Offset(0, -4),
          ),
        ],
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_sending) ...[
              const ClipRRect(
                borderRadius: BorderRadius.all(Radius.circular(4)),
                child: LinearProgressIndicator(minHeight: 4),
              ),
              const SizedBox(height: 6),
              Text(
                _draftFiles.isEmpty
                    ? 'Đang gửi giải trình tới Admin...'
                    : 'Đang tải ${_draftFiles.length} tệp bằng chứng và gửi giải trình...',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: AppColors.teal,
                ),
              ),
              const SizedBox(height: 8),
            ],
            if (_lastServerSuccess != null) ...[
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: AppColors.success.withValues(alpha: .12),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: AppColors.success.withValues(alpha: .3),
                  ),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.check_circle_outline_rounded,
                        size: 16, color: AppColors.success),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _lastServerSuccess!,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.success,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            if (_validationWarning != null) ...[
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: const Color(0xFFD97706).withValues(alpha: .12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  _validationWarning!,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFFB45309),
                  ),
                ),
              ),
            ],
            if (_sendError != null) ...[
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: AppColors.coral.withValues(alpha: .12),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: AppColors.coral.withValues(alpha: .32),
                  ),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.error_outline_rounded,
                        size: 18, color: AppColors.coral),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _sendError!,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.coral,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: _sending ? null : _submitCorrespondence,
                      child: const Text('Gửi lại'),
                    ),
                  ],
                ),
              ),
            ],
            if (_draftFiles.isNotEmpty) ...[
              SizedBox(
                height: 62,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: _draftFiles.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (_, index) {
                    final file = _draftFiles[index];
                    return Container(
                      width: 196,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.teal.withValues(alpha: .08),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: AppColors.teal.withValues(alpha: .24),
                        ),
                      ),
                      child: Row(
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: file.isImage
                                ? Image.memory(
                                    file.bytes,
                                    width: 40,
                                    height: 40,
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, __, ___) => const Icon(
                                      Icons.image_outlined,
                                      color: AppColors.teal,
                                    ),
                                  )
                                : Container(
                                    width: 40,
                                    height: 40,
                                    color:
                                        AppColors.coral.withValues(alpha: .12),
                                    child: const Icon(
                                      Icons.picture_as_pdf_rounded,
                                      color: AppColors.coral,
                                      size: 20,
                                    ),
                                  ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  file.filename,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                Text(
                                  DisputeFilePicker.formatBytes(
                                    file.bytes.length,
                                  ),
                                  style: const TextStyle(
                                    fontSize: 11,
                                    color: Colors.grey,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: 'Gỡ tệp',
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(
                              minWidth: 26,
                              minHeight: 26,
                            ),
                            onPressed:
                                _sending ? null : () => _removeDraftFile(index),
                            icon: const Icon(Icons.close_rounded, size: 16),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 8),
            ],
            TextField(
              key: const ValueKey<String>('dispute-message-input'),
              controller: _contentController,
              enabled: !_sending,
              minLines: 2,
              maxLines: 4,
              maxLength: DisputeFilePicker.maxContentLength,
              decoration: InputDecoration(
                hintText:
                    'Nhập giải trình hoặc phản hồi cho Admin (bắt buộc kèm văn bản khi gửi tệp)...',
                counterText:
                    '$charCount/${DisputeFilePicker.maxContentLength} • ${_draftFiles.length}/${DisputeFilePicker.maxFilesPerMessage} tệp (PNG, JPEG, PDF ≤ 2MB)',
              ),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                OutlinedButton.icon(
                  key: const ValueKey<String>('dispute-pick-photos'),
                  onPressed: (_sending || _pickingFiles || slotsLeft <= 0)
                      ? null
                      : () => _pickEvidence(EvidencePickSource.photos),
                  icon: const Icon(Icons.photo_library_outlined, size: 17),
                  label: const Text('Ảnh'),
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  key: const ValueKey<String>('dispute-pick-files'),
                  onPressed: (_sending || _pickingFiles || slotsLeft <= 0)
                      ? null
                      : () => _pickEvidence(EvidencePickSource.documents),
                  icon: const Icon(Icons.attach_file_rounded, size: 17),
                  label: const Text('Tệp / PDF'),
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                  ),
                ),
                const Spacer(),
                FilledButton.icon(
                  key: const ValueKey<String>('dispute-send-button'),
                  onPressed: (_sending || charCount == 0)
                      ? null
                      : _submitCorrespondence,
                  icon: _sending
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.send_rounded, size: 17),
                  label: Text(_sending ? 'Đang gửi' : 'Gửi cho Admin'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final canPop = Navigator.canPop(context);

    return Scaffold(
      backgroundColor: isDark ? AppColors.darkCanvas : AppColors.canvas,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        leading: canPop
            ? Center(
                child: GlassIconButton(
                  size: 38,
                  icon: const Icon(Icons.arrow_back_rounded, size: 20),
                  tooltip: 'Quay lại',
                  onPressed: () => Navigator.pop(context),
                ),
              )
            : null,
        title: Text(
          'Hồ sơ tranh chấp',
          style: TextStyle(
            fontWeight: FontWeight.w800,
            fontSize: 20,
            letterSpacing: -0.3,
            color: onSurface,
          ),
        ),
        actions: [
          IconButton(
            tooltip: 'Làm mới',
            onPressed: _loading ? null : () => _loadDossier(silent: false),
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: LiquidAmbientBackground(
        child: _loading && _dossier == null
            ? const Center(child: CircularProgressIndicator())
            : _notFound && _dossier == null
                ? _buildDeletedOrNotFound(context)
                : _loadError != null && _dossier == null
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.cloud_off_outlined,
                                size: 48,
                                color: AppColors.coral,
                              ),
                              const SizedBox(height: 12),
                              Text(
                                ApiMessages.friendly(_loadError),
                                textAlign: TextAlign.center,
                              ),
                              const SizedBox(height: 12),
                              FilledButton(
                                onPressed: () => _loadDossier(silent: false),
                                child: const Text('Tải lại'),
                              ),
                            ],
                          ),
                        ),
                      )
                    : Column(
                        children: [
                          Expanded(
                            child: RefreshIndicator(
                              onRefresh: () => _loadDossier(silent: false),
                              child: Builder(
                                builder: (context) {
                                  final dossier = _dossier!;
                                  final id =
                                      dossier['id'] ?? _resolvedComplaintId;
                                  final bookingId = dossier['bookingId'] ??
                                      dossier['booking_id'] ??
                                      widget.bookingId;
                                  final (statusLabel, statusColor) =
                                      _statusPresentation(_disputeStatus);
                                  final initialContent =
                                      '${dossier['content'] ?? ''}'.trim();
                                  final messages = _visibleMessages;

                                  return ListView(
                                    controller: _scrollController,
                                    physics:
                                        const AlwaysScrollableScrollPhysics(),
                                    padding: const EdgeInsets.fromLTRB(
                                      20,
                                      10,
                                      20,
                                      24,
                                    ),
                                    children: [
                                      LiquidGlassCard(
                                        radius: 22,
                                        padding: const EdgeInsets.all(18),
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Row(
                                              children: [
                                                Container(
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                    horizontal: 10,
                                                    vertical: 4,
                                                  ),
                                                  decoration: BoxDecoration(
                                                    color: AppColors.teal
                                                        .withValues(alpha: .12),
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                      10,
                                                    ),
                                                  ),
                                                  child: Text(
                                                    'Hồ sơ #$id • Booking #$bookingId',
                                                    style: const TextStyle(
                                                      fontWeight:
                                                          FontWeight.w800,
                                                      fontSize: 12.5,
                                                      color: AppColors.teal,
                                                    ),
                                                  ),
                                                ),
                                                const Spacer(),
                                                StatusChip(
                                                  statusLabel,
                                                  color: statusColor,
                                                ),
                                              ],
                                            ),
                                            if (widget.bookingSummary !=
                                                null) ...[
                                              const SizedBox(height: 10),
                                              Text(
                                                '${widget.bookingSummary!['service_name'] ?? 'Dịch vụ'} • ${widget.bookingSummary!['provider_name'] ?? 'Cơ sở PawCare'}',
                                                style: TextStyle(
                                                  fontWeight: FontWeight.w700,
                                                  fontSize: 14,
                                                  color: onSurface,
                                                ),
                                              ),
                                            ],
                                            const SizedBox(height: 8),
                                            Text(
                                              'Tạo lúc: ${AppFormatters.dateTime(dossier['createdAt'] ?? dossier['created_at'])}',
                                              style: TextStyle(
                                                fontSize: 12,
                                                color: isDark
                                                    ? const Color(0xFF94A3B8)
                                                    : const Color(0xFF64748B),
                                              ),
                                            ),
                                            const SizedBox(height: 12),
                                            Container(
                                              padding: const EdgeInsets.all(10),
                                              decoration: BoxDecoration(
                                                color: AppColors.teal
                                                    .withValues(alpha: .09),
                                                borderRadius:
                                                    BorderRadius.circular(12),
                                              ),
                                              child: const Row(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  Icon(
                                                    Icons.lock_outline_rounded,
                                                    size: 16,
                                                    color: AppColors.teal,
                                                  ),
                                                  SizedBox(width: 8),
                                                  Expanded(
                                                    child: Text(
                                                      'Kênh làm việc riêng giữa bạn và Admin PawCare. Cơ sở dịch vụ không thể xem nội dung giải trình hoặc bằng chứng của bạn.',
                                                      style: TextStyle(
                                                        fontSize: 12,
                                                        height: 1.35,
                                                        fontWeight:
                                                            FontWeight.w600,
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                            if (initialContent.isNotEmpty) ...[
                                              const Divider(height: 24),
                                              Text(
                                                'Nội dung khiếu nại ban đầu của bạn',
                                                style: TextStyle(
                                                  fontSize: 12.5,
                                                  fontWeight: FontWeight.w800,
                                                  color: isDark
                                                      ? const Color(0xFFCBD5E1)
                                                      : AppColors.navy,
                                                ),
                                              ),
                                              const SizedBox(height: 6),
                                              Text(
                                                initialContent,
                                                style: TextStyle(
                                                  fontSize: 14,
                                                  height: 1.4,
                                                  color: onSurface,
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                      ),
                                      if (_awaitingCustomerResponse) ...[
                                        const SizedBox(height: 12),
                                        Container(
                                          key: const ValueKey<String>(
                                            'awaiting-customer-banner',
                                          ),
                                          padding: const EdgeInsets.all(14),
                                          decoration: BoxDecoration(
                                            color: AppColors.coral
                                                .withValues(alpha: .12),
                                            borderRadius:
                                                BorderRadius.circular(16),
                                            border: Border.all(
                                              color: AppColors.coral
                                                  .withValues(alpha: .35),
                                            ),
                                          ),
                                          child: const Row(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Icon(
                                                Icons.assignment_late_outlined,
                                                color: AppColors.coral,
                                                size: 20,
                                              ),
                                              SizedBox(width: 10),
                                              Expanded(
                                                child: Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    Text(
                                                      'Admin đang chờ bạn bổ sung thông tin',
                                                      style: TextStyle(
                                                        fontWeight:
                                                            FontWeight.w800,
                                                        fontSize: 13.5,
                                                        color: AppColors.coral,
                                                      ),
                                                    ),
                                                    SizedBox(height: 3),
                                                    Text(
                                                      'Hãy gửi thêm giải trình hoặc đính kèm ảnh/PDF bên dưới. Sau khi gửi, trạng thái chờ phản hồi sẽ được cập nhật.',
                                                      style: TextStyle(
                                                        fontSize: 12.5,
                                                        height: 1.35,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                      if (!_canSubmit) ...[
                                        const SizedBox(height: 12),
                                        Container(
                                          key: const ValueKey<String>(
                                            'dispute-closed-banner',
                                          ),
                                          padding: const EdgeInsets.all(14),
                                          decoration: BoxDecoration(
                                            color: const Color(0xFF64748B)
                                                .withValues(alpha: .12),
                                            borderRadius:
                                                BorderRadius.circular(16),
                                          ),
                                          child: const Row(
                                            children: [
                                              Icon(
                                                Icons.check_circle_outline,
                                                size: 20,
                                                color: AppColors.teal,
                                              ),
                                              SizedBox(width: 10),
                                              Expanded(
                                                child: Text(
                                                  'Hồ sơ tranh chấp đã kết thúc (chế độ chỉ xem lịch sử và bằng chứng).',
                                                  style: TextStyle(
                                                    fontSize: 12.5,
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                      const SectionTitle(
                                        'Lịch sử trao đổi & bằng chứng',
                                      ),
                                      if (messages.isEmpty)
                                        LiquidGlassCard(
                                          radius: 18,
                                          padding: const EdgeInsets.all(18),
                                          child: Text(
                                            _canSubmit
                                                ? 'Chưa có trao đổi bổ sung. Bạn có thể gửi thêm giải trình và tối đa 3 tệp (PNG, JPEG, PDF ≤ 2MB) cho Admin bên dưới.'
                                                : 'Không có tin nhắn trao đổi bổ sung trong hồ sơ này.',
                                            style: TextStyle(
                                              fontSize: 13,
                                              height: 1.4,
                                              color: isDark
                                                  ? const Color(0xFF94A3B8)
                                                  : const Color(0xFF64748B),
                                            ),
                                          ),
                                        )
                                      else
                                        ...messages.map(
                                          (m) => _buildMessageCard(context, m),
                                        ),
                                    ],
                                  );
                                },
                              ),
                            ),
                          ),
                          if (_canSubmit) _buildComposer(context),
                        ],
                      ),
      ),
    );
  }
}
