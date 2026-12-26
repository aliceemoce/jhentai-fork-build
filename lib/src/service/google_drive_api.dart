import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;

/// Google Drive API 调用错误。
class GoogleDriveApiException implements Exception {
  final int? statusCode;
  final String message;

  GoogleDriveApiException(this.statusCode, this.message);

  @override
  String toString() =>
      statusCode == null ? 'GoogleDriveApiException: $message' : 'GoogleDriveApiException($statusCode): $message';
}

/// Google Drive 文件简要信息（列表用）。
class GoogleDriveFileSummary {
  final String id;
  final String name;
  final String mimeType;

  const GoogleDriveFileSummary({
    required this.id,
    required this.name,
    this.mimeType = '',
  });
}

/// 获取 Google access token 的回调；[forceRefresh] 为 true 时必须忽略过期时间强制刷新。
typedef GoogleAccessTokenProvider = Future<String> Function({bool forceRefresh});

/// Google Drive v3 最小客户端（纯 Dart，不依赖 Flutter，便于单测与命令行自检）。
///
/// 使用完整 `drive` scope 并带 `supportsAllDrives`，可访问共享盘里的既有目标目录。
class GoogleDriveApi {
  static const String _driveFilesEndpoint = 'https://www.googleapis.com/drive/v3/files';
  static const String _driveUploadEndpoint = 'https://www.googleapis.com/upload/drive/v3/files';
  static const String _folderMimeType = 'application/vnd.google-apps.folder';

  /// Google 官方建议 ≤5MB 用 multipart 单请求上传，只有大文件才用 resumable。
  /// 云端直存的图片通常约 100KB，走 resumable 要多一次 POST 建会话，绕代理时
  /// 每张图白丢 2–3 秒；改成 multipart 后整张图只需要一次 Google 请求。
  static const int _multipartMaxBytes = 5 * 1024 * 1024;
  static int _multipartBoundarySeed = 0;

  final Dio dio;
  final GoogleAccessTokenProvider tokenProvider;

  GoogleDriveApi({required this.dio, required this.tokenProvider});

  /// 转义 Drive 查询语句里单引号字符串的值。
  static String escapeQueryValue(String value) => value.replaceAll('\\', '\\\\').replaceAll("'", "\\'");

  /// 在 [parentId] 下查找名为 [name] 的文件夹的查询语句。
  static String folderQuery(String name, String parentId) {
    return "name = '${escapeQueryValue(name)}' and '${escapeQueryValue(parentId)}' in parents "
        "and mimeType = '$_folderMimeType' and trashed = false";
  }

  /// 跨所有云端硬盘查找名为 [name] 的文件夹的查询语句。
  static String globalFolderQuery(String name) {
    return "name = '${escapeQueryValue(name)}' and mimeType = '$_folderMimeType' and trashed = false";
  }

  /// 生成可安全用作 Drive 文件夹名的字符串（去控制字符、路径分隔符，限制长度）。
  static String sanitizeFolderName(String raw) {
    String value = raw.replaceAll(RegExp(r'[\x00-\x1f\x7f/\\:*?"<>|]'), '_').trim();
    if (value.length > 180) {
      value = value.substring(0, 180).trim();
    }
    if (value.isEmpty) {
      value = 'untitled';
    }
    return value;
  }

  static String mimeTypeForFileName(String fileName) {
    final String ext = p.extension(fileName).toLowerCase();
    switch (ext) {
      case '.jpg':
      case '.jpeg':
        return 'image/jpeg';
      case '.png':
        return 'image/png';
      case '.webp':
        return 'image/webp';
      case '.gif':
        return 'image/gif';
      case '.bmp':
        return 'image/bmp';
      case '.avif':
        return 'image/avif';
      default:
        return 'application/octet-stream';
    }
  }

  /// 查找名为 [name] 的文件夹；[parentId] 为 null 时跨所有云端硬盘查找。
  Future<String?> findFolder(String name, {String? parentId}) async {
    final bool global = parentId == null;
    final Response<dynamic> search = await _send(
      (String token) => dio.get(
        _driveFilesEndpoint,
        queryParameters: {
          'q': global ? globalFolderQuery(name) : folderQuery(name, parentId),
          'fields': 'files(id,name)',
          'spaces': 'drive',
          'pageSize': 10,
          'supportsAllDrives': 'true',
          'includeItemsFromAllDrives': 'true',
          'corpora': 'allDrives',
        },
        options: Options(headers: {HttpHeaders.authorizationHeader: 'Bearer $token'}),
      ),
    );

    final dynamic data = search.data;
    if (data is Map && data['files'] is List) {
      for (final dynamic file in data['files'] as List) {
        if (file is Map && file['id'] is String && (file['id'] as String).isNotEmpty) {
          return file['id'] as String;
        }
      }
    }
    return null;
  }

