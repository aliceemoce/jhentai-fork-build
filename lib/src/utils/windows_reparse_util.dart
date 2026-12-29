import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

/// 读取 Windows NTFS 重解析点（符号链接 / 目录联接）目标路径。
///
/// 为什么不用 `dart:io` 的 `Link(path).targetSync()`：它在 Windows 上会同步跟随
/// 重解析点去解析目标卷（内部 `GetFinalPathNameByHandle` 一类调用），当符号链接指向
/// 离线的 SMB 共享（例如 `\\192.0.2.12\F$\...`）时，会在主 isolate 上同步阻塞
/// 10–50 秒，整个 Flutter 窗口“未响应”（右上角红叉），并且把在途的 Google Drive
/// 上传连接一起拖断（WSAECONNABORTED 10053）。
///
/// 这里改用 `CreateFileW`（`FILE_FLAG_OPEN_REPARSE_POINT`，只打开链接本身、不跟随）
/// + `DeviceIoControl(FSCTL_GET_REPARSE_POINT)` 只读重解析点元数据，不会去解析目标卷。
///
/// 注意：实测在 Windows 上**打开指向离线 SMB 的符号链接本身**仍会偶发阻塞约 11 秒
/// （SMB 重定向器重试周期，即使 `\\?\` 前缀 + `FILE_FLAG_OPEN_REPARSE_POINT` 也一样），
/// 所以调用方必须把它放到独立 isolate 并加超时（见 `gallery_download_service.dart` 的
/// `_readLinkTargetOffMainThread`），绝不能在 UI isolate 上直接调用。
String? readWindowsReparseTarget(String path) {
  if (!Platform.isWindows) {
    return null;
  }
  Pointer<Utf16> pathPtr = nullptr;
  Pointer<Uint8> buffer = nullptr;
  Pointer<Uint32> returned = nullptr;
  int handle = _kInvalidHandleValue;
  try {
    _ensureBindings();
    pathPtr = path.toNativeUtf16();
    handle = _createFileW!(
      pathPtr,
      0, // desiredAccess：只读取元数据，不需要读写权限
      _kFileShareAll,
      nullptr,
      _kOpenExisting,
      _kFileFlagBackupSemantics | _kFileFlagOpenReparsePoint,
      0,
    );
    if (handle == _kInvalidHandleValue || handle == 0) {
      return null;
    }
    buffer = calloc<Uint8>(_kMaxReparseBufferSize);
    returned = calloc<Uint32>();
    final int ok = _deviceIoControl!(
      handle,
      _kFsctlGetReparsePoint,
      nullptr,
      0,
      buffer.cast<Void>(),
      _kMaxReparseBufferSize,
      returned,
      0,
    );
    if (ok == 0) {
      return null;
    }
    final int length = returned.value;
    if (length <= 0 || length > _kMaxReparseBufferSize) {
      return null;
    }
    return parseWindowsReparseTarget(buffer.asTypedList(length));
  } catch (_) {
    return null;
  } finally {
    if (handle != _kInvalidHandleValue && handle != 0) {
      try {
        _closeHandle!(handle);
      } catch (_) {}
    }
    if (returned != nullptr) {
      calloc.free(returned);
    }
    if (buffer != nullptr) {
      calloc.free(buffer);
    }
    if (pathPtr != nullptr) {
      malloc.free(pathPtr);
    }
  }
}

