import 'dart:io' show Directory, Platform;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive/hive.dart';
import 'package:path_provider/path_provider.dart';

import '../core/services/backup_service.dart';
import '../core/services/check_in_reminders.dart';
import '../core/services/diagnostic_log.dart';
import '../core/services/diagnostic_uploader.dart';
import '../core/services/phonetic_lookup_service.dart';
import '../core/services/sound_service.dart';
import '../core/services/sync_service.dart';
import '../core/services/tts_service.dart';
import '../data/models/check_in.dart';
import '../data/models/course.dart';
import '../data/models/course_track.dart';
import '../data/models/learning_language.dart';
import '../data/repositories/check_in_repository.dart';
import '../data/repositories/course_repository.dart';
import '../data/repositories/progress_repository.dart';
import '../data/repositories/reward_repository.dart';
import '../data/repositories/user_repository.dart';
import '../data/sources/check_in_store.dart';
import '../data/sources/cloud_auth_api.dart';
import '../data/sources/content_cache.dart';
import '../data/sources/content_documents.dart';
import '../data/sources/course_loader.dart';
import '../data/sources/progress_store.dart';
import '../data/sources/learning_store.dart';
import '../data/sources/report_api.dart';
import '../data/sources/reward_store.dart';
import '../data/sources/settings_store.dart';
import '../data/sources/skill_practice_progress_store.dart';
import '../data/sources/sync_api.dart';
import '../data/sources/token_store.dart';
import '../data/sources/user_store.dart';
import 'api_base_url_controller.dart';
import 'app_strings.dart';
import 'auth_controller.dart';
import 'selected_track_controller.dart';
import 'ui_language_controller.dart';

final settingsStoreProvider = Provider<SettingsStore>((ref) => SettingsStore());

final userStoreProvider = Provider<UserStore>((ref) => UserStore());

final backupServiceProvider = Provider<BackupService>(
  (ref) => BackupService(userStore: ref.watch(userStoreProvider)),
);

final userRepositoryProvider = Provider<UserRepository>(
  (ref) => UserRepository(store: ref.watch(userStoreProvider)),
);

/// 当前在线服务地址（应用内配置优先，否则用编译期 API_BASE_URL）
final apiBaseUrlProvider = StateNotifierProvider<ApiBaseUrlController, String>((
  ref,
) {
  return ApiBaseUrlController(ref.watch(settingsStoreProvider));
});

/// 界面语言覆盖（null = 自动跟随课程解释语言）
final uiLanguageOverrideProvider =
    StateNotifierProvider<UiLanguageController, UiLanguage?>((ref) {
      return UiLanguageController(ref.watch(settingsStoreProvider));
    });

/// 实际生效的界面语言：覆盖优先；自动时中文课程用英文界面，其余用中文界面
final uiLanguageProvider = Provider<UiLanguage>((ref) {
  final override = ref.watch(uiLanguageOverrideProvider);
  if (override != null) return override;
  return ref.watch(selectedTrackProvider).language == LearningLanguage.chinese
      ? UiLanguage.english
      : UiLanguage.chinese;
});

/// 界面字符串表
final stringsProvider = Provider<S>((ref) => S(ref.watch(uiLanguageProvider)));

/// 在线账号 API 客户端（每次请求读取当前服务地址）
final cloudAuthApiProvider = Provider<CloudAuthApi>((ref) {
  final settings = ref.watch(settingsStoreProvider);
  return CloudAuthApi(readBaseUrl: () => settings.apiBaseUrl);
});

/// refresh token 安全存储
final tokenStoreProvider = Provider<TokenStore>((ref) => SecureTokenStore());

/// 进度同步 API
final syncApiProvider = Provider<SyncApi>((ref) {
  final settings = ref.watch(settingsStoreProvider);
  return SyncApi(readBaseUrl: () => settings.apiBaseUrl);
});

/// 诊断报告上传
final reportApiProvider = Provider<ReportApi>((ref) {
  final settings = ref.watch(settingsStoreProvider);
  return ReportApi(readBaseUrl: () => settings.apiBaseUrl);
});

/// 启动补发与用户反馈共用。日志本体在 [DiagnosticLog.instance]。
final diagnosticUploaderProvider = Provider<DiagnosticUploader>((ref) {
  final settings = ref.watch(settingsStoreProvider);
  return DiagnosticUploader(
    log: DiagnosticLog.instance ?? DiagnosticLog(),
    api: ref.watch(reportApiProvider),
    settings: settings,
    readAuth: () => ref.read(authProvider),
  );
});

/// 待发送反馈条数变化时递增，驱动侧栏副标题刷新。
final pendingFeedbackTickProvider = StateProvider<int>((ref) => 0);

