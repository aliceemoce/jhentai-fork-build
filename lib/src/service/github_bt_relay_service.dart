import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:jhentai/src/service/google_drive_auth_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/bt_download_setting.dart';
import 'package:jhentai/src/utils/proxy_util.dart';

/// F88：GitHub Actions BT 中转。
///
/// 把 `.torrent` 地址和 Google Drive 目标画廊文件夹交给私有 GitHub 仓库的
/// `workflow_dispatch` workflow：云端 runner 下载种子、解压并按 `0.ext`、`1.ext`
/// 排列图片，再直接上传目标 Drive 文件夹；本机只轮询 Actions 运行状态。
class GitHubBtRelayService {
  static const String _apiBase = 'https://api.github.com';

  /// 与 Google Drive 同一套代理判定：本机往往不能直连 api.github.com
  /// （实测直连 10s 超时、经系统代理 1.1s 200），Dio 默认直连会 30s 超时，
  /// 导致中转派发必败并回退本地 BT。
  Dio _newDio() {
    final Dio dio = Dio(
      BaseOptions(
        baseUrl: _apiBase,
        connectTimeout: const Duration(seconds: 30),
        receiveTimeout: const Duration(seconds: 30),
        sendTimeout: const Duration(seconds: 30),
        headers: const <String, dynamic>{
          'Accept': 'application/vnd.github+json',
          'X-GitHub-Api-Version': '2022-11-28',
        },
      ),
    );
    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () {
        final HttpClient httpClient = createRawHttpClient();
        httpClient.connectionTimeout = const Duration(seconds: 30);
        httpClient.idleTimeout = const Duration(seconds: 30);
        httpClient.findProxy = (_) => googleDriveAuthService.resolvedProxyDirective;
        return httpClient;
      },
    );
    return dio;
  }

  bool get isConfigured {
    final String token = btDownloadSetting.githubRelayToken.value.trim();
    final String repo = btDownloadSetting.githubRelayRepo.value.trim();
    final String workflow = btDownloadSetting.githubRelayWorkflow.value.trim();
    final String ref = btDownloadSetting.githubRelayRef.value.trim();
    return btDownloadSetting.enableGitHubBtRelay.value &&
        token.isNotEmpty &&
        repo.isNotEmpty &&
        workflow.isNotEmpty &&
        ref.isNotEmpty;
  }

  Map<String, String> _authHeaders() {
    final String token = btDownloadSetting.githubRelayToken.value.trim();
    if (token.isEmpty) {
      throw StateError('GitHub relay token is empty');
    }
    return <String, String>{'Authorization': 'Bearer $token'};
  }

  String get _repo => btDownloadSetting.githubRelayRepo.value.trim();
  String get _workflow => btDownloadSetting.githubRelayWorkflow.value.trim();
  String get _ref => btDownloadSetting.githubRelayRef.value.trim();

  String _runTitle(String jobTag) => 'bt-relay-$jobTag';

  /// 触发 workflow 并等到本次 run 出现在 Actions 列表里，返回 run id。
  ///
  /// workflow_dispatch 的 204 响应不返回 run id，所以用唯一 `job_tag` 生成的
  /// run-name 在列表中匹配自己的 run。
  Future<int> dispatch({
    required String torrentUrl,
    required String driveDir,
    required String jobTag,
  }) async {
    if (!isConfigured) {
      throw StateError('GitHub BT relay is not configured');
    }
    final Dio dio = _newDio();
    final DateTime dispatchedAt = DateTime.now().toUtc();
    final Response<dynamic> resp = await dio.post(
      '/repos/$_repo/actions/workflows/$_workflow/dispatches',
      data: <String, dynamic>{
        'ref': _ref,
        'inputs': <String, String>{
          'torrent_url': torrentUrl,
          'drive_dir': driveDir,
          'job_tag': jobTag,
        },
      },
      options: Options(headers: _authHeaders()),
    );
    if (resp.statusCode != 204 && resp.statusCode != 200 && resp.statusCode != 201) {
      throw StateError('GitHub workflow dispatch failed: HTTP ${resp.statusCode} ${resp.data}');
    }

    final String expectedTitle = _runTitle(jobTag);
    for (int attempt = 0; attempt < 20; attempt++) {
      final Response<dynamic> listResp = await dio.get(
        '/repos/$_repo/actions/workflows/$_workflow/runs',
        queryParameters: <String, dynamic>{
          'event': 'workflow_dispatch',
          'branch': _ref,
          'per_page': 30,
        },
        options: Options(headers: _authHeaders()),
      );
      final dynamic data = listResp.data;
      if (data is Map && data['workflow_runs'] is List) {
        for (final dynamic raw in data['workflow_runs'] as List) {
          if (raw is! Map) {
            continue;
          }
          final String displayTitle = '${raw['display_title'] ?? ''}';
          final String name = '${raw['name'] ?? ''}';
          if (displayTitle != expectedTitle && name != expectedTitle) {
            continue;
          }
          final int? id = int.tryParse('${raw['id']}');
          final DateTime? createdAt = DateTime.tryParse('${raw['created_at'] ?? ''}')?.toUtc();
          if (id == null) {
            continue;
          }
          if (createdAt != null && createdAt.isBefore(dispatchedAt.subtract(const Duration(seconds: 90)))) {
            continue;
          }
          log.info('GitHubBtRelay: dispatched run=$id repo=$_repo workflow=$_workflow jobTag=$jobTag');
          return id;
        }
      }
      await Future<void>.delayed(const Duration(seconds: 2));
    }
    throw StateError('GitHub workflow dispatched but run "$expectedTitle" not found in 40s');
  }

  Future<GitHubBtRelayRun> getRun(int runId) async {
    final Dio dio = _newDio();
    final Response<dynamic> resp = await dio.get(
      '/repos/$_repo/actions/runs/$runId',
      options: Options(headers: _authHeaders()),
    );
    final dynamic data = resp.data;
    if (data is! Map) {
      throw StateError('GitHub run response is not a JSON object');
    }
    return GitHubBtRelayRun(
      id: runId,
      status: '${data['status'] ?? 'queued'}',
      conclusion: data['conclusion'] == null ? null : '${data['conclusion']}',
      htmlUrl: data['html_url'] == null ? null : '${data['html_url']}',
    );
  }

  Future<void> cancelRun(int runId) async {
    try {
      final Dio dio = _newDio();
      await dio.post(
        '/repos/$_repo/actions/runs/$runId/cancel',
        options: Options(headers: _authHeaders()),
      );
    } catch (e) {
      log.debug('GitHubBtRelay: cancel run $runId failed: $e');
    }
  }
}

class GitHubBtRelayRun {
  final int id;
  final String status;
  final String? conclusion;
  final String? htmlUrl;

  const GitHubBtRelayRun({
    required this.id,
    required this.status,
    this.conclusion,
    this.htmlUrl,
  });

  bool get isCompleted => status == 'completed';

  bool get isSuccess => isCompleted && (conclusion == 'success' || conclusion == 'neutral');

  bool get isFailed => isCompleted && !isSuccess;

  String get displayStatus {
    if (!isCompleted) {
      return status;
    }
    return conclusion == null ? status : '$status/$conclusion';
  }
}

GitHubBtRelayService githubBtRelayService = GitHubBtRelayService();
