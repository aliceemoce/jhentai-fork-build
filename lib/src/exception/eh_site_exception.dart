class EHSiteException implements Exception {
  EHSiteExceptionType type;
  String message;
  String? referLink;
  bool shouldPauseAllDownloadTasks;
  String? exitNode;
  int? exitPort;
  String? exitIp;

  EHSiteException({
    required this.type,
    required this.message,
    this.referLink,
    this.shouldPauseAllDownloadTasks = true,
    this.exitNode,
    this.exitPort,
    this.exitIp,
  });

  @override
  String toString() {
    return message;
  }
}

enum EHSiteExceptionType {
  cloudflare,
  blankBody,
  banned,
  exceedLimit,
  galleryDeleted,
  internalError,
  ehServerError,
}
