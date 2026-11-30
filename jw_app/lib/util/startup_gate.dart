import 'dart:async';

/// 启动期弹窗串行闸门。
///
/// 公告、版本更新、权限引导都会在冷启动后几秒内尝试弹窗；不做协调时
/// 它们会同时出现、互相叠在对方上面（尤其是首次登录：权限引导 + 公告 +
/// 更新提示三连）。这里用一条 Future 队列把它们排成先后顺序，保证任何
/// 时刻只有一个启动弹窗在前台。
class StartupGate {
  StartupGate._();

  static Future<void> _tail = Future<void>.value();

  /// 排队执行 [task]；前一个任务结束（无论成功失败）后才会开始。
  static Future<T> run<T>(Future<T> Function() task) {
    final next = _tail.then((_) => task());
    _tail = next.then<void>((_) {}, onError: (_, _) {});
    return next;
  }
}
