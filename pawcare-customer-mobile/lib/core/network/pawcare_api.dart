import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../config/app_config.dart';

class PawCareApiException implements Exception {
  PawCareApiException(
    this.message, [
    this.statusCode,
    this.code,
    this.details,
  ]);
  final String message;
  final int? statusCode;
  final String? code;
  final Map<String, dynamic>? details;
  @override
  String toString() => message;
}

/// Resolves a public media value returned by the API.
///
/// Provider covers are intentionally persisted as portable relative public
/// paths.  Mobile must therefore never pass that path directly to
/// [Image.network], which would otherwise resolve it against an app host.
String? resolveMediaUrl(Object? value, String apiBaseUrl, {Object? version}) {
  final raw = value?.toString().trim() ?? '';
  if (raw.isEmpty) return null;
  final candidate = Uri.tryParse(raw);
  Uri? resolved;
  if (candidate != null &&
      (candidate.scheme == 'http' || candidate.scheme == 'https')) {
    resolved = candidate;
  } else {
    final base = Uri.tryParse(apiBaseUrl);
    if (base == null || (base.scheme != 'http' && base.scheme != 'https')) {
      return null;
    }
    if (raw.startsWith('/')) {
      resolved = base.replace(path: raw, query: null, fragment: null);
    } else {
      resolved = base.resolve('/${raw.replaceFirst(RegExp(r'^/+'), '')}');
    }
  }
  if (version == null || '$version'.isEmpty) return resolved.toString();
  return resolved.replace(queryParameters: {
    ...resolved.queryParameters,
    'v': '$version',
  }).toString();
}

class AuthSession {
  const AuthSession(
      {required this.accessToken,
      required this.refreshToken,
      required this.profile});
  final String accessToken;
  final String refreshToken;
  final Map<String, dynamic> profile;
}

class DisputeAttachmentBinary {
  const DisputeAttachmentBinary({
    required this.filename,
    required this.mediaType,
    required this.bytes,
  });

  final String filename;
  final String mediaType;
  final Uint8List bytes;
}

class PawCareApiResponse<T> {
  const PawCareApiResponse({required this.data, required this.headers});
  final T data;
  final Map<String, String> headers;

  int? intHeader(String name) {
    final raw = headers[name.toLowerCase()]?.trim();
    if (raw == null || raw.isEmpty) {
      return null;
    }
    return int.tryParse(raw);
  }
}

class _ConnectionRecoveryNotifier extends ChangeNotifier {
  void notifyRecovered() => notifyListeners();
}

class PawCareApi {
  PawCareApi({String? baseUrl, http.Client? client})
      : baseUrl = (baseUrl ?? AppConfig.apiBaseUrl)
            .trim()
            .replaceFirst(RegExp(r'/+$'), ''),
        _client = client ?? http.Client();
  String baseUrl;
  final http.Client _client;
  String? _accessToken;
  bool _hadTransportFailure = false;
  final _ConnectionRecoveryNotifier _connectionRestored =
      _ConnectionRecoveryNotifier();

  Listenable get connectionRestored => _connectionRestored;
  String? get currentAccessToken => _accessToken;

  void useToken(String? value) => _accessToken = value;
  void useBaseUrl(String value) =>
      baseUrl = value.trim().replaceFirst(RegExp(r'/+$'), '');
  void close() {
    _connectionRestored.dispose();
    _client.close();
  }
  String? mediaUrl(Object? value, {Object? version}) =>
      resolveMediaUrl(value, baseUrl, version: version);

  Future<AuthSession> login(
      {required String email, required String password}) async {
    final data = await post(
        '/auth/login', {'email': email, 'password': password},
        authenticated: false);
    return _session(data);
  }

  Future<AuthSession> registerCustomer(
      {required String fullName,
      required String email,
      required String password}) async {
    final data = await post(
        '/auth/register',
        {
          'fullName': fullName,
          'email': email,
          'password': password,
          'role': 'CUSTOMER'
        },
        authenticated: false);
    return _session(data);
  }

