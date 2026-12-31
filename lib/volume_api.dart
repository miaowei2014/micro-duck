import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'studio_service_api.dart';

/// duck 扬声器音量控制：offagent_client.py 的 /volume API（8792 端口）。
/// volume 为软件增益 0.0~1.5（1.0 = 100%，持久化到 duck 端 json）。
class VolumeApi {
  static const int port = 8792;
  static const Duration timeout = Duration(seconds: 3);

  final String host;
  const VolumeApi([this.host = StudioConfig.host]);

  Uri get _volumeUri => Uri.parse('http://$host:$port/volume');
  Uri get _pcmUri => Uri.parse('http://$host:$port/pcm');

  /// 读取当前音量，返回 (volume, min, max)；失败抛异常。
  Future<({double volume, double min, double max})> get() async {
    final r = await http.get(_volumeUri).timeout(timeout);
    if (r.statusCode != 200) {
      throw Exception('volume API HTTP ${r.statusCode}');
    }
    final j = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
    return (
      volume: (j['volume'] as num?)?.toDouble() ?? 1.0,
      min: (j['min'] as num?)?.toDouble() ?? 0.0,
      max: (j['max'] as num?)?.toDouble() ?? 1.5,
    );
  }

  /// 设置音量，返回 duck 确认的值；失败抛异常。
  Future<double> set(double volume) async {
    final r = await http
        .post(
          _volumeUri,
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({'volume': volume}),
        )
        .timeout(timeout);
    if (r.statusCode != 200) {
      throw Exception('volume API HTTP ${r.statusCode}');
    }
    final j = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
    return (j['volume'] as num?)?.toDouble() ?? volume;
  }

  /// 播放 0.4 秒 440Hz 提示音（走 /pcm 流式通路，立即反映当前音量）。
  Future<void> beep() async {
    const rate = 16000;
    const seconds = 0.4;
    final n = (rate * seconds).round();
    final pcm = ByteData(n * 2);
    for (var i = 0; i < n; i++) {
      // 首尾 10ms 线性淡入淡出，避免爆音
      final env = min(1.0, min(i, n - 1 - i) / (rate * 0.01));
      final v = sin(2 * pi * 440 * i / rate) * 0.6 * env * 32767;
      pcm.setInt16(i * 2, v.round(), Endian.little);
    }
    final r = await http
        .post(
          _pcmUri.replace(queryParameters: {'start': '1', 'rate': '$rate'}),
          headers: {'Content-Type': 'application/octet-stream'},
          body: pcm.buffer.asUint8List(),
        )
        .timeout(timeout);
    if (r.statusCode != 200) {
      throw Exception('pcm API HTTP ${r.statusCode}');
    }
  }
}
