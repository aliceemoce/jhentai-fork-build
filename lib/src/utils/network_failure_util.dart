import 'dart:io';

import 'package:dio/dio.dart';

/// 是否是**传输层**失败：连接没建起来、TLS 握手被中断、收发超时、证书失败。
///
/// 这类失败和「这张图的地址失效」没有关系：同一个地址下一秒就可能成功。
/// 之前 `_downloadImageTask` / `_parseImageUrlTask` 把任何 [DioException] 都当成
/// 解析失败，既消耗 `_maxImageReParseTimes` 的配额，耗尽后还会把图片标记成
/// `downloadFailed`（要手动点恢复才救得回来）。
///
/// 实测一轮 114 次失败里，带「解封时间」的真封禁只有 13 次，其余 101 次是
/// `HandshakeException: Connection terminated during handshake`（60 次）和
/// 连接/接收超时（41 次）——它们全被算进了重解析次数。
bool isTransportFailure(DioException e) {
  switch (e.type) {
    case DioExceptionType.connectionTimeout:
    case DioExceptionType.sendTimeout:
    case DioExceptionType.receiveTimeout:
    case DioExceptionType.connectionError:
    case DioExceptionType.badCertificate:
      return true;
    case DioExceptionType.badResponse:
    case DioExceptionType.cancel:
    case DioExceptionType.unknown:
      break;
  }

  // Dio 把底层 socket 异常包在 `error` 里；握手被打断时 type 常是 unknown。
  final Object? error = e.error;
  return error is HandshakeException || error is SocketException;
}