  Future<void> logout(String refreshToken) async {
    await post('/auth/logout', {'refreshToken': refreshToken},
        authenticated: false);
    _accessToken = null;
  }

  Future<AuthSession> refresh(String refreshToken) async {
    final data = await post('/auth/refresh', {'refreshToken': refreshToken},
        authenticated: false);
    return _session(data);
  }

  Future<void> requestPasswordReset(String email) async {
    await post('/auth/password-reset/request', {'email': email},
        authenticated: false);
  }

  Future<void> resetPassword(String token, String newPassword) async {
    await post('/auth/password-reset/confirm',
        {'token': token, 'newPassword': newPassword},
        authenticated: false);
  }

  Future<void> requestEmailVerification() async {
    await post('/auth/email-verification/request', {});
  }

  Future<void> confirmEmailVerification(String code) async {
    await post('/auth/email-verification/confirm', {'code': code});
  }

  Future<Map<String, dynamic>> currentProfile() async =>
      Map<String, dynamic>.from(await get('/auth/me') as Map);

  Future<List<Map<String, dynamic>>> listCareNotes() => list('/care-notes');

  Future<int> createCareNote({
    required String title,
    required String content,
    int? petId,
  }) async {
    final data = await post('/care-notes', {
      'title': title,
      'content': content,
      if (petId != null) 'petId': petId,
    });
    return int.parse('${data['id']}');
  }

  Future<void> deleteCareNote(int id) async {
    await delete('/care-notes/$id');
  }

  Future<Map<String, dynamic>> wallet() async =>
      Map<String, dynamic>.from(await get('/wallets/me') as Map);

  Future<List<Map<String, dynamic>>> walletTransactions() =>
      list('/wallets/me/transactions');

  Future<Map<String, dynamic>> requestWithdrawal({
    required num amount,
    required String bankName,
    required String bankAccountNo,
    required String bankAccountName,
  }) async =>
      Map<String, dynamic>.from(await post('/wallets/withdraw', {
        'amount': amount,
        'bankName': bankName,
        'bankAccountNo': bankAccountNo,
        'bankAccountName': bankAccountName,
      }) as Map);

  Future<Map<String, dynamic>> createWalletTopUp(num amount) async =>
      Map<String, dynamic>.from(
          await post('/wallets/topups', {'amount': amount}) as Map);

  Future<Map<String, dynamic>> walletTopUpStatus(int id) async =>
      Map<String, dynamic>.from(await get('/wallets/topups/$id') as Map);

  Future<Map<String, dynamic>> bookingAvailability({
    required int providerId,
    required int serviceId,
    required String date,
    int? staffId,
  }) async {
    final query = <String, String>{
      'serviceId': '$serviceId',
      'date': date,
      if (staffId != null) 'staffId': '$staffId',
    };
    final qs = Uri(queryParameters: query).query;
    final raw = await get(
      '/providers/$providerId/booking-availability?$qs',
      authenticated: _accessToken != null && _accessToken!.trim().isNotEmpty,
    );
    if (raw is! Map) {
      throw PawCareApiException('Dữ liệu trạng thái lịch không hợp lệ.');
    }
    return Map<String, dynamic>.from(raw);
  }

  Future<Map<String, dynamic>> rescheduleBooking({
    required int bookingId,
    required String bookingStart,
  }) async =>
      Map<String, dynamic>.from(
        await put('/bookings/$bookingId/reschedule', {
          'bookingStart': bookingStart,
        }) as Map,
      );

  Future<Map<String, dynamic>> disputeDetail(int complaintId) async =>
      Map<String, dynamic>.from(await get('/disputes/$complaintId') as Map);

  Future<Map<String, dynamic>> disputeByBooking(int bookingId) async =>
      Map<String, dynamic>.from(
          await get('/bookings/$bookingId/dispute') as Map);

