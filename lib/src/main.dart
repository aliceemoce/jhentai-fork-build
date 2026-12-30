import 'dart:async';
import 'dart:io';

import 'package:desktop_webview_window/desktop_webview_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:get/get.dart';
// 注意：file_picker 的公开入口在条件导出下会解析到 stub 桩（只有断言、没有 registerWith），
// 所以这里直接引真实的 windows 实现文件。
import 'package:device_info_plus/device_info_plus.dart';
import 'package:file_picker/src/windows/file_picker_windows.dart';
import 'package:local_auth_windows/local_auth_windows.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider_windows/path_provider_windows.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher_windows/url_launcher_windows.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/network/jh_request.dart';
import 'package:jhentai/src/routes/getx_router_observer.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/pages/home_page.dart';
import 'package:jhentai/src/cli/stats_rank_cli.dart';
import 'package:jhentai/src/cli/bt_download_verify_cli.dart';
import 'package:jhentai/src/service/app_update_service.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/built_in_blocked_user_service.dart';
import 'package:jhentai/src/service/clash_bridge_service.dart';
import 'package:jhentai/src/service/home_feed_refresher.dart';
import 'package:jhentai/src/service/cloud_service.dart';
import 'package:jhentai/src/service/frame_rate_service.dart';
import 'package:jhentai/src/service/gallery_download_service.dart';
import 'package:jhentai/src/service/google_drive_auth_service.dart';
import 'package:jhentai/src/service/google_drive_upload_service.dart';
import 'package:jhentai/src/service/bt_download_service.dart';
import 'package:jhentai/src/service/gallery_title_service.dart';
import 'package:jhentai/src/service/history_service.dart';
import 'package:jhentai/src/service/isolate_service.dart';
import 'package:jhentai/src/service/jh_service.dart';
import 'package:jhentai/src/service/local_block_rule_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/local_gallery_service.dart';
import 'package:jhentai/src/service/gallery_engagement_stats_store.dart';
import 'package:jhentai/src/service/stats_search_list_store.dart';
import 'package:jhentai/src/service/deleted_download_record_service.dart';
import 'package:jhentai/src/service/manual_delete_record_service.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/service/read_progress_service.dart';
import 'package:jhentai/src/service/schedule_service.dart';
import 'package:jhentai/src/service/search_history_service.dart';
import 'package:jhentai/src/enum/daily_auto_download_run_source.dart';
import 'package:jhentai/src/service/daily_auto_download_service.dart';
import 'package:jhentai/src/service/download_queue_service.dart';
import 'package:jhentai/src/service/storage_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/service/tag_search_order_service.dart';
import 'package:jhentai/src/service/tag_translation_service.dart';
import 'package:jhentai/src/service/volume_service.dart';
import 'package:jhentai/src/service/windows_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/archive_bot_setting.dart';
import 'package:jhentai/src/setting/daily_auto_download_setting.dart';
import 'package:jhentai/src/setting/download_queue_setting.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/setting/google_drive_setting.dart';
import 'package:jhentai/src/setting/bt_download_setting.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/favorite_setting.dart';
import 'package:jhentai/src/setting/keyboard_shortcut_setting.dart';
import 'package:jhentai/src/setting/mirror_download_setting.dart';
import 'package:jhentai/src/setting/mouse_setting.dart';
import 'package:jhentai/src/setting/my_tags_setting.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:jhentai/src/setting/performance_setting.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/read_setting.dart';
import 'package:jhentai/src/setting/security_setting.dart';
import 'package:jhentai/src/setting/site_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/setting/super_resolution_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/widget/app_manager.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/desktop_settings_importer.dart';
import 'package:jhentai/src/utils/windows_single_instance.dart';
import 'package:jhentai/src/service/self_update_service.dart';
import 'package:jhentai/src/service/session_lifecycle_service.dart';
import 'package:jhentai/src/service/ui_freeze_watchdog.dart';

import 'config/runtime_flags.dart';
import 'config/theme_config.dart';
import 'network/archive_bot_request.dart';

