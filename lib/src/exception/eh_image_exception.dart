class EHImageException implements Exception {
  EHImageExceptionType type;
  String message;
  EHImageExceptionAfterOperation operation;

  EHImageException({
    required this.type,
    required this.message,
    required this.operation,
  });

  @override
  String toString() {
    return 'EHImageException(type: $type, message: $message, operation: $operation)';
  }
}

enum EHImageExceptionType {
  blankImage,
  peakHours,
  oldGallery,
  exceedLimit,
  invalidToken,
  serverError,
}

enum EHImageExceptionAfterOperation {
  reParse,
  pause,
  pauseAll,

  /// 这张图被 EH 按出口 IP 限流（"This IP address has been temporarily banned..."）。
  ///
  /// 不是这张图坏了，是当前节点没有额度了 —— 该做的是换下一个节点再重试，
  /// 而不是把整个画廊暂停。以前这种响应会落到 [imageData2Exception] 的兜底
  /// 分支变成 [pause]，21 个节点一个都没用上。
  switchNode,
}
