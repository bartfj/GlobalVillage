import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:hive/hive.dart';

import '../constants.dart';

/// 单条消息上限（约 2KB）。
const diagnosticMessageBytes = 2048;

/// 单条堆栈上限（约 8KB）。
const diagnosticStackBytes = 8192;

/// 环形日志最多保留的条数。
const diagnosticMaxEvents = 200;

/// 用户说明最长字符数。
const diagnosticNoteRunes = 500;

/// 单次上报体目标上限，留给传输层余量，服务端硬限制是 64KB。
const diagnosticMaxBodyBytes = 60 * 1024;

/// 单张截图在 Base64 编码前的上限。
const diagnosticMaxScreenshotBytes = 512 * 1024;

typedef PendingDiagnosticReport = ({
  Map<String, dynamic> report,
  String? screenshotBaseUrl,
  String? lastError,
  DateTime? lastAttemptAt,
});

const diagnosticContextKeys = {
  'appVersion',
  'os',
  'osVersion',
  'route',
  'lesson',
  'installId',
  'accountId',
};

/// 从已填好的路径里取出课号。模板 `/lesson/:lessonId` 不算具体课程。
String? lessonIdFromRoute(String route) {
  final match = RegExp(r'^/lesson/([^/?#]+)').firstMatch(route);
  final id = match?.group(1);
  if (id == null || id.isEmpty || id.startsWith(':')) return null;
  return id;
}

/// 同一课的答题页和结算页视为同一位置。
bool sameDiagnosticPlace(String previous, String next) {
  if (previous == next) return true;
  final previousId = lessonIdFromRoute(previous);
  final nextId = lessonIdFromRoute(next);
  return previousId != null && previousId == nextId;
}

/// 用路由参数替换模板，例如 `/lesson/:lessonId` 与 `i_u1l1` 得到 `/lesson/i_u1l1`。
String fillDiagnosticRoute(String name, Object? arguments) {
  if (name.isEmpty || arguments is! Map) return name;
  final keys = arguments.keys.whereType<String>().toList()
    ..sort((a, b) => b.length.compareTo(a.length));
  var path = name;
  for (final key in keys) {
    final value = arguments[key];
    final token = ':$key';
    if (value is! String || value.isEmpty || value.startsWith(':')) continue;
    if (!path.contains(token)) continue;
    path = path.replaceAll(token, value);
  }
  return path;
}

const diagnosticEventKeys = {'at', 'level', 'kind', 'message', 'stack'};

/// 去掉 token、密码和答题字段，只保留上报允许的键。
Map<String, dynamic> sanitizeDiagnosticReport(Map<String, dynamic> raw) {
  final events = raw['events'];
  final context = raw['context'];
  return {
    'reportId': raw['reportId'],
    'note': raw['note'],
    'context': _whitelistMap(context, diagnosticContextKeys),
    'events': [
      if (events is List)
        for (final event in events)
          if (event is Map) _whitelistMap(event, diagnosticEventKeys),
    ],
  };
}

Map<String, dynamic> _whitelistMap(Object? raw, Set<String> keys) {
  if (raw is! Map) return {};
  final map = <String, dynamic>{};
  for (final key in keys) {
    final value = raw[key];
    if (value is String) map[key] = value;
  }
  return map;
}

String redactDiagnosticText(String value) {
  var text = value;
  text = text.replaceAll(
    RegExp(r'Bearer\s+\S+', caseSensitive: false),
    'Bearer [redacted]',
  );
  text = text.replaceAll(
    RegExp(
      r'(accessToken|refreshToken|passwordHash|password|token)\s*[:=]\s*\S+',
      caseSensitive: false,
    ),
    '[redacted]',
  );
  return text;
}

String truncateUtf8(String value, int maxBytes) {
  if (utf8.encode(value).length <= maxBytes) return value;
  final buffer = StringBuffer();
  var size = 0;
  for (final rune in value.runes) {
    final char = String.fromCharCode(rune);
    final next = utf8.encode(char).length;
    if (size + next > maxBytes) break;
    buffer.write(char);
    size += next;
  }
  return buffer.toString();
}

String? truncateNote(String? value) {
  if (value == null) return null;
  final trimmed = value.trim();
  if (trimmed.isEmpty) return null;
  final runes = trimmed.runes.toList();
  if (runes.length <= diagnosticNoteRunes) return trimmed;
  return String.fromCharCodes(runes.take(diagnosticNoteRunes));
}

String newDiagnosticId() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