/// 同步过程（抽屉展示当前步骤和已等待时间）
final syncActivityProvider = StateProvider<SyncActivity>(
  (ref) => const SyncActivity(),
);

/// 进度同步服务（仅在线会话启用）
// 显式声明变量类型：与 authProvider 相互引用，避免顶层类型推断循环
final Provider<SyncService?> syncServiceProvider = Provider<SyncService?>((
  ref,
) {
  final online = ref.watch(authProvider.select((auth) => auth.isOnline));
  if (!online) return null;
  final service = SyncService(
    api: ref.watch(syncApiProvider),
    settings: ref.watch(settingsStoreProvider),
    readAuth: () => ref.read(authProvider),
    refreshAccessToken: () =>
        ref.read(authProvider.notifier).refreshAccessToken(),
    onActivity: (activity) {
      ref.read(syncActivityProvider.notifier).state = activity;
    },
    onMerged: () {
      ref.read(selectedTrackProvider.notifier).reload();
      ref.read(progressRevisionProvider.notifier).state++;
    },
  );
  ref.onDispose(service.dispose);
  return service;
});

/// 认证状态（会话持久化，启动时自动恢复）
final StateNotifierProvider<AuthController, AuthState> authProvider =
    StateNotifierProvider<AuthController, AuthState>(
      (ref) => AuthController(
        ref.watch(userRepositoryProvider),
        cloudAuth: ref.watch(cloudAuthApiProvider),
        tokenStore: ref.watch(tokenStoreProvider),
        onBoundToOnline: (fromUserKey, toUserKey) async {
          await SyncService.copyStoredSlot(
            ref.read(settingsStoreProvider),
            fromUserKey,
            toUserKey,
          );
        },
      ),
    );

/// 当前学习大类（按账号持久化）
final selectedTrackProvider =
    StateNotifierProvider<SelectedTrackController, CourseTrack>((ref) {
      final controller = SelectedTrackController(
        settings: ref.watch(settingsStoreProvider),
        readUserKey: () => ref.read(authProvider).userKey,
        onChanged: () => ref.read(syncServiceProvider)?.scheduleUpload(),
      );
      ref.listen<AuthState>(authProvider, (_, __) => controller.reload());
      return controller;
    });

/// 已发布学习内容。测试里不访问网络，避免打到本机正在跑的服务。
final contentCacheProvider = FutureProvider<ContentDocuments>((ref) async {
  final settings = ref.watch(settingsStoreProvider);
  try {
    final support = await getApplicationSupportDirectory();
    final cache = ContentCache(
      root: Directory('${support.path}/content_cache'),
      readBaseUrl: () => settings.apiBaseUrl,
    );
    await cache.sync(
      allowNetwork: Platform.environment['FLUTTER_TEST'] != 'true',
    );
    ref.onDispose(cache.close);
    return cache;
  } catch (_) {
    return const EmptyContentDocuments();
  }
});

/// 全部大类课程（启动时先等一小段已发布内容，再加载）
final allCoursesProvider = FutureProvider<List<Course>>((ref) async {
  final documents = await ref.watch(contentCacheProvider.future);
  return CourseLoader(documents: documents).loadAll();
});

/// 当前大类对应的课程（同步，依赖 allCourses 已加载）
final courseProvider = Provider<Course>((ref) {
  final track = ref.watch(selectedTrackProvider);
  final courses = ref.watch(allCoursesProvider).requireValue;
  return courses.firstWhere((c) => c.id == track.id);
});

final courseRepositoryProvider = Provider<CourseRepository>(
  (ref) => CourseRepository(ref.watch(courseProvider)),
);

/// 无会话时返回 null，避免登出瞬间 `userKey!` 空断言崩溃
final progressStoreProvider = Provider<ProgressStore?>((ref) {
  final userKey = ref.watch(authProvider.select((state) => state.userKey));
  if (userKey == null) return null;
  return ProgressStore(userKey: userKey);
});

final progressRepositoryProvider = Provider<ProgressRepository?>((ref) {
  final store = ref.watch(progressStoreProvider);
  if (store == null) return null;
  return ProgressRepository(
    store: store,
    course: ref.watch(courseProvider),
    onSaved: () => ref.read(syncServiceProvider)?.scheduleUpload(),
  );
});

final rewardRepositoryProvider = Provider<RewardRepository?>((ref) {
  final userKey = ref.watch(authProvider.select((state) => state.userKey));
  if (userKey == null) return null;
  return RewardRepository(
    store: RewardStore(userKey: userKey),
    course: ref.watch(courseProvider),
    onAwarded: () => ref.read(syncServiceProvider)?.scheduleUpload(),
    readBonusTrees: () => CheckInStatus.fromDays(
      CheckInStore(userKey: userKey).days,
      ref.read(checkInClockProvider)(),
    ).bonusTrees,
  );
});

