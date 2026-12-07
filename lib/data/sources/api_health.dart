import 'dart:convert';

import 'package:http/http.dart' as http;

import 'api_base_url.dart';

/// 一次 /v1/health 探测结果。
class ApiHealthResult {
  const ApiHealthResult({
    required this.ok,
    required this.baseUrl,
    required this.elapsedMs,
    this.statusCode,
    this.detail,
  });

  final bool ok;
  final String baseUrl;
  final int elapsedMs;
  final int? statusCode;
  final String? detail;
}

/// 探测当前 API 是否可达（GET `$baseUrl/health`，无鉴权）。
Future<ApiHealthResult> checkApiHealth(
  String baseUrl, {
  http.Client? client,
  Duration timeout = const Duration(seconds: 5),
}) async {
  final normalized = normalizeApiBaseUrl(baseUrl) ?? kApiBaseUrl;
  final uri = Uri.parse('$normalized/health');
  final owned = client == null;
  final httpClient = client ?? http.Client();
  final sw = Stopwatch()..start();
  try {
    final response = await httpClient.get(uri).timeout(timeout);
    sw.stop();
    var detail = 'HTTP ${response.statusCode}';
    try {
      final body = jsonDecode(response.body);
      if (body is Map && body['ok'] == true) {
        detail = body['service'] is String
            ? body['service'] as String
            : 'ok';
        return ApiHealthResult(
          ok: response.statusCode >= 200 && response.statusCode < 300,
          baseUrl: normalized,
          elapsedMs: sw.elapsedMilliseconds,
          statusCode: response.statusCode,
          detail: detail,
        );
      }
    } on FormatException {
      // 非 JSON 仍按状态码判断。
    }
    return ApiHealthResult(
      ok: false,
      baseUrl: normalized,
      elapsedMs: sw.elapsedMilliseconds,
      statusCode: response.statusCode,
      detail: detail,
    );
  } catch (error) {
    sw.stop();
    return ApiHealthResult(
      ok: false,
      baseUrl: normalized,
      elapsedMs: sw.elapsedMilliseconds,
      detail: error.runtimeType.toString(),
    );
  } finally {
    if (owned) httpClient.close();
  }
}