List<JHLifeCircleBean> lifeCircleBeans = [
  ehRequest,
  jhRequest,
  archiveBotRequest,
  appUpdateService,
  galleryDownloadService,
  googleDriveAuthService,
  googleDriveUploadService,
  btDownloadService,
  galleryTitleService,
  downloadQueueService,
  archiveDownloadService,
  localBlockRuleService,
  deletedDownloadRecordService,
  manualDeleteRecordService,
  galleryEngagementStatsStore,
  statsSearchListStore,
  localGalleryService,
  cloudConfigService,
  frameRateService,
  historyService,
  isolateService,
  localConfigService,
  readProgressService,
  log,
  sessionLifecycleService,
  pathService,
  quickSearchService,
  dailyAutoDownloadService,
  scheduleService,
  searchHistoryService,
  storageService,
  superResolutionService,
  tagTranslationService,
  tagSearchOrderOptimizationService,
  volumeService,
  keyboardShortcutSetting,
  windowService,
  advancedSetting,
  downloadSetting,
  googleDriveSetting,
  btDownloadSetting,
  downloadQueueSetting,
  archiveBotSetting,
  dailyAutoDownloadSetting,
  ehSetting,
  favoriteSetting,
  mouseSetting,
  myTagsSetting,
  networkSetting,
  performanceSetting,
  preferenceSetting,
  readSetting,
  securitySetting,
  siteSetting,
  styleSetting,
  superResolutionSetting,
  userSetting,
  keyboardShortcutSetting,
  mirrorDownloadSetting,
  builtInBlockedUserService,
  clashBridgeService,
];

