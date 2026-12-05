import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pawcare_customer_mobile/app/pawcare_app.dart';
import 'package:pawcare_customer_mobile/core/config/app_config.dart';

void main() {
  testWidgets('saved API URL cannot redirect refresh from build endpoint', (tester) async {
    SharedPreferences.setMockInitialValues({
      'pawcare.api_url': 'https://old.invalid/api/v1',
      'pawcare.access_token': 'access',
      'pawcare.refresh_token': 'refresh',
      'pawcare.profile': jsonEncode({'id': 1, 'role': 'CUSTOMER'}),
    });
    Uri? requested;
    await http.runWithClient(() async {
      await tester.pumpWidget(const PawCareApp());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(requested, isNotNull);
      expect(requested.toString(), '${AppConfig.apiBaseUrl}/auth/refresh');
      expect(requested!.host, isNot('old.invalid'));
      await tester.pumpWidget(const SizedBox());
    }, () => MockClient((request) async {
      requested = request.url;
      return http.Response('{"error":"expired"}', 401,
          headers: {'content-type': 'application/json'});
    }));
  });
}