/// 全局入口。未安装时调用方静默跳过，避免音效等路径在测试里被迫初始化 Hive。
void recordDiagnosticError(String kind, Object error, [StackTrace? stack]) {
  final log = DiagnosticLog.instance;
  if (log == null) return;
  unawaited(
    log.record(level: 'error', kind: kind, message: '$error', stack: stack),
  );
}

void recordDiagnosticCrash(String kind, Object error, [StackTrace? stack]) {
  final log = DiagnosticLog.instance;
  if (log == null) return;
  unawaited(
    log.record(level: 'crash', kind: kind, message: '$error', stack: stack),
  );
}

/// 与学习记录分开的本地诊断环形日志，以及尚未上传的报告队列。
class DiagnosticLog {
  DiagnosticLog({
    Box<String>? box,
    DateTime Function()? clock,
    this.os,
    this.osVersion,
  }) : _box = box,
       clock = clock ?? DateTime.now {
    final saved = this.box.get(_routeKey);
    if (saved != null) route = saved;
    final savedLesson = this.box.get(_lessonKey);
    if (savedLesson != null) lesson = savedLesson;
    final savedCourse = this.box.get(_courseKey);
    if (savedCourse != null) course = savedCourse;
  }

  static const boxName = 'diagnostics';
  static const _eventsKey = 'events';
  static const _pendingKey = 'pending';
  static const _pendingScreenshotPrefix = 'pending_screenshot:';
  static const _routeKey = 'route';
  static const _lessonKey = 'lesson';
  static const _courseKey = 'course';

  static DiagnosticLog? instance;

  static void install(DiagnosticLog log) {
    instance = log;
  }

  final Box<String>? _box;
  final DateTime Function() clock;
  final String? os;
  final String? osVersion;

  String route = '';

  /// 上报里的位置。课内是「英语中级 · 经历叙述 · 交代背景 · i_u1l1」，
  /// 离开后只剩当前课程名，例如「英语中级」。
  String lesson = '';

  /// 当前选中的课程名。离开课时或专项练习后，上报退回这个名字。
  String course = '';
  String? _lastCrashKey;
  DateTime? _lastCrashAt;
  Future<void> _writes = Future.value();

  Box<String> get box => _box ?? Hive.box<String>(boxName);

  Future<void> setRoute(String value) async {
    if (value.contains(':') && route.isNotEmpty && !route.contains(':')) {
      return;
    }
    if (!sameDiagnosticPlace(route, value)) {
      lesson = course;
    }
    route = value;
    await _persistPlace();
  }

  /// 当前课程一切换就记下。人还在某一课或专项练习里时，不覆盖完整课名。
  Future<void> rememberCourse(String value) async {
    final onPlace = _onSpecificPlace;
    if (course == value && (onPlace || lesson == value)) return;
    course = value;
    if (!onPlace) lesson = value;
    await _persistPlace();
  }

  /// 进入某一课时记下可读课名，并写成带课号的路径。
  Future<void> rememberLesson({
    required String route,
    required String lesson,
  }) async {
    this.route = route;
    this.lesson = lesson;
    await _persistPlace();
  }

  bool get _onSpecificPlace =>
      lessonIdFromRoute(route) != null || route.startsWith('/practice/');

  Future<void> _persistPlace() async {
    try {
      await box.put(_routeKey, route);
      await box.put(_lessonKey, lesson);
      await box.put(_courseKey, course);
    } catch (_) {}
  }

  Future<void> record({
    required String level,
    required String kind,
    required String message,
    StackTrace? stack,
    bool queued = false,
  }) async {
    try {
      final safeMessage = truncateUtf8(
        redactDiagnosticText(message),
        diagnosticMessageBytes,
      );
      final safeStack = stack == null
          ? null
          : truncateUtf8(redactDiagnosticText('$stack'), diagnosticStackBytes);
      if (level == 'crash' && _duplicateCrash(safeMessage)) return;

      final event = {
        'id': newDiagnosticId(),
        'at': clock().toUtc().toIso8601String(),
        'level': level,
        'kind': kind,
        'message': safeMessage,
        // 上传失败自检事件默认 queued，避免 flush 时再打成新报告。
        'queued': queued,
        if (safeStack != null && safeStack.isNotEmpty) 'stack': safeStack,
      };
      await _writeInOrder(() async {
        final list = _readList(_eventsKey)..add(event);
        if (list.length > diagnosticMaxEvents) {
          list.removeRange(0, list.length - diagnosticMaxEvents);
        }
        await box.put(_eventsKey, jsonEncode(list));
      });
    } catch (_) {}
  }

  bool _duplicateCrash(String message) {
    final key = message;
    final now = clock();
    final previous = _lastCrashAt;
    if (_lastCrashKey == key &&
        previous != null &&
        now.difference(previous) < const Duration(seconds: 2)) {
      return true;
    }
    _lastCrashKey = key;
    _lastCrashAt = now;
    return false;
  }