  Future<Map<String, dynamic>> sendDisputeMessage({
    required int complaintId,
    required String clientMessageId,
    required String content,
    List<Map<String, String>> attachments = const [],
  }) async =>
      Map<String, dynamic>.from(
        await post('/disputes/$complaintId/messages', {
          'clientMessageId': clientMessageId,
          'content': content,
          if (attachments.isNotEmpty) 'attachments': attachments,
        }) as Map,
      );

  Future<DisputeAttachmentBinary> downloadDisputeAttachment(
    int attachmentId, {
    String? fallbackFilename,
  }) async {
    if (baseUrl.isEmpty) {
      throw PawCareApiException(
          'Chưa cấu hình PawCare API. Kiểm tra assets/config/api.json.');
    }
    final headers = <String, String>{'Accept': '*/*'};
    if (_accessToken != null) {
      headers['Authorization'] = 'Bearer $_accessToken';
    }
    final request =
        http.Request('GET', Uri.parse('$baseUrl/disputes/attachments/$attachmentId'));
    request.headers.addAll(headers);
    try {
      final response =
          await _client.send(request).then(http.Response.fromStream);
      if (_hadTransportFailure) {
        _hadTransportFailure = false;
        scheduleMicrotask(_connectionRestored.notifyRecovered);
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        String message = 'Không thể tải tệp đính kèm';
        if (response.bodyBytes.isNotEmpty) {
          try {
            final text = utf8.decode(response.bodyBytes, allowMalformed: true);
            final decoded = jsonDecode(text);
            if (decoded is Map) {
              message = '${decoded['error'] ?? decoded['message'] ?? message}';
            }
          } catch (_) {}
        }
        throw PawCareApiException(message, response.statusCode);
      }
      final rawContentType =
          response.headers['content-type'] ?? 'application/octet-stream';
      final mediaType = rawContentType.split(';').first.trim().toLowerCase();
      final disposition = response.headers['content-disposition'] ?? '';
      final filename = _parseDispositionFilename(disposition) ??
          fallbackFilename ??
          'minh-chung-$attachmentId';
      return DisputeAttachmentBinary(
        filename: filename,
        mediaType: mediaType,
        bytes: response.bodyBytes,
      );
    } on PawCareApiException {
      rethrow;
    } catch (error, stackTrace) {
      _hadTransportFailure = true;
      if (kDebugMode) {
        debugPrint(
            'PawCare API GET /disputes/attachments/$attachmentId failed: $error\n$stackTrace');
      }
      throw PawCareApiException('Không thể kết nối PawCare API tại $baseUrl.');
    }
  }

  static String? _parseDispositionFilename(String header) {
    if (header.isEmpty) {
      return null;
    }
    final utf8Match =
        RegExp(r"filename\*\s*=\s*UTF-8''([^;\s]+)", caseSensitive: false)
            .firstMatch(header);
    if (utf8Match != null) {
      try {
        final decoded = Uri.decodeComponent(utf8Match.group(1)!).trim();
        if (decoded.isNotEmpty) {
          return decoded;
        }
      } catch (_) {}
    }
    final quoted = RegExp(r'filename\s*=\s*"([^"]+)"', caseSensitive: false)
        .firstMatch(header);
    if (quoted != null && quoted.group(1)!.trim().isNotEmpty) {
      return quoted.group(1)!.trim();
    }
    final plain = RegExp(r'filename\s*=\s*([^;\s]+)', caseSensitive: false)
        .firstMatch(header);
    if (plain != null && plain.group(1)!.trim().isNotEmpty) {
      return plain.group(1)!.trim();
    }
    return null;
  }

  Future<List<Map<String, dynamic>>> list(String path) async {
    final res = await listWithHeaders(path);
    return res.data;
  }

