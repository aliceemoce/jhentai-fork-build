import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/service/gallery_download/download_path_resolver.dart';
import 'package:jhentai/src/service/gallery_download_service.dart';
import 'package:jhentai/src/service/google_drive_api.dart';
import 'package:jhentai/src/service/google_drive_upload_service.dart';
import 'package:jhentai/src/setting/google_drive_setting.dart';
import 'package:jhentai/src/utils/google_drive_cloud_path.dart';

class _FakeDriveAdapter implements HttpClientAdapter {
  final List<RequestOptions> requests = <RequestOptions>[];
  final List<List<int>> uploadedBodies = <List<int>>[];

  /// 全局搜索时返回的已有文件夹：name -> id
  final Map<String, String> existingFolders = <String, String>{};

  /// 按 parentId 组织的文件夹树：parentId -> (name -> id)
  final Map<String, Map<String, String>> folderTree = <String, Map<String, String>>{};

  /// 若 true，带 `Bearer expired` 的请求返回 401。
  bool rejectExpiredToken = false;

  /// 非空时所有请求返回该错误状态码。
  int? failStatus;

  int _folderCreateCount = 0;

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    requests.add(options);
    if (requestStream != null) {
      final List<int> bytes = <int>[];
      await for (final Uint8List chunk in requestStream) {
        bytes.addAll(chunk);
      }
      uploadedBodies.add(bytes);
    }

    if (rejectExpiredToken && options.headers[HttpHeaders.authorizationHeader] == 'Bearer expired') {
      return _json({'error': {'message': 'Invalid Credentials'}}, 401);
    }
    if (failStatus != null) {
      return _json({'error': {'message': 'permission denied for test'}}, failStatus!);
    }

