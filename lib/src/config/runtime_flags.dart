/// True while `--daily-auto-download` CLI is running without GUI.
bool jhHeadlessCliMode = false;

/// 从进程开始起算的秒表。界面就绪后的钩子拿不到入口里的局部变量，
/// 用它才能把「首帧之后又过了多久」记进日志。
Stopwatch? jhBootWatch;
