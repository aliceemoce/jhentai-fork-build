/// Breaks circular import between [LogService] and [SessionLifecycleService].
class SessionLifecycleHooks {
  static void Function(Object error, StackTrace? stack)? onFatal;
}
