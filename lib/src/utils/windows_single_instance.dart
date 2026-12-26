import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// Windows 命名互斥锁实现的单实例保护。
///
/// 之前用「起一个 PowerShell 子进程去数 jhentai.exe」的做法：子进程慢就被 3 秒超时
/// 当成「没有别的实例」，于是第二个窗口照样启动。两个实例各自拉起一个 Mihomo 子内核、
/// 抢同一批本地端口，镜像/代理链路就会一个能用一个不能用，表现成「时好时坏」。
///
/// `CreateMutexW` 是内核原子操作，毫秒级返回，不存在超时放行的问题。
/// 互斥句柄由进程持有到退出，不需要关闭。
String get _mutexName {
  final String user = (Platform.environment['USERNAME'] ?? 'default').replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');
  return 'JHenTaiDesktopSingleton_${user}_v1';
}

bool _windowsSingleInstanceChecked = false;
bool _windowsSingleInstanceAcquired = true;

/// 返回 true 表示本进程是唯一实例；false 表示已有实例在运行，应立刻退出。
bool acquireWindowsSingleInstance() {
  if (_windowsSingleInstanceChecked) {
    return _windowsSingleInstanceAcquired;
  }
  _windowsSingleInstanceChecked = true;

  /// 临时诊断开关：读环境变量允许并存实例，用于在有别的进程反复拉起本程序时
  /// 仍能把界面测试跑完。默认行为不变。
  if (Platform.environment['JHENTAI_ALLOW_MULTI_INSTANCE'] == '1') {
    _windowsSingleInstanceAcquired = true;
    return true;
  }

  if (!Platform.isWindows) {
    return true;
  }

  try {
    final DynamicLibrary kernel32 = DynamicLibrary.open('kernel32.dll');
    final int Function(Pointer<Void>, int, Pointer<Utf16>) createMutexW =
        kernel32.lookupFunction<
            IntPtr Function(Pointer<Void>, Int32, Pointer<Utf16>),
            int Function(Pointer<Void>, int, Pointer<Utf16>)>('CreateMutexW');
    final int Function() getLastError =
        kernel32.lookupFunction<Uint32 Function(), int Function()>('GetLastError');

    // 优先用 Global\\ 命名空间：桌面快捷方式与豆包等辅助桌面（不同 Windows 会话）
    // 同时启动时也能互斥，否则两个实例仍会各自拉起 aria2 抢同一份会话/数据库。
    // 若当前权限无法创建 Global 对象，则退回本会话的 Local\\ 命名空间。
    for (final String fullName in <String>['Global\\$_mutexName', 'Local\\$_mutexName']) {
      final Pointer<Utf16> namePtr = fullName.toNativeUtf16();
      final int handle = createMutexW(nullptr, 0, namePtr);
      // 必须在任何其它 Win32/内存调用之前立刻取 LastError：malloc.free 内部会调用
      // HeapFree 并把当前线程的 last error 覆盖成 0，导致「已存在实例」永远检测不到，
      // 第二个实例照样启动并和第一个实例抢 aria2/数据库/状态文件。
      final int lastError = getLastError();
      malloc.free(namePtr);
      if (handle == 0) {
        continue;
      }
      // ERROR_ALREADY_EXISTS = 183
      _windowsSingleInstanceAcquired = lastError != 183;
      if (!_windowsSingleInstanceAcquired) {
        _activateExistingWindow();
      }
      return _windowsSingleInstanceAcquired;
    }
    // 连互斥都建不出来（极罕见），不要因此挡住用户开程序。
    _windowsSingleInstanceAcquired = true;
    return true;
  } catch (_) {
    _windowsSingleInstanceAcquired = true;
    return true;
  }
}

/// 已有实例在跑时，用户再次打开程序不应该什么都不出现：
/// 把已存在的 JHenTai 窗口还原并唤到前台，然后第二个进程再退出。
void _activateExistingWindow() {
  if (!Platform.isWindows) {
    return;
  }
  try {
    final DynamicLibrary user32 = DynamicLibrary.open('user32.dll');
    final int Function(Pointer<Utf16>, Pointer<Utf16>) findWindowW =
        user32.lookupFunction<
            IntPtr Function(Pointer<Utf16>, Pointer<Utf16>),
            int Function(Pointer<Utf16>, Pointer<Utf16>)>('FindWindowW');
    final int Function(int, int) showWindow = user32.lookupFunction<
        Int32 Function(IntPtr, Int32),
        int Function(int, int)>('ShowWindow');
    final int Function(int) isIconic = user32.lookupFunction<
        Int32 Function(IntPtr),
        int Function(int)>('IsIconic');
    final int Function(int) setForegroundWindow = user32.lookupFunction<
        Int32 Function(IntPtr),
        int Function(int)>('SetForegroundWindow');

    for (final String title in <String>['JHenTai', 'jhentai', 'JHentai']) {
      final Pointer<Utf16> titlePtr = title.toNativeUtf16();
      final int hwnd = findWindowW(nullptr, titlePtr);
      malloc.free(titlePtr);
      if (hwnd == 0) {
        continue;
      }
      // SW_RESTORE = 9（最小化时还原）, SW_SHOW = 5
      showWindow(hwnd, isIconic(hwnd) != 0 ? 9 : 5);
      setForegroundWindow(hwnd);
      return;
    }
  } catch (_) {
    // 唤不出前台窗口也不能挡住第二个进程退出
  }
}