import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

enum EvidencePickSource { photos, documents }

@immutable
class PickedEvidenceFile {
  const PickedEvidenceFile({
    required this.filename,
    required this.mediaType,
    required this.bytes,
  });

  final String filename;
  final String mediaType;
  final Uint8List bytes;

  bool get isImage => mediaType == 'image/png' || mediaType == 'image/jpeg';
  bool get isPdf => mediaType == 'application/pdf';

  Map<String, String> toApiAttachment() => <String, String>{
        'filename': filename,
        'data': base64Encode(bytes),
      };

  String get signature =>
      '$filename:$mediaType:${bytes.length}:${bytes.isEmpty ? 0 : bytes.first}:${bytes.isEmpty ? 0 : bytes.last}';
}

@immutable
class EvidenceValidationResult {
  const EvidenceValidationResult({
    required this.accepted,
    required this.errors,
  });

  final List<PickedEvidenceFile> accepted;
  final List<String> errors;
}

typedef EvidencePickerCallback = Future<List<Map<String, dynamic>>> Function(
  EvidencePickSource source,
  int maxCount,
);

class DisputeFilePicker {
  const DisputeFilePicker._();

  static const int maxFilesPerMessage = 3;
  static const int maxFileBytes = 2 * 1024 * 1024;
  static const int maxImagePixels = 25000000;
  static const int maxContentLength = 5000;
  static const int maxClientMessageIdLength = 80;

  static const MethodChannel _channel = MethodChannel('pawcare/dispute_files');

  static Future<List<Map<String, dynamic>>> pickRawFiles(
    EvidencePickSource source, {
    required int maxCount,
  }) async {
    final safeMax = maxCount.clamp(1, maxFilesPerMessage);
    final method =
        source == EvidencePickSource.photos ? 'pickPhotos' : 'pickDocuments';
    final raw = await _channel.invokeMethod<List<dynamic>>(
      method,
      <String, dynamic>{'maxCount': safeMax},
    );
    if (raw == null) {
      return const [];
    }
    return raw
        .whereType<Map>()
        .map((entry) => Map<String, dynamic>.from(entry))
        .toList();
  }