  List<Map<String, dynamic>> get events => _readList(_eventsKey);

  List<Map<String, dynamic>> get pending => [
    for (final item in pendingReports) item.report,
  ];

  int get pendingCount => pendingReports.length;

  /// 逐条读取图片，仅在发送前将该附件从 Hive 读出。
  Iterable<PendingDiagnosticReport> get pendingReports sync* {
    final screenshotKeys = box.keys
        .whereType<String>()
        .where((key) => key.startsWith(_pendingScreenshotPrefix))
        .toList();
    for (final entry in _readList(_pendingKey)) {
      yield _pendingFromTextEntry(entry);
    }
    for (final key in screenshotKeys) {
      final stored = box.get(key);
      if (stored == null) continue;
      try {
        final entry = jsonDecode(stored);
        if (entry is! Map) continue;
        final map = Map<String, dynamic>.from(entry);
        final report = map['report'];
        final baseUrl = map['screenshotBaseUrl'];
        if (report is Map) {
          yield (
            report: Map<String, dynamic>.from(report),
            screenshotBaseUrl: baseUrl is String ? baseUrl : null,
            lastError: map['lastError'] is String
                ? map['lastError'] as String
                : null,
            lastAttemptAt: _parseAttemptAt(map['lastAttemptAt']),
          );
        } else if (map.containsKey('screenshot')) {
          // 早期没有来源地址的待发记录保留在本机。
          yield (
            report: map,
            screenshotBaseUrl: null,
            lastError: map['lastError'] is String
                ? map['lastError'] as String
                : null,
            lastAttemptAt: _parseAttemptAt(map['lastAttemptAt']),
          );
        }
      } on FormatException {
        // 损坏的本地记录不应阻塞其他报告。
      }
    }
  }

  PendingDiagnosticReport _pendingFromTextEntry(Map<String, dynamic> entry) {
    final nested = entry['report'];
    if (nested is Map && nested['reportId'] is String) {
      return (
        report: Map<String, dynamic>.from(nested),
        screenshotBaseUrl: null,
        lastError: entry['lastError'] is String
            ? entry['lastError'] as String
            : null,
        lastAttemptAt: _parseAttemptAt(entry['lastAttemptAt']),
      );
    }
    return (
      report: entry,
      screenshotBaseUrl: null,
      lastError: null,
      lastAttemptAt: null,
    );
  }

  DateTime? _parseAttemptAt(Object? raw) {
    if (raw is! String || raw.isEmpty) return null;
    return DateTime.tryParse(raw)?.toUtc();
  }

  String _screenshotKey(String reportId) =>
      '$_pendingScreenshotPrefix$reportId';

  bool isPending(String reportId) =>
      box.containsKey(_screenshotKey(reportId)) ||
      _readList(_pendingKey).any(
        (entry) => _pendingFromTextEntry(entry).report['reportId'] == reportId,
      );

  /// 把还没装进报告的事件打成一条无说明报告。没有新事件时不产生报告。
  Future<void> enqueueUnsent({required String installId, String? accountId}) =>
      _writeInOrder(() async {
        final fresh = [
          for (final event in events)
            if (event['queued'] != true) event,
        ];
        if (fresh.isEmpty) return;
        await _enqueue(
          fresh,
          note: null,
          installId: installId,
          accountId: accountId,
        );
      });

  /// 用户反馈：带上当前环形日志里的最近记录。说明可空。
  Future<PendingDiagnosticReport> enqueueFeedback({
    required String note,
    required String installId,
    String? accountId,
    Uint8List? screenshot,
    String? screenshotBaseUrl,
  }) => _writeInOrder(() async {
    if (screenshot != null &&
        (screenshot.isEmpty ||
            screenshot.length > diagnosticMaxScreenshotBytes)) {
      throw ArgumentError('截图大小不符合要求');
    }
    if (screenshot != null &&
        (screenshotBaseUrl == null || screenshotBaseUrl.isEmpty)) {
      throw ArgumentError('截图反馈缺少服务器地址');
    }
    return _enqueue(
      events,
      note: note,
      installId: installId,
      accountId: accountId,
      screenshot: screenshot,
      screenshotBaseUrl: screenshotBaseUrl,
    );
  });

  Future<void> markSent(String reportId) => _writeInOrder(() async {
    final key = _screenshotKey(reportId);
    if (box.containsKey(key)) {
      await box.delete(key);
      return;
    }
    final list = _readList(_pendingKey);
    list.removeWhere((entry) {
      final report = _pendingFromTextEntry(entry).report;
      return report['reportId'] == reportId;
    });
    await box.put(_pendingKey, jsonEncode(list));
  });