Future<void> main(List<String> args) async {
  // F121：`--self-update-handoff=<oldPid>` 是旧进程无感重启时传给新版本进程的标记，
  // 不能进入普通启动参数（否则首页会把未知参数当 URL 解析）。
  final SelfUpdateHandoff? selfUpdateHandoff = parseSelfUpdateHandoffArg(args);
  args = stripSelfUpdateHandoffArg(args);
  launchArguments = args;

  if (GetPlatform.isDesktop && runWebViewTitleBarWidget(args)) {
    return;
  }

  jhHeadlessCliMode = args.contains('--daily-auto-download') ||
      args.contains('--stats-rank-search') ||
      args.contains('--verify-bt-download');

  // F121：固定入口 exe（release 目录）启动时先看 `current.json` 指向的版本目录；
  // 指向别的目录就把启动参数原样转交给那个版本的 exe，自己退出。
  // F126：headless CLI（如计划任务 --daily-auto-download）同样要转发到当前版本并等其退出，
  // 否则入口会运行 entry 内旧副本，自更新后计划任务一直跑旧代码。
  if (Platform.isWindows && !GetPlatform.isWeb) {
    if (jhHeadlessCliMode) {
      final int? forwardedExitCode = await forwardCliToCurrentSelfUpdateVersion(args);
      if (forwardedExitCode != null) {
        log.info('Self-update: forwarded headless CLI launch to current version directory (exit=$forwardedExitCode).');
        exit(forwardedExitCode);
      }
    } else if (await dispatchToCurrentSelfUpdateVersion(args)) {
      log.info('Self-update: dispatched launch to current version directory.');
      exit(0);
    }
  }

  /// 单实例必须用命名互斥抢在最前面：晚于服务初始化再做，第二个实例已经拉起
  /// 一个 Mihomo 子内核、占掉一批本地端口，镜像和代理链路会直接互相踩。
  /// F121：无感重启交接的新版本进程最多等旧进程释放互斥 25 秒，不能当作重复实例直接退出。
  if (Platform.isWindows &&
      !jhHeadlessCliMode &&
      !acquireWindowsSingleInstance(waitForExisting: selfUpdateHandoff != null ? const Duration(seconds: 25) : Duration.zero)) {
    log.warning('Another JHenTai desktop instance is already running; exit immediately.');
    exit(0);
  }

  WidgetsFlutterBinding.ensureInitialized();

  // F116：对齐本机 NeeView 的 CacheMemorySize=200（MB），保留最近解码的阅读页，
  // 退出阅读页/切回时直接命中内存缓存而不是重新解码。仍由 Flutter ImageCache 按 LRU 有界淘汰。
  PaintingBinding.instance.imageCache.maximumSize = 200;
  PaintingBinding.instance.imageCache.maximumSizeBytes = 200 * 1024 * 1024;

  // 编译生成的插件注册文件（.dart_tool/flutter_build/dart_plugin_registrant.dart）里，
  // windows 与 linux 两段都是空的：本机 Flutter 3.47.1 没给桌面端解析出任何 Dart 侧实现，
  // 于是取目录、读生物识别、读版本号这些调用全部抛 MissingPluginException
  // （日志里 plugins.flutter.io/local_auth 与 dev.fluttercommunity.plus/package_info 各有二十来次）。
  // 这里逐个显式挂上，补上工具该做没做的事。
  final List<String> windowsPluginRegisterErrors = <String>[];
  if (Platform.isWindows) {
    final Map<String, void Function()> windowsPluginRegistrars = <String, void Function()>{
      'path_provider_windows': PathProviderWindows.registerWith,
      'local_auth_windows': LocalAuthWindows.registerWith,
      'package_info_plus': PackageInfoPlusWindowsPlugin.registerWith,
      'device_info_plus': DeviceInfoPlusWindowsPlugin.registerWith,
      'file_picker': FilePickerWindows.registerWith,
      'url_launcher_windows': UrlLauncherWindows.registerWith,
      'share_plus': SharePlusWindowsPlugin.registerWith,
      'wakelock_plus': WakelockPlusWindowsPlugin.registerWith,
    };
    for (final MapEntry<String, void Function()> item in windowsPluginRegistrars.entries) {
      try {
        item.value();
      } catch (e) {
        // 单个插件挂不上不能挡住启动，也不能连累其它插件，记下来等服务起来后再报
        windowsPluginRegisterErrors.add('${item.key}: $e');
      }
    }
  }

  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    systemNavigationBarColor: Colors.transparent,
    systemNavigationBarDividerColor: Colors.transparent,

    /// Otherwise the system (and many OEM ROMs even with gesture navigation) draws a translucent scrim behind the navigation bar,
    /// which doesn't match the color of our bottom navigation bar.
    systemNavigationBarContrastEnforced: false,
    statusBarColor: Colors.transparent,
  ));


  lifeCircleBeans = topologicalSort(lifeCircleBeans);
  // 逐个记下每个服务初始化花了多久。启动慢的时候，这份记录能直接指出是谁拖的，
  // 不必再靠反复试。只记超过阈值的，正常启动不会把日志刷满。
  final Stopwatch bootWatch = Stopwatch()..start();
  jhBootWatch = bootWatch;
  for (JHLifeCircleBean bean in lifeCircleBeans) {
    final int before = bootWatch.elapsedMilliseconds;
    await bean.initBean();
    if (Platform.isAndroid && identical(bean, pathService)) {
      await DesktopSettingsImporter.importIfNeeded();
    }
    if (identical(bean, pathService) && !jhHeadlessCliMode && Platform.isWindows) {
      unawaited(UiFreezeWatchdog.start(
        logDirPath: '${pathService.getVisibleDir().path}${Platform.pathSeparator}logs',
      ));
    }
    final int cost = bootWatch.elapsedMilliseconds - before;
    if (cost >= 100) {
      log.info('Startup slow: ${bean.runtimeType} took ${cost}ms');
    }
  }
  log.info('Startup: all beans ready in ${bootWatch.elapsedMilliseconds}ms');

  if (windowsPluginRegisterErrors.isNotEmpty) {
    log.warning('Startup: windows plugin register failed -> ${windowsPluginRegisterErrors.join(' | ')}');
  }

  // 启动时自动配置 Clash Bridge：检测 Clash → 注入进程规则 → 绑定代理
  // 纯镜像直连模式下浏览和下载都不经过内置代理池，跳过自动配置：
  // 不再启动 MihomoPool、不再探测全部节点；残留的旧回环代理由 GoogleDriveAuthService
  // 在初始化时一次性清理并切回系统代理 / DIRECT。
  if (!jhHeadlessCliMode && GetPlatform.isDesktop && Platform.isWindows) {
    if (mirrorDownloadSetting.isDirectMirrorOnlyMode) {
      log.info('Clash Bridge: skipped auto setup (direct mirror-only mode)');
    } else {
      clashBridgeService.autoSetupOnStartup().then((String? result) {
        if (result != null) {
          log.info('Clash Bridge: $result');
        }
      }).catchError((Object e) {
        log.warning('Clash Bridge startup error: $e');
      });
    }
  }

  if (await _handleCliMode(args)) {
    exit(0);
  }

  if (GetPlatform.isDesktop) {
    // 这个单实例检查要起一个 PowerShell 子进程，就挡在 runApp 之前。
    // 机器忙或杀软正在扫 powershell.exe 时，子进程可能几十秒才返回，窗口会一起被拖住。
    // 因此给 3 秒上限：宁可多开一个窗口，也不能让界面永远出不来。
    final bool anotherGui = await _anotherGuiJhentaiProcessExists()
        .timeout(const Duration(seconds: 3), onTimeout: () {
      log.warning('Single instance check timed out; treat as no other instance.');
      return false;
    });
    if (anotherGui) {
      log.warning('Another JHenTai GUI instance is already running; exit to avoid duplicate window.');
      exit(0);
    }
  }

  runApp(const MyApp());

  // 记下首帧真正画出来的时刻。启动慢时靠这条能分清：是初始化慢，还是首帧慢。
  WidgetsBinding.instance.addPostFrameCallback((_) {
    log.info('Startup: first frame drawn in ${bootWatch.elapsedMilliseconds}ms');
    // F121：无感重启交接的新版本首帧就绪后写 ready 标记，旧进程轮询到后退出。
    if (selfUpdateHandoff != null) {
      writeSelfUpdateReadyMarker(defaultSelfUpdateDataDir(), selfUpdateHandoff.oldPid);
      log.info('Self-update: handoff ready marker written for old pid ${selfUpdateHandoff.oldPid}');
    }
  });

  // 清理无界面的自动下载进程，并等它们真正退出。这两步要拉系统命令、还要等进程结束，
  // 单是等待就占一秒多，放在界面之前等于让用户干等。界面已经出来了，这里放到后面做。
  if (!jhHeadlessCliMode && GetPlatform.isDesktop && Platform.isWindows) {
    unawaited(() async {
      await _terminateHeadlessDailyAutoDownloadProcesses();
      await Future<void>.delayed(const Duration(seconds: 1));
    }());
  }

  // 代理配置完成（或纯镜像模式跳过代理配置）后，持续守护首屏直到首页出现画廊：
  // 首次镜像请求两个站点各自超时最坏可超过 60 秒，之前只等 60 秒会先于失败退出，
  // 首页永远停在空白刷新图标；现在由 recoverHomeFeedUntilLoaded 在请求结束
  // 且仍为空白时自动重拉（最多 10 分钟，失败重试间隔 5 秒）。
  if (!jhHeadlessCliMode && GetPlatform.isDesktop && Platform.isWindows) {
    unawaited(clashBridgeService.setupDone.then((_) => recoverHomeFeedUntilLoaded()).catchError((Object e) {
      log.warning('Home feed startup recovery error: $e');
    }));
  }
}

