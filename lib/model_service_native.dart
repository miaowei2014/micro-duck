import 'dart:io';

import 'package:flutter/services.dart';
import 'package:nobodywho/nobodywho.dart' as nobodywho;
import 'package:path_provider/path_provider.dart';

import 'model_service_api.dart';

/// iOS / Android / macOS / Linux / Windows：使用随 App 打包的 GGUF 模型离线推理。
class ModelServiceImpl implements ModelService {
  static const String _assetPath =
      'assets/models/qwen2.5-0.5b-instruct-q4_k_m.gguf';
  static const String _modelFileName = 'qwen2.5-0.5b-instruct-q4_k_m.gguf';

  nobodywho.Chat? _chat;
  String _status = 'Qwen2.5-0.5B 等待加载';

  @override
  String get status => _status;

  @override
  Future<void> prepare() async {
    if (_chat != null) return;
    _status = '正在解包并加载 Qwen2.5-0.5B（首次加载需要几秒）…';
    try {
      await nobodywho.NobodyWho.init();

      final dir = await getApplicationDocumentsDirectory();
      final modelFile = File('${dir.path}/$_modelFileName');
      final ByteData data = await rootBundle.load(_assetPath);

      if (!await modelFile.exists() ||
          await modelFile.length() != data.lengthInBytes) {
        await modelFile.writeAsBytes(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          flush: true,
        );
      }

      _chat = await nobodywho.Chat.fromPath(
        modelPath: modelFile.path,
        systemPrompt: '你是一个简洁、有帮助的中文助手，请用中文回答。',
      );
      _status = 'Qwen2.5-0.5B 已就绪（离线推理）';
    } catch (e) {
      _status = '模型加载失败：$e';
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