    final String path = options.uri.path;
    if (options.method == 'GET' && path == '/drive/v3/files') {
      final String q = options.uri.queryParameters['q'] ?? '';
      final List<Map<String, String>> files = <Map<String, String>>[];
      final RegExpMatch? nameMatch = RegExp(r"name = '((?:\\.|[^'])*)'").firstMatch(q);
      if (nameMatch != null) {
        final String name = nameMatch.group(1)!.replaceAll(r"\'", "'").replaceAll(r'\\', '\\');
        final RegExpMatch? parentMatch = RegExp(r"'((?:\\.|[^'])*)' in parents").firstMatch(q);
        if (parentMatch != null) {
          final String parentId = parentMatch.group(1)!.replaceAll(r"\'", "'").replaceAll(r'\\', '\\');
          final String? id = folderTree[parentId]?[name] ?? (folderTree.isEmpty ? existingFolders[name] : null);
          if (id != null) {
            files.add({'id': id, 'name': name});
          }
        } else if (existingFolders.containsKey(name)) {
          files.add({'id': existingFolders[name]!, 'name': name});
        }
      }
      return _json({'files': files}, 200);
    }
    if (options.method == 'POST' && path == '/drive/v3/files') {
      _folderCreateCount++;
      final Map<String, dynamic> body = Map<String, dynamic>.from(options.data as Map);
      final String id = 'folder-$_folderCreateCount';
      final String name = body['name'] as String;
      existingFolders[name] = id;
      final List<dynamic>? parents = body['parents'] as List<dynamic>?;
      if (parents != null && parents.isNotEmpty) {
        folderTree.putIfAbsent(parents.first.toString(), () => <String, String>{})[name] = id;
      }
      return _json({'id': id, 'name': name}, 200);
    }
    if (options.method == 'POST' && path == '/upload/drive/v3/files') {
      final String? uploadType = options.queryParameters['uploadType'] as String?;
      if (uploadType == 'multipart') {
        return _json({'id': 'file-multipart-1', 'name': 'multipart.webp'}, 200);
      }
      expect(uploadType, 'resumable');
      return ResponseBody.fromString(
        '',
        200,
        headers: {
          'location': ['https://upload.example/session-1'],
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    }
    if (options.method == 'PUT' && options.uri.host == 'upload.example') {
      return _json({'id': 'file-1', 'name': '0.webp'}, 200);
    }
    if (options.method == 'GET' && path.startsWith('/drive/v3/files/')) {
      return _json({'id': path.split('/').last, 'name': '0.webp', 'size': '3'}, 200);
    }
    if (options.method == 'DELETE') {
      return ResponseBody.fromString('', 204);
    }
    return _json({'error': {'message': 'unexpected request ${options.method} ${options.uri}'}}, 500);
  }

  ResponseBody _json(Object data, int status) {
    return ResponseBody.fromString(
      jsonEncode(data),
      status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  group('GoogleDriveApi pure helpers', () {
    test('escapeQueryValue escapes backslash and single quote', () {
      expect(GoogleDriveApi.escapeQueryValue(r"a'b\c"), r"a\'b\\c");
    });

    test('folderQuery quotes escaped name and parent', () {
      final String q = GoogleDriveApi.folderQuery("it's", 'root');
      expect(q, contains(r"name = 'it\'s'"));
      expect(q, contains("'root' in parents"));
      expect(q, contains('application/vnd.google-apps.folder'));
      expect(GoogleDriveApi.globalFolderQuery("it's"), contains(r"name = 'it\'s'"));
      expect(GoogleDriveApi.globalFolderQuery("it's"), isNot(contains('in parents')));
    });

    test('GoogleDriveSetting normalizes target path and migrates legacy JHenTai', () {
      expect(GoogleDriveSetting.defaultFolderPath, 'H盘/aliceemoce/jhentai/download');
      expect(GoogleDriveSetting.normalizeFolderPath(r'H盘\aliceemoce\jhentai\download/'), 'H盘/aliceemoce/jhentai/download');
      expect(GoogleDriveSetting.normalizeFolderPath('   '), 'H盘/aliceemoce/jhentai/download');
      final GoogleDriveSetting legacy = GoogleDriveSetting()..applyBeanConfig('{"folderName":"JHenTai"}');
      expect(legacy.folderName.value, 'H盘/aliceemoce/jhentai/download');
      final GoogleDriveSetting custom = GoogleDriveSetting()..applyBeanConfig('{"folderName":"H盘\\\\aliceemoce/jhentai/download/"}');
      expect(custom.folderName.value, 'H盘/aliceemoce/jhentai/download');
    });

    test('galleryFolderName matches local download folder naming rule', () {
      expect(
        GoogleDriveUploadService.galleryFolderName(123, 'a/b:c*title?.'),
        '123 - a b c title',
      );
      final String longTitle = 'title_' * 30;
      final String expectedTitle = DownloadPathResolver.computeLegacySanitizedGalleryTitle(longTitle);
      expect(GoogleDriveUploadService.galleryFolderName(456, longTitle), '456 - $expectedTitle');
      expect(GoogleDriveUploadService.galleryFolderName(456, longTitle).length, lessThan(100));
    });

    test('sanitizeFolderName strips path separators/control chars and limits length', () {
      expect(GoogleDriveApi.sanitizeFolderName('12 - a/b\\c:d*e?f"g<h>i|j'), '12 - a_b_c_d_e_f_g_h_i_j');
      expect(GoogleDriveApi.sanitizeFolderName('   '), 'untitled');
      expect(GoogleDriveApi.sanitizeFolderName('x' * 300).length, 180);
    });

    test('mimeTypeForFileName maps image extensions', () {
      expect(GoogleDriveApi.mimeTypeForFileName('0.WEBP'), 'image/webp');
      expect(GoogleDriveApi.mimeTypeForFileName('1.jpg'), 'image/jpeg');
      expect(GoogleDriveApi.mimeTypeForFileName('2.bin'), 'application/octet-stream');
    });
  });

  group('GoogleDriveApi with fake transport', () {
    test('findOrCreateFolder searches then creates; second call reuses existing', () async {
      final _FakeDriveAdapter adapter = _FakeDriveAdapter();
      final Dio dio = Dio()..httpClientAdapter = adapter;
      final GoogleDriveApi api = GoogleDriveApi(dio: dio, tokenProvider: ({bool forceRefresh = false}) async => 'token');

      final String id1 = await api.findOrCreateFolder(name: 'JHenTai');
      expect(id1, 'folder-1');
      expect(adapter.requests[0].method, 'GET');
      expect(adapter.requests[0].queryParameters['supportsAllDrives'], 'true');
      expect(adapter.requests[0].queryParameters['includeItemsFromAllDrives'], 'true');
      expect(adapter.requests[0].headers[HttpHeaders.authorizationHeader], 'Bearer token');
      expect(adapter.requests[1].method, 'POST');
      expect(adapter.requests[1].queryParameters['supportsAllDrives'], 'true');
      expect(adapter.requests[1].data, {'name': 'JHenTai', 'mimeType': 'application/vnd.google-apps.folder', 'parents': ['root']});

      final String id2 = await api.findOrCreateFolder(name: 'JHenTai');
      expect(id2, 'folder-1');
      expect(adapter.requests.length, 3); // GET search + POST create + GET search
    });

    test('resolveFolderPath finds existing shared-drive target path level by level', () async {
      final _FakeDriveAdapter adapter = _FakeDriveAdapter()
        ..existingFolders['H盘'] = 'h-drive-folder'
        ..folderTree['h-drive-folder'] = <String, String>{'aliceemoce': 'alice-folder'}
        ..folderTree['alice-folder'] = <String, String>{'jhentai': 'jhentai-folder'}
        ..folderTree['jhentai-folder'] = <String, String>{'download': 'download-folder'};
      final Dio dio = Dio()..httpClientAdapter = adapter;
      final GoogleDriveApi api = GoogleDriveApi(dio: dio, tokenProvider: ({bool forceRefresh = false}) async => 'token');

      final String id = await api.resolveFolderPath('H盘/aliceemoce/jhentai/download', createIfMissing: false);
      expect(id, 'download-folder');
      expect(adapter.requests.every((RequestOptions r) => r.method == 'GET'), isTrue);
      expect(adapter.requests.length, 4);
      expect(adapter.requests.first.queryParameters['corpora'], 'allDrives');
      expect(adapter.requests.first.queryParameters['supportsAllDrives'], 'true');
      expect(adapter.requests[1].queryParameters['q'], contains("'h-drive-folder' in parents"));
    });

    test('resolveFolderPath throws when target missing and createIfMissing is false', () async {
      final _FakeDriveAdapter adapter = _FakeDriveAdapter();
      final Dio dio = Dio()..httpClientAdapter = adapter;
      final GoogleDriveApi api = GoogleDriveApi(dio: dio, tokenProvider: ({bool forceRefresh = false}) async => 'token');
      await expectLater(
        api.resolveFolderPath('H盘/missing', createIfMissing: false),
        throwsA(isA<GoogleDriveApiException>().having((GoogleDriveApiException e) => e.message, 'message', contains('H盘'))),
      );
      expect(adapter.requests.where((RequestOptions r) => r.method == 'POST'), isEmpty);
    });

    test('uploadFile performs resumable upload and returns file id', () async {
      final _FakeDriveAdapter adapter = _FakeDriveAdapter();
      final Dio dio = Dio()..httpClientAdapter = adapter;
      final GoogleDriveApi api = GoogleDriveApi(dio: dio, tokenProvider: ({bool forceRefresh = false}) async => 'token');

      final Directory tempDir = await Directory.systemTemp.createTemp('drive_upload_test_');
      final File file = File('${tempDir.path}/0.webp');
      await file.writeAsBytes(<int>[1, 2, 3]);
      try {
        final String id = await api.uploadFile(file: file, name: '0.webp', folderId: 'folder-1');
        expect(id, 'file-1');
        expect(adapter.requests.length, 2);
        final RequestOptions init = adapter.requests[0];
        expect(init.method, 'POST');
        expect(init.queryParameters['supportsAllDrives'], 'true');
        expect(init.data, {'name': '0.webp', 'parents': ['folder-1'], 'mimeType': 'image/webp'});
        expect(init.headers['X-Upload-Content-Type'], 'image/webp');
        expect(init.headers['X-Upload-Content-Length'], 3);
        final RequestOptions put = adapter.requests[1];
        expect(put.method, 'PUT');
        expect(put.uri.toString(), 'https://upload.example/session-1');
        expect(put.headers[HttpHeaders.contentTypeHeader], 'image/webp');
        expect(put.headers[HttpHeaders.contentLengthHeader], 3);
        expect(adapter.uploadedBodies[1], <int>[1, 2, 3]);
      } finally {
        await tempDir.delete(recursive: true);
      }
    });

    test('uploadBytes uses single multipart request for small images', () async {
      final _FakeDriveAdapter adapter = _FakeDriveAdapter();
      final Dio dio = Dio()..httpClientAdapter = adapter;
      final GoogleDriveApi api = GoogleDriveApi(dio: dio, tokenProvider: ({bool forceRefresh = false}) async => 'token');

      final String id = await api.uploadBytes(bytes: <int>[4, 5, 6], name: '1.jpg', folderId: 'folder-9');
      expect(id, 'file-multipart-1');
      expect(adapter.requests.length, 1);
      final RequestOptions req = adapter.requests.single;
      expect(req.method, 'POST');
      expect(req.queryParameters['uploadType'], 'multipart');
      expect(req.queryParameters['supportsAllDrives'], 'true');
      expect(req.headers[HttpHeaders.authorizationHeader], 'Bearer token');
      final String contentTypeHeader = req.headers[HttpHeaders.contentTypeHeader] as String;
      expect(contentTypeHeader, startsWith('multipart/related; boundary='));
      final String boundary = contentTypeHeader.split('boundary=').last;
      final List<int> body = adapter.uploadedBodies.single;
      final String text = latin1.decode(body);
      expect(text, contains('Content-Type: application/json; charset=UTF-8'));
      expect(text, contains('"name":"1.jpg"'));
      expect(text, contains('"parents":["folder-9"]'));
      expect(text, contains('"mimeType":"image/jpeg"'));
      expect(text, contains('Content-Type: image/jpeg'));
      final String closing = '\r\n--$boundary--\r\n';
      expect(text, endsWith(closing));
      expect(body.sublist(body.length - closing.length - 3, body.length - closing.length), <int>[4, 5, 6]);
    });

    test('uploadBytes falls back to resumable above 5MB', () async {
      final _FakeDriveAdapter adapter = _FakeDriveAdapter();
      final Dio dio = Dio()..httpClientAdapter = adapter;
      final GoogleDriveApi api = GoogleDriveApi(dio: dio, tokenProvider: ({bool forceRefresh = false}) async => 'token');

      final Uint8List big = Uint8List(5 * 1024 * 1024 + 1);
      final String id = await api.uploadBytes(bytes: big, name: 'big.png', folderId: 'folder-9');
      expect(id, 'file-1');
      expect(adapter.requests.length, 2);
      final RequestOptions init = adapter.requests[0];
      expect(init.queryParameters['uploadType'], 'resumable');
      expect(init.headers['X-Upload-Content-Length'], big.length);
      expect(init.headers['X-Upload-Content-Type'], 'image/png');
      expect(adapter.requests[1].headers[HttpHeaders.contentLengthHeader], big.length);
      expect(adapter.uploadedBodies.last.length, big.length);
    });

    test('401 triggers forced token refresh and retries once', () async {
      final _FakeDriveAdapter adapter = _FakeDriveAdapter()..rejectExpiredToken = true;
      final Dio dio = Dio()..httpClientAdapter = adapter;
      final List<bool> refreshFlags = <bool>[];
      final GoogleDriveApi api = GoogleDriveApi(
        dio: dio,
        tokenProvider: ({bool forceRefresh = false}) async {
          refreshFlags.add(forceRefresh);
          return forceRefresh ? 'fresh' : 'expired';
        },
      );

      final Map<String, dynamic> file = await api.getFile('abc');
      expect(file['id'], 'abc');
      expect(refreshFlags, <bool>[false, true]);
      expect(adapter.requests.length, 2);
      expect(adapter.requests[1].headers[HttpHeaders.authorizationHeader], 'Bearer fresh');
    });

    test('non-401 errors surface status code and Google error message', () async {
      final _FakeDriveAdapter adapter = _FakeDriveAdapter()..failStatus = 403;
      final Dio dio = Dio()..httpClientAdapter = adapter;
      final GoogleDriveApi api = GoogleDriveApi(dio: dio, tokenProvider: ({bool forceRefresh = false}) async => 'token');
      await expectLater(
        api.getFile('x'),
        throwsA(
          isA<GoogleDriveApiException>()
              .having((GoogleDriveApiException e) => e.statusCode, 'statusCode', 403)
              .having((GoogleDriveApiException e) => e.message, 'message', contains('permission denied')),
        ),
      );
    });
  });

  group('GoogleGalleryUploadState json', () {
    test('round-trips all fields', () {
      final GoogleGalleryUploadState state = GoogleGalleryUploadState(
        gid: 123,
        status: GoogleGalleryUploadState.statusUploading,
        totalFiles: 10,
        uploadedFiles: 4,
        rootFolderId: 'root-1',
        remoteFolderId: 'gallery-1',
        uploadedFileNames: <String>['0.webp', '1.jpg'],
        directCloud: true,
        fileIds: <String, String>{'0.webp': 'drive-0', '1.jpg': 'drive-1'},
        galleryFolderName: '123 - title',
        error: null,
        updatedAt: '2026-12-17T00:00:00.000',
      );

      final GoogleGalleryUploadState restored = GoogleGalleryUploadState.fromJson(state.toJson());
      expect(restored.gid, 123);
      expect(restored.status, GoogleGalleryUploadState.statusUploading);
      expect(restored.totalFiles, 10);
      expect(restored.uploadedFiles, 4);
      expect(restored.rootFolderId, 'root-1');
      expect(restored.remoteFolderId, 'gallery-1');
      expect(restored.uploadedFileNames, <String>['0.webp', '1.jpg']);
      expect(restored.directCloud, isTrue);
      expect(restored.fileIds, <String, String>{'0.webp': 'drive-0', '1.jpg': 'drive-1'});
      expect(restored.galleryFolderName, '123 - title');
      expect(restored.updatedAt, '2026-12-17T00:00:00.000');
    });

    test('defaults when fields missing', () {
      final GoogleGalleryUploadState restored = GoogleGalleryUploadState.fromJson(<String, dynamic>{'gid': 7});
      expect(restored.status, GoogleGalleryUploadState.statusPending);
      expect(restored.uploadedFileNames, isEmpty);
      expect(restored.directCloud, isFalse);
      expect(restored.fileIds, isEmpty);
    });
  });

  group('mounted drive resolver', () {
    test('resolves legacy gdrive record to mounted gallery folder', () {
      googleDriveUploadService.states[123] = GoogleGalleryUploadState(
        gid: 123,
        directCloud: true,
        galleryFolderName: '123 - title',
        fileIds: <String, String>{'0.webp': 'file-1'},
      );

      final String? resolved =
          googleDriveUploadService.resolveMountedPathForCloudPath('gdrive:file-1/0.webp');

      expect(resolved, isNotNull);
      expect(resolved, contains('123 - title'));
      expect(resolved, contains('0.webp'));
    });

    test('returns null when legacy record has no mounted folder mapping', () {
      expect(
        googleDriveUploadService.resolveMountedPathForCloudPath('gdrive:missing/0.webp'),
        isNull,
      );
    });

    test('derives mounted folder from downloaded gallery title in pure memory (no mount probe)', () {
      const int gid = 456001;
      const String title = 'A/B:C*title?.';
      final String previousMountRoot = googleDriveSetting.mountRootPath.value;
      googleDriveSetting.mountRootPath.value = r'Z:\__no_such_jhentai_mount__';
      googleDriveUploadService.states[gid] = GoogleGalleryUploadState(
        gid: gid,
        directCloud: true,
        fileIds: <String, String>{'0.webp': 'file-456001'},
      );
      galleryDownloadService.galleries.add(const GalleryDownloadedData(
        gid: gid,
        token: 'tok',
        title: title,
        category: 'Doujinshi',
        pageCount: 1,
        galleryUrl: 'https://e-hentai.org/g/456001/tok/',
        publishTime: '',
        downloadStatusIndex: 4,
        insertTime: '',
        downloadOriginalImage: false,
        priority: 0,
        sortOrder: 0,
        groupName: '默认',
        tags: '',
      ));
      try {
        final Stopwatch watch = Stopwatch()..start();
        final String? resolved =
            googleDriveUploadService.resolveMountedPathForCloudPath('gdrive:file-456001/0.webp', gid: gid);
        watch.stop();

        expect(resolved, isNotNull);
        expect(resolved, contains('456001 - A B C title'));
        expect(resolved!.endsWith('0.webp'), isTrue);
        expect(
          googleDriveUploadService.states[gid]!.galleryFolderName,
          GoogleDriveUploadService.galleryFolderName(gid, title),
        );
        /// 纯内存路径：挂载盘不存在也不该有磁盘探测耗时。
        expect(watch.elapsedMilliseconds, lessThan(500));
      } finally {
        googleDriveUploadService.states.remove(gid);
        galleryDownloadService.galleries.removeWhere((GalleryDownloadedData g) => g.gid == gid);
        googleDriveSetting.mountRootPath.value = previousMountRoot;
      }
    });
    test('maps legacy download relative path to same relative path under mounted drive (pure memory)', () {
      final String previousMountRoot = googleDriveSetting.mountRootPath.value;
      googleDriveSetting.mountRootPath.value = r'Z:\__no_such_jhentai_mount__';
      try {
        final Stopwatch watch = Stopwatch()..start();
        final String? resolved = googleDriveUploadService.resolveMountedPathForLegacyLocalPath(
          r'download\3900656 - title\0.jpg',
        );
        watch.stop();

        expect(resolved, isNotNull);
        expect(resolved, contains('3900656 - title'));
        expect(resolved!.endsWith('0.jpg'), isTrue);
        expect(resolved, contains('H盘'));
        /// 纯内存映射：挂载盘不存在也不该做任何磁盘探测。
        expect(watch.elapsedMilliseconds, lessThan(200));
      } finally {
        googleDriveSetting.mountRootPath.value = previousMountRoot;
      }
    });

    test('maps absolute path under download root and accepts forward slashes', () {
      final String? resolved = googleDriveUploadService.resolveMountedPathForLegacyLocalPath(
        r'D:\JHData\download\3900656 - title\12.webp',
        downloadRootPath: r'D:\JHData\download',
      );
      expect(resolved, isNotNull);
      expect(resolved, contains('3900656 - title'));
      expect(resolved!.endsWith('12.webp'), isTrue);

      final String? slashResolved = googleDriveUploadService.resolveMountedPathForLegacyLocalPath(
        'download/3900656 - title/3.png',
      );
      expect(slashResolved, isNotNull);
      expect(slashResolved!.endsWith('3.png'), isTrue);
    });

    test('legacy mapping rejects non-download paths and traversal', () {
      expect(googleDriveUploadService.resolveMountedPathForLegacyLocalPath(null), isNull);
      expect(googleDriveUploadService.resolveMountedPathForLegacyLocalPath(''), isNull);
      expect(googleDriveUploadService.resolveMountedPathForLegacyLocalPath('gdrive:file-1/0.webp'), isNull);
      expect(googleDriveUploadService.resolveMountedPathForLegacyLocalPath(r'download\3900656\0.jpg'), isNotNull);
      expect(googleDriveUploadService.resolveMountedPathForLegacyLocalPath(r'download\..\secret.txt'), isNull);
      expect(
        googleDriveUploadService.resolveMountedPathForLegacyLocalPath(
          r'D:\OtherFolder\3900656\0.jpg',
          downloadRootPath: r'D:\JHData\download',
        ),
        isNull,
      );
      expect(
        googleDriveUploadService.resolveMountedPathForLegacyLocalPath(
          r'C:\local_gallery\a\0.jpg',
          downloadRootPath: r'D:\JHData\download',
        ),
        isNull,
      );
      expect(googleDriveUploadService.resolveMountedPathForLegacyLocalPath('download\\'), isNull);
    });

    test('recognizes absolute mounted drive path (G:\\...) without touching filesystem', () {
      final String previousMountRoot = googleDriveSetting.mountRootPath.value;
      googleDriveSetting.mountRootPath.value = r'Z:\';
      try {
        final Stopwatch watch = Stopwatch()..start();
        final String? mounted = googleDriveUploadService.resolveMountedDriveAbsolutePath(
          'Z:/H盘/aliceemoce/jhentai/download/4437778 - sira 02 [AI Generated]/0.webp',
        );
        final String? mapped =
            googleDriveUploadService.resolveMountedPathForLegacyLocalPath(
          'Z:/H盘/aliceemoce/jhentai/download/4437778 - sira 02 [AI Generated]/0.webp',
        );
        watch.stop();

        expect(mounted, isNotNull);
        expect(mounted, contains('4437778 - sira 02'));
        expect(mounted!.endsWith('0.webp'), isTrue);
        expect(mapped, mounted);
        /// 纯内存识别：不存在的挂载盘也不做磁盘探测。
        expect(watch.elapsedMilliseconds, lessThan(200));
        expect(googleDriveUploadService.resolveMountedDriveAbsolutePath(r'C:\local\0.webp'), isNull);
        expect(googleDriveUploadService.resolveMountedDriveAbsolutePath('download\\a\\0.webp'), isNull);
        expect(googleDriveUploadService.resolveMountedDriveAbsolutePath(null), isNull);
      } finally {
        googleDriveSetting.mountRootPath.value = previousMountRoot;
      }
    });
  });

  group('google drive cloud path', () {
    test('encodes and decodes file id and file name', () {
      final String encoded = encodeGoogleDriveCloudPath('file_abc-123', '12.webp');
      expect(encoded, 'gdrive:file_abc-123/12.webp');
      expect(isGoogleDriveCloudPath(encoded), isTrue);
      expect(decodeGoogleDriveCloudPath(encoded), (fileId: 'file_abc-123', fileName: '12.webp'));
    });

    test('rejects normal local paths and handles file id without file name', () {
      expect(isGoogleDriveCloudPath('4171623 - title/0.webp'), isFalse);
      expect(decodeGoogleDriveCloudPath('4171623 - title/0.webp'), isNull);
      expect(decodeGoogleDriveCloudPath('gdrive:onlyid'), (fileId: 'onlyid', fileName: ''));
    });
  });
}