Future<void> _terminateHeadlessDailyAutoDownloadProcesses() async {
  if (!Platform.isWindows) {
    return;
  }
  try {
    final result = await Process.run(
      'powershell',
      [
        '-NoProfile',
        '-Command',
        'Get-CimInstance Win32_Process -Filter "Name=\'jhentai.exe\'" | Where-Object { \$_.ProcessId -ne $pid -and \$_.CommandLine -like \'*--daily-auto-download*\' } | ForEach-Object { Stop-Process -Id \$_.ProcessId -Force -ErrorAction SilentlyContinue }',
      ],
    ).timeout(const Duration(seconds: 10));
    if (result.exitCode != 0) {
      log.warning('Terminate headless daily auto download processes failed: ${result.stderr}');
    }
  } catch (e) {
    log.warning('Terminate headless daily auto download processes skipped: $e');
  }
}

Future<bool> _anotherGuiJhentaiProcessExists() async {
  if (!Platform.isWindows) {
    return false;
  }
  // Same diagnostic switch as windows_single_instance.dart: lets an isolated
  // verification build (@JHENTAI_DATA_DIR) run its UI tests while the user's
  // normal instance keeps running.
  if (Platform.environment['JHENTAI_ALLOW_MULTI_INSTANCE'] == '1') {
    return false;
  }
  try {
    final result = await Process.run(
      'powershell',
      [
        '-NoProfile',
        '-Command',
        '(Get-Process jhentai -ErrorAction SilentlyContinue | Where-Object { \$_.Id -ne $pid -and \$_.MainWindowHandle -ne 0 }).Count',
      ],
    ).timeout(const Duration(seconds: 10));
    if (result.exitCode != 0) {
      return false;
    }
    return (int.tryParse(result.stdout.toString().trim()) ?? 0) > 0;
  } catch (e) {
    /// PATH 缺少 System32 时 Process.run('powershell') 会抛 ProcessException；
    /// 不能因为检测不了别的实例就卡在 runApp 之前（窗口永远不出来）。
    log.warning('Check another GUI jhentai process skipped: $e');
    return false;
  }
}