  static Future<bool> openExternalViewer({
    required String filename,
    required String mediaType,
    required Uint8List bytes,
  }) async {
    try {
      final opened = await _channel.invokeMethod<bool>(
        'openOrShareFile',
        <String, dynamic>{
          'filename': sanitizeFilename(filename, fallbackExt: _extForMime(mediaType)),
          'mediaType': mediaType,
          'bytes': bytes,
        },
      );
      return opened == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static EvidenceValidationResult validateCandidates(
    List<Map<String, dynamic>> rawFiles, {
    required int currentCount,
  }) {
    final accepted = <PickedEvidenceFile>[];
    final errors = <String>[];
    var slotsLeft = maxFilesPerMessage - currentCount;

    if (slotsLeft <= 0) {
      return const EvidenceValidationResult(
        accepted: [],
        errors: ['Mỗi lần gửi tối đa 3 tệp bằng chứng.'],
      );
    }

    if (rawFiles.length > slotsLeft) {
      errors.add(
        'Chỉ có thể đính kèm tối đa 3 tệp mỗi lần gửi (đã lấy $slotsLeft tệp đầu).',
      );
    }

    for (final raw in rawFiles.take(slotsLeft)) {
      final rawName = '${raw['filename'] ?? raw['name'] ?? ''}'.trim();
      final bytesObj = raw['bytes'];
      Uint8List? bytes;
      if (bytesObj is Uint8List) {
        bytes = bytesObj;
      } else if (bytesObj is List<int>) {
        bytes = Uint8List.fromList(bytesObj);
      }
      final displayLabel = rawName.isEmpty ? 'Tệp đã chọn' : rawName;

      if (bytes == null || bytes.isEmpty) {
        errors.add('$displayLabel: Tệp rỗng hoặc không đọc được dữ liệu.');
        continue;
      }
      if (bytes.length > maxFileBytes) {
        errors.add(
          '$displayLabel: Vượt giới hạn 2 MB (${formatBytes(bytes.length)}).',
        );
        continue;
      }

      final detected = detectValidMediaType(bytes);
      if (detected == null) {
        errors.add(
          '$displayLabel: Chỉ chấp nhận ảnh PNG, JPEG hoặc tài liệu PDF hợp lệ (ảnh tối đa 25 MP).',
        );
        continue;
      }

      final safeName = sanitizeFilename(
        rawName,
        fallbackExt: _extForMime(detected),
      );
      accepted.add(
        PickedEvidenceFile(
          filename: safeName,
          mediaType: detected,
          bytes: bytes,
        ),
      );
    }

    return EvidenceValidationResult(accepted: accepted, errors: errors);
  }

  /// Mirrors backend [DisputeEvidenceService.detect] & pixel ceiling checks.
  static String? detectValidMediaType(Uint8List b) {
    if (_isPng(b)) {
      final dims = _pngDimensions(b);
      if (dims == null ||
          dims.$1 <= 0 ||
          dims.$2 <= 0 ||
          dims.$1 * dims.$2 > maxImagePixels) {
        return null;
      }
      return 'image/png';
    }
    if (_isJpeg(b)) {
      final dims = _jpegDimensions(b);
      if (dims == null ||
          dims.$1 <= 0 ||
          dims.$2 <= 0 ||
          dims.$1 * dims.$2 > maxImagePixels) {
        return null;
      }
      return 'image/jpeg';
    }
    if (_isPdf(b)) {
      return 'application/pdf';
    }
    return null;
  }

  static bool _isPng(Uint8List b) =>
      b.length >= 24 &&
      b[0] == 0x89 &&
      b[1] == 0x50 &&
      b[2] == 0x4E &&
      b[3] == 0x47 &&
      b[4] == 0x0D &&
      b[5] == 0x0A &&
      b[6] == 0x1A &&
      b[7] == 0x0A;

  static (int, int)? _pngDimensions(Uint8List b) {
    if (b.length < 24) {
      return null;
    }
    if (b[12] != 0x49 || b[13] != 0x48 || b[14] != 0x44 || b[15] != 0x52) {
      return null;
    }
    final width = (b[16] << 24) | (b[17] << 16) | (b[18] << 8) | b[19];
    final height = (b[20] << 24) | (b[21] << 16) | (b[22] << 8) | b[23];
    return (width, height);
  }

  static bool _isJpeg(Uint8List b) =>
      b.length >= 4 &&
      b[0] == 0xFF &&
      b[1] == 0xD8 &&
      b[2] == 0xFF &&
      b[b.length - 2] == 0xFF &&
      b[b.length - 1] == 0xD9;

  static (int, int)? _jpegDimensions(Uint8List b) {
    var i = 2;
    while (i + 8 < b.length) {
      if (b[i] != 0xFF) {
        i++;
        continue;
      }
      while (i < b.length && b[i] == 0xFF) {
        i++;
      }
      if (i >= b.length) {
        break;
      }
      final marker = b[i];
      i++;
      if (marker == 0xD8 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
        continue;
      }
      if (marker == 0xD9 || marker == 0xDA) {
        break;
      }
      if (i + 1 >= b.length) {
        break;
      }
      final length = (b[i] << 8) | b[i + 1];
      if (length < 2 || i + length > b.length) {
        return null;
      }
      final isSof = marker >= 0xC0 &&
          marker <= 0xCF &&
          marker != 0xC4 &&
          marker != 0xC8 &&
          marker != 0xCC;
      if (isSof && length >= 7) {
        final height = (b[i + 3] << 8) | b[i + 4];
        final width = (b[i + 5] << 8) | b[i + 6];
        return (width, height);
      }
      i += length;
    }
    return null;
  }

  static bool _isPdf(Uint8List b) {
    if (b.length < 10) {
      return false;
    }
    final header = ascii.decode(b.sublist(0, 5), allowInvalid: true);
    if (header != '%PDF-') {
      return false;
    }
    final tailStart = b.length > 1024 ? b.length - 1024 : 0;
    final tail = latin1.decode(b.sublist(tailStart));
    return tail.contains('%%EOF');
  }

  static String sanitizeFilename(String raw, {required String fallbackExt}) {
    var cleaned = raw.split(RegExp(r'[/\\]')).last;
    cleaned = cleaned.replaceAll(RegExp(r'[\x00-\x1F\x7F]'), '').trim();
    if (cleaned.isEmpty || cleaned == '.' || cleaned == '..') {
      cleaned = 'bang-chung.$fallbackExt';
    }
    if (!cleaned.contains('.')) {
      cleaned = '$cleaned.$fallbackExt';
    }
    if (cleaned.length > 200) {
      final dot = cleaned.lastIndexOf('.');
      final ext = dot > 0 ? cleaned.substring(dot) : '.$fallbackExt';
      final stemMax = (200 - ext.length).clamp(1, 190);
      cleaned = '${cleaned.substring(0, stemMax)}$ext';
    }
    return cleaned;
  }

  static String _extForMime(String mediaType) => switch (mediaType) {
        'image/png' => 'png',
        'image/jpeg' => 'jpg',
        'application/pdf' => 'pdf',
        _ => 'bin',
      };

  static String formatBytes(num? value) {
    final bytes = (value ?? 0).toDouble();
    if (bytes <= 0) {
      return '0 B';
    }
    if (bytes < 1024) {
      return '${bytes.round()} B';
    }
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }
}
