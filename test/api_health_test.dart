import 'package:english_village/data/sources/api_health.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('health ok returns service name and latency', () async {
    final client = MockClient((request) async {
      expect(request.url.toString(), 'https://api.example/v1/health');
      return http.Response('{"ok":true,"service":"global_village_server"}', 200);
    });
    final result = await checkApiHealth(
      'https://api.example/v1',
      client: client,
    );
    expect(result.ok, isTrue);
    expect(result.statusCode, 200);
    expect(result.detail, 'global_village_server');
    expect(result.elapsedMs, greaterThanOrEqualTo(0));
  });

  test('network failure is reported as unreachable', () async {
    final client = MockClient((request) async {
      throw Exception('socket');
    });
    final result = await checkApiHealth(
      'https://api.example/v1',
      client: client,
    );
    expect(result.ok, isFalse);
    expect(result.detail, isNotEmpty);
  });
}