  Future<PawCareApiResponse<List<Map<String, dynamic>>>> listWithHeaders(
      String path) async {
    final res = await getWithHeaders(path);
    final data = res.data;
    if (data is List) {
      return PawCareApiResponse(
        data:
            data.cast<Map>().map((row) => Map<String, dynamic>.from(row)).toList(),
        headers: res.headers,
      );
    }
    final rows = data is Map ? data['data'] : null;
    return PawCareApiResponse(
      data: rows is List
          ? rows
              .cast<Map>()
              .map((row) => Map<String, dynamic>.from(row))
              .toList()
          : [],
      headers: res.headers,
    );
  }

  Future<PawCareApiResponse<dynamic>> getWithHeaders(String path,
          {bool authenticated = true}) =>
      _requestWithHeaders('GET', path, null, authenticated);

  Future<dynamic> get(String path, {bool authenticated = true}) async =>
      (await _requestWithHeaders('GET', path, null, authenticated)).data;
  Future<dynamic> post(String path, Map<String, dynamic> body,
          {bool authenticated = true}) async =>
      (await _requestWithHeaders('POST', path, body, authenticated)).data;
  Future<dynamic> put(String path, Map<String, dynamic> body) async =>
      (await _requestWithHeaders('PUT', path, body, true)).data;
  Future<dynamic> delete(String path) async =>
      (await _requestWithHeaders('DELETE', path, null, true)).data;

  Future<PawCareApiResponse<dynamic>> _requestWithHeaders(String method,
      String path, Map<String, dynamic>? body, bool authenticated) async {
    if (baseUrl.isEmpty) {
      throw PawCareApiException(
          'Chưa cấu hình PawCare API. Kiểm tra assets/config/api.json.');
    }
    final headers = <String, String>{'Content-Type': 'application/json'};
    if (authenticated && _accessToken != null) {
      headers['Authorization'] = 'Bearer $_accessToken';
    }
    final request = http.Request(method, Uri.parse('$baseUrl$path'));
    request.headers.addAll(headers);
    if (body != null) {
      request.body = jsonEncode(body);
    }
    try {
      final response =
          await _client.send(request).then(http.Response.fromStream);
      if (_hadTransportFailure) {
        _hadTransportFailure = false;
        scheduleMicrotask(_connectionRestored.notifyRecovered);
      }
      final normalizedHeaders = <String, String>{
        for (final entry in response.headers.entries)
          entry.key.toLowerCase(): entry.value,
      };
      final decoded = response.body.isEmpty
          ? <String, dynamic>{}
          : jsonDecode(response.body);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        final decodedMap =
            decoded is Map ? Map<String, dynamic>.from(decoded) : null;
        final message = decodedMap != null
            ? (decodedMap['error'] ??
                decodedMap['message'] ??
                'Không thể xử lý yêu cầu')
            : 'Không thể xử lý yêu cầu';
        final code = decodedMap?['code']?.toString();
        throw PawCareApiException(
          message.toString(),
          response.statusCode,
          code,
          decodedMap,
        );
      }
      return PawCareApiResponse(data: decoded, headers: normalizedHeaders);
    } on PawCareApiException {
      rethrow;
    } catch (error, stackTrace) {
      _hadTransportFailure = true;
      // Preserve a safe user message while retaining the root cause in debug
      // logs. Previously JSON/transport failures were indistinguishable in UI.
      if (kDebugMode) {
        debugPrint('PawCare API $method $path failed: $error\n$stackTrace');
      }
      throw PawCareApiException('Không thể kết nối PawCare API tại $baseUrl.');
    }
  }

  AuthSession _session(dynamic raw) {
    final data = Map<String, dynamic>.from(raw as Map);
    final session = AuthSession(
        accessToken: data['accessToken'] as String,
        refreshToken: data['refreshToken'] as String,
        profile: Map<String, dynamic>.from(data['profile'] as Map));
    useToken(session.accessToken);
    return session;
  }
}