  /// 列出 [folderId] 下未删除的所有文件（自动翻页）。
  Future<List<GoogleDriveFileSummary>> listFilesInFolder(String folderId) async {
    final List<GoogleDriveFileSummary> files = <GoogleDriveFileSummary>[];
    String? pageToken;
    do {
      final Map<String, dynamic> query = <String, dynamic>{
        'q': "'${escapeQueryValue(folderId)}' in parents and trashed = false",
        'fields': 'nextPageToken,files(id,name,mimeType)',
        'spaces': 'drive',
        'pageSize': 1000,
        'supportsAllDrives': 'true',
        'includeItemsFromAllDrives': 'true',
        if (pageToken != null && pageToken.isNotEmpty) 'pageToken': pageToken,
      };
      final Response<dynamic> response = await _send(
        (String token) => dio.get(
          _driveFilesEndpoint,
          queryParameters: query,
          options: Options(headers: <String, dynamic>{HttpHeaders.authorizationHeader: 'Bearer $token'}),
        ),
      );
      final dynamic data = response.data;
      if (data is Map && data['files'] is List) {
        for (final dynamic raw in data['files'] as List) {
          if (raw is! Map) {
            continue;
          }
          final String id = '${raw['id'] ?? ''}';
          final String name = '${raw['name'] ?? ''}';
          if (id.isEmpty || name.isEmpty) {
            continue;
          }
          files.add(GoogleDriveFileSummary(
            id: id,
            name: name,
            mimeType: '${raw['mimeType'] ?? ''}',
          ));
        }
      }
      pageToken = data is Map && data['nextPageToken'] is String ? data['nextPageToken'] as String : null;
    } while (pageToken != null && pageToken.isNotEmpty);
    return files;
  }

  /// 从 My Drive/共享盘解析多级路径（如 `H盘/jhentai/download`），
  /// 已存在的目录直接复用；[createIfMissing] 为 false 时不存在即报错。
  Future<String> resolveFolderPath(String rawPath, {bool createIfMissing = true}) async {
    final List<String> segments = rawPath
        .replaceAll('\\', '/')
        .split('/')
        .map((String segment) => segment.trim())
        .where((String segment) => segment.isNotEmpty)
        .map(sanitizeFolderName)
        .toList();
    if (segments.isEmpty) {
      throw GoogleDriveApiException(null, '云端目标路径为空');
    }
    String? currentId;
    for (int i = 0; i < segments.length; i++) {
      final String name = segments[i];
      // 第一级跨所有云端硬盘找，才能命中共享盘根下的「H盘」；
      // 后续级别按 parentId 逐级下降，避免同名目录串到别处。
      final String? existing = i == 0 ? await findFolder(name) : await findFolder(name, parentId: currentId!);
      if (existing != null) {
        currentId = existing;
        continue;
      }
      if (!createIfMissing) {
        throw GoogleDriveApiException(null, '云端目标目录不存在: ${segments.sublist(0, i + 1).join('/')}');
      }
      currentId = await findOrCreateFolder(name: name, parentId: i == 0 ? 'root' : currentId!);
    }
    return currentId!;
  }

  /// 在 [parentId]（默认根目录 `root`）下查找或创建名为 [name] 的文件夹，返回文件夹 id。
  Future<String> findOrCreateFolder({required String name, String parentId = 'root'}) async {
    final String? existing = await findFolder(name, parentId: parentId);
    if (existing != null) {
      return existing;
    }

    final Response<dynamic> created = await _send(
      (String token) => dio.post(
        _driveFilesEndpoint,
        queryParameters: {'fields': 'id,name', 'supportsAllDrives': 'true'},
        data: {
          'name': name,
          'mimeType': _folderMimeType,
          'parents': [parentId],
        },
        options: Options(headers: {HttpHeaders.authorizationHeader: 'Bearer $token'}),
      ),
    );
    final dynamic createdData = created.data;
    if (createdData is Map && createdData['id'] is String) {
      return createdData['id'] as String;
    }
    throw GoogleDriveApiException(null, '创建文件夹后未返回 id: $createdData');
  }