/// 解析 `FSCTL_GET_REPARSE_POINT` 返回的 `REPARSE_DATA_BUFFER` 字节，返回目标路径。
///
/// 只认符号链接（`IO_REPARSE_TAG_SYMLINK` 0xA000000C）与目录联接
/// （`IO_REPARSE_TAG_MOUNT_POINT` 0xA0000003），其它重解析点返回 null。
/// 优先取 PrintName（人能看懂的路径），为空时回退 SubstituteName；
/// 随后把 `\??\UNC\host\share` 规范化为 `\\host\share`、`\??\C:\...` 规范化为 `C:\...`。
String? parseWindowsReparseTarget(Uint8List bytes) {
  if (bytes.length < 8) {
    return null;
  }
  final ByteData data = ByteData.sublistView(bytes);
  final int tag = data.getUint32(0, Endian.little);
  final int nameBase;
  if (tag == _kTagSymlink) {
    // tag(4) + tagLength(2) + reserved(2) + SubstituteNameOffset(2) + Length(2)
    // + PrintNameOffset(2) + Length(2) + Flags(4) = 20
    nameBase = 20;
  } else if (tag == _kTagMountPoint) {
    // tag(4) + tagLength(2) + reserved(2) + names(8) = 16
    nameBase = 16;
  } else {
    return null;
  }
  if (bytes.length < nameBase) {
    return null;
  }
  final int subNameOffset = data.getUint16(8, Endian.little);
  final int subNameLength = data.getUint16(10, Endian.little);
  final int printNameOffset = data.getUint16(12, Endian.little);
  final int printNameLength = data.getUint16(14, Endian.little);

  String readName(int offset, int length) {
    final int start = nameBase + offset;
    final int end = start + length;
    if (length <= 0 || start < nameBase || end > bytes.length) {
      return '';
    }
    final StringBuffer buffer = StringBuffer();
    for (int i = start; i + 1 < end; i += 2) {
      buffer.writeCharCode(bytes[i] | (bytes[i + 1] << 8));
    }
    return buffer.toString().replaceAll('\u0000', '');
  }

  final String printName = readName(printNameOffset, printNameLength);
  final String substituteName = readName(subNameOffset, subNameLength);
  final String raw = printName.isNotEmpty ? printName : substituteName;
  if (raw.isEmpty) {
    return null;
  }
  return normalizeWindowsReparseTarget(raw);
}

/// 把 NTFS 重解析点里的原始路径规范化为可直接展示/比较的路径。
String normalizeWindowsReparseTarget(String raw) {
  String target = raw.replaceAll('\u0000', '').trim();
  if (target.isEmpty) {
    return target;
  }
  const String ntPrefix = r'\??\';
  const String dosPrefix = r'\\?\';
  if (target.startsWith('${ntPrefix}UNC\\') || target.toUpperCase().startsWith(r'\??\UNC\')) {
    target = '\\\\${target.substring(8)}';
  } else if (target.startsWith(ntPrefix)) {
    target = target.substring(4);
  } else if (target.toUpperCase().startsWith(r'\\?\UNC\')) {
    target = '\\\\${target.substring(8)}';
  } else if (target.startsWith(dosPrefix)) {
    target = target.substring(4);
  }
  // 统一斜杠方向，便于 `_extractUncHost` 等上层解析。
  target = target.replaceAll('/', r'\');
  return target;
}

const int _kInvalidHandleValue = -1;
const int _kFileShareAll = 0x1 | 0x2 | 0x4;
const int _kOpenExisting = 3;
const int _kFileFlagBackupSemantics = 0x02000000;
const int _kFileFlagOpenReparsePoint = 0x00200000;
const int _kFsctlGetReparsePoint = 0x000900A8;
const int _kMaxReparseBufferSize = 16 * 1024;
const int _kTagMountPoint = 0xA0000003;
const int _kTagSymlink = 0xA000000C;

typedef _CreateFileWNative = IntPtr Function(
  Pointer<Utf16>,
  Uint32,
  Uint32,
  Pointer<Void>,
  Uint32,
  Uint32,
  IntPtr,
);
typedef _CreateFileWDart = int Function(
  Pointer<Utf16>,
  int,
  int,
  Pointer<Void>,
  int,
  int,
  int,
);
typedef _DeviceIoControlNative = Int32 Function(
  IntPtr,
  Uint32,
  Pointer<Void>,
  Uint32,
  Pointer<Void>,
  Uint32,
  Pointer<Uint32>,
  IntPtr,
);
typedef _DeviceIoControlDart = int Function(
  int,
  int,
  Pointer<Void>,
  int,
  Pointer<Void>,
  int,
  Pointer<Uint32>,
  int,
);
typedef _CloseHandleNative = Int32 Function(IntPtr);
typedef _CloseHandleDart = int Function(int);

bool _bindingsReady = false;
_CreateFileWDart? _createFileW;
_DeviceIoControlDart? _deviceIoControl;
_CloseHandleDart? _closeHandle;

void _ensureBindings() {
  if (_bindingsReady) {
    return;
  }
  _bindingsReady = true;
  final DynamicLibrary kernel32 = DynamicLibrary.open('kernel32.dll');
  _createFileW = kernel32.lookupFunction<_CreateFileWNative, _CreateFileWDart>('CreateFileW');
  _deviceIoControl =
      kernel32.lookupFunction<_DeviceIoControlNative, _DeviceIoControlDart>('DeviceIoControl');
  _closeHandle = kernel32.lookupFunction<_CloseHandleNative, _CloseHandleDart>('CloseHandle');
}