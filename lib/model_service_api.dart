abstract class ModelService {
  Future<void> prepare();
  Future<String> ask(String prompt);

  /// 一次性任务（如会话摘要）：发送 [prompt]，完成后重置对话历史，
  /// 不污染主对话上下文（web 版本无状态，等价于 [ask]）。
  Future<String> askAndReset(String prompt);

  String get status;
}