  /// 把内存字节直接写到 [folderId]（不经过本地文件），返回 Drive 文件 id。
  ///
  /// 云端直存下载使用此方法：网络收到的图片字节在内存里直接交给 Drive。
  /// ≤5MB 走 multipart 单请求（metadata + 字节一次 POST）；>5MB 走 resumable。
  Future<String> uploadBytes({
    required List<int> bytes,
    required String name,
    required String folderId,
    String? mimeType,
    CancelToken? cancelToken,
  }) async {
    final int length = bytes.length;
    final String contentType = mimeType ?? mimeTypeForFileName(name);
    if (length <= _multipartMaxBytes) {
      return _uploadBytesMultipart(
        bytes: bytes,
        name: name,
        folderId: folderId,
        contentType: contentType,
        cancelToken: cancelToken,
      );
    }

    final Response<dynamic> init = await _send(
      (String token) => dio.post(
        _driveUploadEndpoint,
        queryParameters: {'uploadType': 'resumable', 'fields': 'id,name,size', 'supportsAllDrives': 'true'},
        cancelToken: cancelToken,
        data: {
          'name': name,
          'parents': [folderId],
          'mimeType': contentType,
        },
        options: Options(headers: {
          HttpHeaders.authorizationHeader: 'Bearer $token',
          'X-Upload-Content-Type': contentType,
          'X-Upload-Content-Length': length,
        }),
      ),
    );

    final String? uploadUrl = init.headers.value(HttpHeaders.locationHeader);
    if (uploadUrl == null || uploadUrl.isEmpty) {
      throw GoogleDriveApiException(null, 'resumable upload 未返回 Location');
    }

    try {
      final Response<dynamic> uploaded = await dio.put(
        uploadUrl,
        data: Stream<List<int>>.fromIterable(<List<int>>[bytes]),
        cancelToken: cancelToken,
        options: Options(
          headers: {
            HttpHeaders.contentTypeHeader: contentType,
            HttpHeaders.contentLengthHeader: length,
          },
        ),
      );
      return _extractUploadedFileId(uploaded);
    } on DioException catch (e) {
      throw _toApiException(e);
    }
  }

