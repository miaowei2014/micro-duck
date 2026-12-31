import 'dart:convert';

import 'package:http/http.dart' as http;

import 'model_service_api.dart';

/// Web 版无法在浏览器内运行 GGUF，改为请求本机 llama-server（8081）。
class ModelServiceImpl implements ModelService {
  static const String _endpoint = 'http://192.168.1.47:8081/v1/chat/completions';

  final String _status = 'Web 模式：使用本机 Qwen2.5 服务（192.168.1.47:8081）';

  @override
  String get status => _status;

  @override
  Future<void> prepare() async {}

  @override
  Future<String> ask(String prompt) async {
    try {      final response = await http
          .post(
            Uri.parse(_endpoint),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'model': 'qwen2.5-0.5b-instruct',
              'messages': [
                {'role': 'system', 'content': '你是一个简洁、有帮助的助手。'},
                {'role': 'user', 'content': prompt},
              ],
              'temperature': 0.7,
              'max_tokens': 256,
            }),
          )
          .timeout(const Duration(seconds: 90));

      if (response.statusCode != 200) {
        throw Exception('HTTP ${response.statusCode}: ${response.body}');
      }
      final decoded = jsonDecode(response.body) as Map<String, dynamic>;
      final choices = decoded['choices'] as List<dynamic>?;
      if (choices == null || choices.isEmpty) {
        throw Exception('模型返回为空');
      }
      final content = choices.first['message']?['content'] ?? '';
      return content.toString().trim();
    } catch (e) {
      throw Exception('无法访问本机 Qwen2.5 服务，请先启动 llama-server：$e');
    }
  }

  @override
  Future<String> askAndReset(String prompt) => ask(prompt);
}
