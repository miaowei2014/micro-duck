import 'package:nobodywho/nobodywho.dart' as nobodywho;

import 'model_assets.dart';
import 'model_service_api.dart';

/// iOS / Android / macOS / Linux / Windows：加载 GGUF 模型离线推理。
///
/// 模型（491MB）不随 IPA 打包，由用户通过「文件」App 导入到本 App 文档
/// 目录（见 [ModelAssets]），直接按路径加载、无需拷贝。
class ModelServiceImpl implements ModelService {
  static const String _modelFileName = 'qwen2.5-0.5b-instruct-q4_k_m.gguf';

  nobodywho.Chat? _chat;
  String _status = 'Qwen2.5-0.5B 等待加载';

  @override
  String get status => _status;

  @override
  Future<void> prepare() async {
    if (_chat != null) return;
    _status = '正在加载 Qwen2.5-0.5B（首次加载需要几秒）…';
    try {
      await nobodywho.NobodyWho.init();

      final modelPath = await ModelAssets.resolveFile(_modelFileName);
      if (modelPath == null) {
        _status = '缺少 LLM 模型：请通过「文件」App 导入 $_modelFileName（491MB）';
        throw Exception(_status);
      }

      _chat = await nobodywho.Chat.fromPath(
        modelPath: modelPath,
        systemPrompt: '你是一个简洁、有帮助的中文助手，请用中文回答。',
      );
      _status = 'Qwen2.5-0.5B 已就绪（离线推理）';
    } catch (e) {
      if (!_status.startsWith('缺少 LLM 模型')) _status = '模型加载失败：$e';
      rethrow;
    }
  }

  @override
  Future<String> ask(String prompt) async {
    final chat = _chat;
    if (chat == null) {
      await prepare();
      return ask(prompt);
    }
    return await chat.ask(prompt).completed();
  }

  @override
  Future<String> askAndReset(String prompt) async {
    final chat = _chat;
    if (chat == null) {
      await prepare();
      return askAndReset(prompt);
    }
    try {
      return await chat.ask(prompt).completed();
    } finally {
      // 一次性任务结束后清空历史：既避免摘要 prompt 污染主对话，
      // 也让下一个会话从干净上下文开始。
      try {
        await chat.resetHistory();
      } catch (_) {}
    }
  }
}