  /// multipart/related 单请求上传：第一段 JSON metadata，第二段文件字节。
  Future<String> _uploadBytesMultipart({
    required List<int> bytes,
    required String name,
    required String folderId,
    required String contentType,
    CancelToken? cancelToken,
  }) async {
    final String boundary = 'jhentai-${DateTime.now().microsecondsSinceEpoch}-${_multipartBoundarySeed++}';
    final List<int> head = utf8.encode(
      '--$boundary\r\n'
      'Content-Type: application/json; charset=UTF-8\r\n\r\n'
      '${jsonEncode({
            'name': name,
            'parents': [folderId],
            'mimeType': contentType
          })}\r\n'
      '--$boundary\r\n'
      'Content-Type: $contentType\r\n\r\n',
    );
    final List<int> tail = utf8.encode('\r\n--$boundary--\r\n');
    final Uint8List body = Uint8List(head.length + bytes.length + tail.length)
      ..setRange(0, head.length, head)
      ..setRange(head.length, head.length + bytes.length, bytes)
      ..setRange(head.length + bytes.length, head.length + bytes.length + tail.length, tail);

    final Response<dynamic> uploaded = await _send(
      (String token) => dio.post(
        _driveUploadEndpoint,
        queryParameters: {'uploadType': 'multipart', 'fields': 'id,name,size', 'supportsAllDrives': 'true'},
        cancelToken: cancelToken,
        data: body,
        options: Options(headers: {
          HttpHeaders.authorizationHeader: 'Bearer $token',
          HttpHeaders.contentTypeHeader: 'multipart/related; boundary=$boundary',
          HttpHeaders.contentLengthHeader: body.length,
        }),
      ),
    );
    return _extractUploadedFileId(uploaded);
  }

  /// 以 resumable upload 方式把 [file] 作为 [name] 上传到 [folderId]，返回 Drive 文件 id。
  Future<String> uploadFile({
    required File file,
    required String name,
    required String folderId,
    String? mimeType,
  }) async {
    final int length = await file.length();
    final String contentType = mimeType ?? mimeTypeForFileName(name);

    final Response<dynamic> init = await _send(
      (String token) => dio.post(
        _driveUploadEndpoint,
        queryParameters: {'uploadType': 'resumable', 'fields': 'id,name,size', 'supportsAllDrives': 'true'},
        data: {
          'name': name,
          'parents': [folderId],
          'mimeType': contentType,
        },
        options: Options(headers: {
          HttpHeaders.authorizationHeader: 'Bearer $token',
          'X-Upload-Content-Type': contentType,
          'X-Upload-Content-Length': length,
        }),
      ),
    );

    final String? uploadUrl = init.headers.value(HttpHeaders.locationHeader);
    if (uploadUrl == null || uploadUrl.isEmpty) {
      throw GoogleDriveApiException(null, 'resumable upload 未返回 Location');
    }

    final Response<dynamic> uploaded = await dio.put(
      uploadUrl,
      data: file.openRead(),
      options: Options(
        headers: {
          HttpHeaders.contentTypeHeader: contentType,
          HttpHeaders.contentLengthHeader: length,
        },
      ),
    );
    return _extractUploadedFileId(uploaded);
  }

  String _extractUploadedFileId(Response<dynamic> uploaded) {
    final dynamic uploadData = uploaded.data;
    if (uploadData is Map && uploadData['id'] is String) {
      return uploadData['id'] as String;
    }
    throw GoogleDriveApiException(null, '上传完成后未返回文件 id: $uploadData');
  }

  /// 读取 Drive 文件字节（`alt=media`）。云端直存模式阅读/封面按需读取使用。
  Future<Uint8List> downloadBytes(String fileId, {CancelToken? cancelToken}) async {
    final Response<List<int>> response = await _send<List<int>>(
      (String token) => dio.get<List<int>>(
        '$_driveFilesEndpoint/${Uri.encodeComponent(fileId)}',
        queryParameters: {'alt': 'media', 'supportsAllDrives': 'true'},
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.bytes,
          headers: {HttpHeaders.authorizationHeader: 'Bearer $token'},
        ),
      ),
    );
    final List<int>? data = response.data;
    if (data == null) {
      throw GoogleDriveApiException(null, '读取 Drive 文件字节为空: $fileId');
    }
    return data is Uint8List ? data : Uint8List.fromList(data);
  }

  /// 读取文件元数据，主要用于上传后校验。
  Future<Map<String, dynamic>> getFile(String fileId, {String fields = 'id,name,size,mimeType'}) async {
    final Response<dynamic> response = await _send(
      (String token) => dio.get(
        '$_driveFilesEndpoint/${Uri.encodeComponent(fileId)}',
        queryParameters: {'fields': fields, 'supportsAllDrives': 'true'},
        options: Options(headers: {HttpHeaders.authorizationHeader: 'Bearer $token'}),
      ),
    );
    final dynamic data = response.data;
    if (data is Map) {
      return Map<String, dynamic>.from(data);
    }
    throw GoogleDriveApiException(null, '读取文件元数据返回异常: $data');
  }

  /// 删除一个 Drive 文件（用于失败重传前清理残留等）。
  Future<void> deleteFile(String fileId) async {
    await _send(
      (String token) => dio.delete(
        '$_driveFilesEndpoint/${Uri.encodeComponent(fileId)}',
        queryParameters: {'supportsAllDrives': 'true'},
        options: Options(headers: {HttpHeaders.authorizationHeader: 'Bearer $token'}),
      ),
    );
  }

  Future<Response<T>> _send<T>(Future<Response<T>> Function(String token) send) async {
    String token;
    try {
      token = await tokenProvider(forceRefresh: false);
    } on GoogleDriveApiException {
      rethrow;
    } catch (e) {
      throw GoogleDriveApiException(null, '获取 Google access token 失败: $e');
    }

    try {
      return await send(token);
    } on DioException catch (e) {
      if (e.response?.statusCode == 401) {
        String refreshed;
        try {
          refreshed = await tokenProvider(forceRefresh: true);
        } on GoogleDriveApiException {
          rethrow;
        } catch (refreshError) {
          throw GoogleDriveApiException(401, 'Google 授权已失效，请重新登录: $refreshError');
        }
        try {
          return await send(refreshed);
        } on DioException catch (retryError) {
          throw _toApiException(retryError);
        }
      }
      throw _toApiException(e);
    }
  }

  GoogleDriveApiException _toApiException(DioException e) {
    final int? status = e.response?.statusCode;
    final dynamic data = e.response?.data;
    String detail = e.message ?? e.toString();
    if (data is Map && data['error'] is Map) {
      final dynamic error = data['error'];
      if (error['message'] is String) {
        detail = error['message'] as String;
      }
    } else if (data is String && data.isNotEmpty) {
      detail = data.length > 300 ? data.substring(0, 300) : data;
    }
    return GoogleDriveApiException(status, detail);
  }
}