Future<bool> _shouldSkipDailyAutoDownloadCli() async {
  if (!Platform.isWindows) {
    return false;
  }
  try {
    final result = await Process.run(
      'powershell',
      [
        '-NoProfile',
        '-Command',
        '\$gui = (Get-Process jhentai -ErrorAction SilentlyContinue | Where-Object { \$_.Id -ne $pid -and \$_.MainWindowHandle -ne 0 }).Count; \$cli = (Get-CimInstance Win32_Process -Filter "Name=\'jhentai.exe\'" | Where-Object { \$_.ProcessId -ne $pid -and \$_.CommandLine -like \'*--daily-auto-download*\' }).Count; if (\$gui -gt 0 -or \$cli -gt 0) { 1 } else { 0 }',
      ],
    ).timeout(const Duration(seconds: 10));
    if (result.exitCode != 0) {
      return false;
    }
    return (int.tryParse(result.stdout.toString().trim()) ?? 0) > 0;
  } catch (e) {
    log.warning('Check daily auto download CLI instances skipped: $e');
    return false;
  }
}

Future<bool> _handleCliMode(List<String> args) async {
  if (args.contains('--stats-rank-search')) {
    await runStatsRankSearchCli(args);
    return true;
  }

  if (args.contains('--verify-bt-download')) {
    await runBtDownloadVerifyCli(args);
    return true;
  }

  final runDailyAutoDownload = args.contains('--daily-auto-download');
  if (!runDailyAutoDownload) {
    return false;
  }

  /// 开关关闭后，即使系统里还残留旧计划任务（或用户手动带参数启动）也不能再执行每日下载。
  if (!dailyAutoDownloadSetting.enabled.value) {
    log.info('Daily auto download CLI skipped: dailyAutoDownloadSetting.enabled=false');
    return true;
  }

  if (await _shouldSkipDailyAutoDownloadCli()) {
    log.warning('Daily auto download CLI skipped: GUI or another daily-auto-download instance is already running');
    return true;
  }

  // 无界面模式走不到「界面就绪」那一步，下载任务明细要在这里先读好；
  // 不读的话下面按任务下载时拿不到数据，进程会一直空转不做事。
  await galleryDownloadService.ensureTasksLoaded();

  // 网站 Hidden 不再挂进客户端屏蔽链；每日自动只认本地 block_rule 等，无需为过滤预拉 My Tags。

  final force = args.contains('--force');

  final backfillIndex = args.indexOf('--backfill-days');
  if (backfillIndex >= 0 && backfillIndex + 1 < args.length) {
    final days = int.tryParse(args[backfillIndex + 1]) ?? 30;
    await dailyAutoDownloadService.runDailyAutoDownloadBackfill(days: days);
    return true;
  }

  DateTime? targetLocalDay;
  final dateIndex = args.indexOf('--date');
  if (dateIndex >= 0 && dateIndex + 1 < args.length) {
    final parts = args[dateIndex + 1].split('-');
    if (parts.length == 3) {
      final y = int.tryParse(parts[0]);
      final m = int.tryParse(parts[1]);
      final d = int.tryParse(parts[2]);
      if (y != null && m != null && d != null) {
        targetLocalDay = DateTime(y, m, d);
      }
    }
  }

  final result = await dailyAutoDownloadService.runDailyAutoDownload(
    force: force,
    targetLocalDay: targetLocalDay,
    runSource: DailyAutoDownloadRunSource.scheduled,
    waitForDownloads: (targetLocalDay != null || force) ? false : null,
  );
  if (!result.success) {
    log.warning('Daily auto download cli mode finished with errors: ${result.errors.join(', ')}');
  }
  return true;
}