final rewardRevisionProvider = StateProvider<int>((ref) => 0);

final checkInClockProvider = Provider<DateTime Function()>(
  (ref) => DateTime.now,
);

final checkInRepositoryProvider = Provider<CheckInRepository?>((ref) {
  if (!Hive.isBoxOpen(CheckInStore.boxName)) return null;
  final userKey = ref.watch(authProvider.select((state) => state.userKey));
  if (userKey == null) return null;
  var active = true;
  ref.onDispose(() => active = false);
  return CheckInRepository(
    store: CheckInStore(userKey: userKey),
    onRecorded: () {
      if (active && ref.read(authProvider).userKey == userKey) {
        ref.read(syncServiceProvider)?.scheduleUpload();
      }
    },
  );
});

final _checkInEventsProvider = StreamProvider<BoxEvent>((ref) {
  final repository = ref.watch(checkInRepositoryProvider);
  return repository?.store.watch() ?? const Stream.empty();
});

final checkInDayRevisionProvider = StateProvider<int>((ref) => 0);

final checkInStatusProvider = Provider<CheckInStatus?>((ref) {
  final repository = ref.watch(checkInRepositoryProvider);
  if (repository == null) return null;
  ref.watch(_checkInEventsProvider);
  ref.watch(checkInDayRevisionProvider);
  return CheckInStatus.fromDays(
    repository.store.days,
    ref.watch(checkInClockProvider)(),
  );
});

final checkInRemindersProvider = Provider<CheckInReminders>(
  (ref) => CheckInReminders(),
);

final checkInReminderTapProvider = StateProvider<int>((ref) => 0);

final checkInRemindersReadyProvider = FutureProvider<void>((ref) async {
  void openLearning() => ref.read(checkInReminderTapProvider.notifier).state++;

  final openedFromNotification = await ref
      .watch(checkInRemindersProvider)
      .initialize(openLearning);
  if (openedFromNotification) openLearning();
});

final _checkInReminderEventsProvider = StreamProvider<BoxEvent>((ref) {
  final userKey = ref.watch(checkInRepositoryProvider)?.store.userKey;
  if (userKey == null) return const Stream.empty();
  return ref.watch(settingsStoreProvider).watchCheckInReminderOptIn(userKey);
});

final checkInReminderOptInProvider = Provider<DateTime?>((ref) {
  final userKey = ref.watch(checkInRepositoryProvider)?.store.userKey;
  if (userKey == null) return null;
  ref.watch(_checkInReminderEventsProvider);
  return ref.watch(settingsStoreProvider).checkInReminderOptIn(userKey);
});

final checkInReminderPermissionProvider = FutureProvider.autoDispose<bool>((
  ref,
) async {
  ref.watch(checkInDayRevisionProvider);
  final reminders = ref.watch(checkInRemindersProvider);
  await ref.watch(checkInRemindersReadyProvider.future);
  return reminders.hasPermission();
});

/// 进度版本号：完成课程后 +1，驱动学习路径页刷新
final progressRevisionProvider = StateProvider<int>((ref) => 0);

final learningStoreProvider = Provider<LearningStore?>((ref) {
  final userKey = ref.watch(authProvider).userKey;
  return userKey == null ? null : LearningStore(userKey: userKey);
});

/// 专项章节进度；无会话时 null
final skillPracticeProgressStoreProvider =
    Provider<SkillPracticeProgressStore?>((ref) {
      final userKey = ref.watch(authProvider).userKey;
      if (userKey == null) return null;
      return SkillPracticeProgressStore(userKey: userKey);
    });

/// 专项章节进度版本：完成一章后 +1，驱动章节地图刷新
final skillPracticeProgressRevisionProvider = StateProvider<int>((ref) => 0);

final soundServiceProvider = Provider<SoundService>((ref) {
  final service = SoundService();
  ref.onDispose(service.dispose);
  return service;
});

final ttsServiceProvider = Provider<TtsService>((ref) {
  final service = TtsService(
    documents: ref.watch(contentCacheProvider).asData?.value,
  );
  ref.onDispose(service.dispose);
  return service;
});

final phoneticLookupProvider = Provider<PhoneticLookupService>((ref) {
  final service = PhoneticLookupService(
    documents: ref.watch(contentCacheProvider).asData?.value,
  );
  ref.onDispose(service.dispose);
  return service;
});
