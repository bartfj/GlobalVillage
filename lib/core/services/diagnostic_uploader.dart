import 'dart:typed_data';

import '../../app/auth_controller.dart';
import '../../data/sources/report_api.dart';
import '../../data/sources/settings_store.dart';
import 'diagnostic_log.dart';

/// 一次补发结果：已送达条数、仍待发送条数、最近失败原因码。
class FeedbackFlushResult {
  const FeedbackFlushResult({
    required this.sent,
    required this.remaining,
    this.lastError,
  });

  static const empty = FeedbackFlushResult(sent: 0, remaining: 0);

  final int sent;
  final int remaining;
  final String? lastError;

  bool get allSent => remaining == 0;

  @override
  bool operator ==(Object other) =>
      other is FeedbackFlushResult &&
      sent == other.sent &&
      remaining == other.remaining &&
      lastError == other.lastError;

  @override
  int get hashCode => Object.hash(sent, remaining, lastError);
}

/// 把本地未发送的诊断报告上传到现有服务端。失败时保留队列。
class DiagnosticUploader {
  DiagnosticUploader({
    required DiagnosticLog log,
    required ReportApi api,
    required SettingsStore settings,
    required AuthState Function() readAuth,
  }) : _log = log,
       _api = api,
       _settings = settings,
       _readAuth = readAuth;

  final DiagnosticLog _log;
  final ReportApi _api;
  final SettingsStore _settings;
  final AuthState Function() _readAuth;
  final _sending = <String, Future<bool>>{};

  /// 自动补发（启动/回前台）。账号或服务地址不匹配的条目跳过，等用户手动重试。
  Future<bool> flush() async {
    final result = await flushPending();
    return result.allSent;
  }

  /// 发送待发送报告。[userInitiated] 为真时也重试 auth/base_url 不匹配项。
  Future<FeedbackFlushResult> flushPending({
    bool userInitiated = false,
  }) async {
    final accountId = _accountId(_readAuth());
    await _log.enqueueUnsent(
      installId: await _settings.ensureInstallId(),
      accountId: accountId,
    );
    var sent = 0;
    String? lastError;
    for (final report in _log.pendingReports.toList()) {
      final id = report.report['reportId'];
      if (!userInitiated && _isStickyClientError(report.lastError)) {
        lastError ??= report.lastError;
        continue;
      }
      if (await _sendReport(report)) {
        sent++;
        continue;
      }
      if (id is String) {
        for (final pending in _log.pendingReports) {
          if (pending.report['reportId'] == id) {
            lastError = pending.lastError;
            break;
          }
        }
      }
      lastError ??= report.lastError;
    }
    return FeedbackFlushResult(
      sent: sent,
      remaining: _log.pendingCount,
      lastError: lastError,
    );
  }

  static bool _isStickyClientError(String? code) =>
      code == 'auth_mismatch' || code == 'base_url_mismatch';

  int get pendingCount => _log.pendingCount;

  Future<void> discardAllPending() => _log.discardAllPending();

  Future<bool> submitNote(String note) => submitFeedback(note: note);

  /// 先保存用户反馈，再发送本条报告。false 表示已留在本地队列。
  Future<bool> submitFeedback({
    required String note,
    Uint8List? screenshot,
  }) async {
    final accountId = _accountId(_readAuth());
    final screenshotBaseUrl = screenshot == null
        ? null
        : _api.screenshotBaseUrl;
    final report = await _log.enqueueFeedback(
      note: note,
      installId: await _settings.ensureInstallId(),
      accountId: accountId,
      screenshot: screenshot,
      screenshotBaseUrl: screenshotBaseUrl,
    );
    return _sendReport(report);
  }

  Future<bool> _sendReport(PendingDiagnosticReport item) async {
    final id = item.report['reportId'];
    if (id is! String || id.isEmpty) return false;
    final active = _sending[id];
    if (active != null) return active;
    if (!_log.isPending(id)) return true;

    final attempt = _deliver(item, id);
    _sending[id] = attempt;
    try {
      return await attempt;
    } finally {
      _sending.remove(id);
    }
  }

  Future<bool> _deliver(PendingDiagnosticReport item, String id) async {
    final report = item.report;
    final auth = _readAuth();
    var token = auth.accessToken;
    String? screenshotBaseUrl;
    if (report.containsKey('screenshot')) {
      screenshotBaseUrl = item.screenshotBaseUrl;
      if (screenshotBaseUrl == null ||
          screenshotBaseUrl != _api.screenshotBaseUrl) {
        await _fail(id, 'base_url_mismatch');
        return false;
      }
      final context = report['context'];
      if (context is! Map<String, dynamic>) {
        await _fail(id, 'invalid_context');
        return false;
      }
      final originalAccount = context['accountId'];
      if (originalAccount == null) {
        token = null;
      } else if (_accountId(auth) != originalAccount ||
          token == null ||
          token.isEmpty) {
        await _fail(id, 'auth_mismatch');
        return false;
      }
    }
    try {
      await _api.submit(
        report,
        accessToken: token,
        screenshotBaseUrl: screenshotBaseUrl,
      );
      await _log.markSent(id);
      return true;
    } catch (error) {
      await _fail(id, _failureCode(error));
      return false;
    }
  }

  Future<void> _fail(String id, String code) async {
    // 同一原因短时间内只记一条诊断，避免每次自动 flush 刷屏。
    final recentSame = _log.pendingReports.any((pending) {
      if (pending.report['reportId'] != id) return false;
      if (pending.lastError != code) return false;
      final at = pending.lastAttemptAt;
      if (at == null) return false;
      return DateTime.now().toUtc().difference(at) < const Duration(minutes: 5);
    });
    if (!recentSame) {
      await _log.record(
        level: 'error',
        kind: 'report_upload',
        message: 'reportId=$id reason=$code',
        queued: true,
      );
    }
    await _log.recordAttempt(id, code);
  }

  String _failureCode(Object error) {
    if (error is ReportSubmitException) {
      final message = error.message;
      if (message.contains('网络')) return 'network';
      final status = RegExp(r'上报失败 \((\d+)\)').firstMatch(message);
      if (status != null) return 'http_${status.group(1)}';
      if (message.contains('截图')) return 'screenshot_ack';
      return 'ack';
    }
    return 'error';
  }

  String? _accountId(AuthState auth) {
    final userKey = auth.userKey;
    if (!auth.isOnline || userKey == null) return null;
    final id = userKey.substring(AuthState.onlineKeyPrefix.length);
    return id.isEmpty ? null : id;
  }
}
