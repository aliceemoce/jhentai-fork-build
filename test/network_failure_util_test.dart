import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/utils/network_failure_util.dart';

void main() {
  final RequestOptions options = RequestOptions(path: 'https://e-hentai.org/fullimg/4023623/3/1m7xm4faor8/3.jpg');

  group('传输层失败判定', () {
    test('连接超时属于传输层失败', () {
      expect(
        isTransportFailure(DioException(requestOptions: options, type: DioExceptionType.connectionTimeout)),
        isTrue,
      );
    });

    test('接收超时属于传输层失败', () {
      expect(
        isTransportFailure(DioException(requestOptions: options, type: DioExceptionType.receiveTimeout)),
        isTrue,
      );
    });

    test('连接错误属于传输层失败', () {
      expect(
        isTransportFailure(DioException(requestOptions: options, type: DioExceptionType.connectionError)),
        isTrue,
      );
    });

    test('HandshakeException 属于传输层失败（日志里那 60 条就是这个）', () {
      expect(
        isTransportFailure(DioException(
          requestOptions: options,
          type: DioExceptionType.unknown,
          error: const HandshakeException('Connection terminated during handshake'),
        )),
        isTrue,
      );
    });

    test('SocketException 属于传输层失败', () {
      expect(
        isTransportFailure(DioException(
          requestOptions: options,
          type: DioExceptionType.unknown,
          error: const SocketException('Connection reset by peer'),
        )),
        isTrue,
      );
    });

    test('403 之类的响应不是传输层失败，仍走重新解析', () {
      expect(
        isTransportFailure(DioException(
          requestOptions: options,
          type: DioExceptionType.badResponse,
          response: Response<void>(requestOptions: options, statusCode: 403),
        )),
        isFalse,
      );
    });

    test('主动取消不是传输层失败', () {
      expect(
        isTransportFailure(DioException(requestOptions: options, type: DioExceptionType.cancel)),
        isFalse,
      );
    });

    test('普通解析错误不是传输层失败', () {
      expect(
        isTransportFailure(DioException(
          requestOptions: options,
          type: DioExceptionType.unknown,
          error: const FormatException('unexpected html'),
        )),
        isFalse,
      );
    });
  });
}