  /// 用户主动丢弃未送达条目（不上传）。
  Future<void> discardPending(String reportId) => markSent(reportId);

  Future<void> discardAllPending() => _writeInOrder(() async {
    for (final key in box.keys.whereType<String>().where(
      (key) => key.startsWith(_pendingScreenshotPrefix),
    )) {
      await box.delete(key);
    }
    await box.put(_pendingKey, jsonEncode(const []));
  });

  /// 记录一次发送失败原因，供排查与界面提示。
  Future<void> recordAttempt(String reportId, String error) =>
      _writeInOrder(() async {
        final at = clock().toUtc().toIso8601String();
        final safeError = truncateUtf8(
          redactDiagnosticText(error),
          diagnosticMessageBytes,
        );
        final key = _screenshotKey(reportId);
        if (box.containsKey(key)) {
          final raw = box.get(key);
          if (raw == null) return;
          try {
            final decoded = jsonDecode(raw);
            if (decoded is! Map) return;
            final entry = Map<String, dynamic>.from(decoded);
            entry['lastError'] = safeError;
            entry['lastAttemptAt'] = at;
            await box.put(key, jsonEncode(entry));
          } on FormatException {
            // 损坏记录跳过。
          }
          return;
        }
        final list = _readList(_pendingKey);
        for (var i = 0; i < list.length; i++) {
          final current = _pendingFromTextEntry(list[i]);
          if (current.report['reportId'] != reportId) continue;
          list[i] = {
            'report': current.report,
            'lastError': safeError,
            'lastAttemptAt': at,
          };
          await box.put(_pendingKey, jsonEncode(list));
          return;
        }
      });

  Future<T> _writeInOrder<T>(Future<T> Function() write) {
    final result = _writes.then((_) => write());
    _writes = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<PendingDiagnosticReport> _enqueue(
    List<Map<String, dynamic>> source, {
    required String? note,
    required String installId,
    required String? accountId,
    Uint8List? screenshot,
    String? screenshotBaseUrl,
  }) async {
    final included = {
      for (final event in source)
        if (event['id'] is String) event['id'] as String,
    };
    final id = newDiagnosticId();
    final report = sanitizeDiagnosticReport(
      _fit({
        'reportId': id,
        'note': truncateNote(note),
        'context': {
          'appVersion': kAppVersion,
          'os': os ?? Platform.operatingSystem,
          'osVersion': osVersion ?? Platform.operatingSystemVersion,
          'route': route,
          if (lesson.isNotEmpty) 'lesson': lesson,
          'installId': installId,
          if (accountId != null && accountId.isNotEmpty) 'accountId': accountId,
        },
        'events': [for (final event in source) _publicEvent(event)],
      }),
    );
    if (screenshot == null) {
      final queue = _readList(_pendingKey)..add(report);
      await box.put(_pendingKey, jsonEncode(queue));
    } else {
      report['screenshot'] = base64Encode(screenshot);
      await box.put(
        _screenshotKey(id),
        jsonEncode({'report': report, 'screenshotBaseUrl': screenshotBaseUrl}),
      );
    }

    if (included.isNotEmpty) {
      final list = events;
      for (final event in list) {
        if (included.contains(event['id'])) event['queued'] = true;
      }
      try {
        await box.put(_eventsKey, jsonEncode(list));
      } catch (_) {
        // 报告已存盘，后续可以重新打包这部分事件。
      }
    }
    return (
      report: report,
      screenshotBaseUrl: screenshotBaseUrl,
      lastError: null,
      lastAttemptAt: null,
    );
  }

  Map<String, dynamic> _publicEvent(Map<String, dynamic> event) => {
    'at': event['at'],
    'level': event['level'],
    'kind': event['kind'],
    'message': event['message'],
    if (event['stack'] is String) 'stack': event['stack'],
  };

  Map<String, dynamic> _fit(Map<String, dynamic> report) {
    final events = (report['events'] as List).cast<Map<String, dynamic>>();
    while (events.isNotEmpty &&
        utf8.encode(jsonEncode(report)).length > diagnosticMaxBodyBytes) {
      events.removeAt(0);
    }
    return report;
  }

  List<Map<String, dynamic>> _readList(String key) {
    final raw = box.get(key);
    if (raw == null) return [];
    try {
      final value = jsonDecode(raw);
      if (value is! List) return [];
      return [
        for (final item in value)
          if (item is Map) Map<String, dynamic>.from(item),
      ];
    } catch (_) {
      return [];
    }
  }
}