class MyApp extends StatelessWidget {
  const MyApp({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    Widget app = GetMaterialApp(
      title: 'JHenTai',
      themeMode: styleSetting.themeMode.value,
      theme: ThemeConfig.theme(styleSetting.lightThemeColor.value, Brightness.light),
      darkTheme: ThemeConfig.theme(styleSetting.darkThemeColor.value, Brightness.dark),

      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [
        Locale('en', 'US'),
        Locale('zh', 'CN'),
        Locale('zh', 'TW'),
        Locale('ko', 'KR'),
        Locale('pt', 'BR'),
      ],
      locale: preferenceSetting.locale.value,
      fallbackLocale: const Locale('en', 'US'),
      translations: LocaleText(),

      getPages: Routes.pages,
      initialRoute: securitySetting.enablePasswordAuth.isTrue || securitySetting.enableBiometricAuth.isTrue ? Routes.lock : Routes.home,
      navigatorObservers: [GetXRouterObserver(), FullScreenPageObserver()],

      /// Without the contrast scrim, navigation bar icons must follow the app theme to stay visible. Pages like the read page override it.
      builder: (context, child) =>
          AnnotatedRegion<SystemUiOverlayStyle>(
            value: SystemUiOverlayStyle(
              systemNavigationBarIconBrightness: Theme
                  .of(context)
                  .brightness == Brightness.dark ? Brightness.light : Brightness.dark,
            ),
            child: AppManager(child: child!),
          ),

      /// enable swipe back feature
      popGesture: preferenceSetting.enableSwipeBackGesture.isTrue,
      onReady: () {
        final Stopwatch readyWatch = Stopwatch()..start();
        for (JHLifeCircleBean bean in lifeCircleBeans) {
          final int before = readyWatch.elapsedMilliseconds;
          bean.afterBeanReady();
          final int cost = readyWatch.elapsedMilliseconds - before;
          if (cost >= 50) {
            log.info('Startup: afterBeanReady sync ${bean.runtimeType} blocked ${cost}ms');
          }
        }
        log.info('Startup: afterBeanReady dispatched in ${readyWatch.elapsedMilliseconds}ms');
        WidgetsBinding.instance.addPostFrameCallback((_) {
          log.info('Startup: first frame after afterBeanReady at ${jhBootWatch?.elapsedMilliseconds}ms');
        });
      },
    );

    /// https://github.com/flutter/flutter/issues/182444
    if (Platform.isWindows) {
      app = ExcludeSemantics(child: app);
    }
    return app;
  }
}

List<JHLifeCircleBean> topologicalSort(List<JHLifeCircleBean> lifeCircleBeans) {
  // Maps to store the visiting state and result order
  final visiting = <JHLifeCircleBean, bool>{};
  final visited = <JHLifeCircleBean, bool>{};
  final result = <JHLifeCircleBean>[];

  // Helper function for DFS
  void visit(JHLifeCircleBean node) {
    if (visited.containsKey(node)) {
      return;
    }
    if (visiting[node] == true) {
      throw Exception('Circular dependency detected');
    }
    visiting[node] = true;
    for (final dependency in node.initDependencies) {
      visit(dependency);
    }
    visiting[node] = false;
    visited[node] = true;
    result.add(node);
  }

  // Visit all nodes
  for (final node in lifeCircleBeans) {
    visit(node);
  }

  return result.toList();
}
