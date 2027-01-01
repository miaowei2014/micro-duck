import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import 'model_assets.dart';

/// 手机端离线语音合成（sherpa-onnx VITS，duck 定制音色 duck_voice）。
///
/// 模型（~61MB：duck_voice.onnx + tokens.txt + lexicon.txt）不再随 IPA 打包，
/// 由用户通过「文件」App 导入到本 App 文档目录（见 [ModelAssets]）。音色与
/// duck 端 Piper 原声一致。合成结果重采样为 16 kHz S16_LE 单声道 PCM，
/// 经 BLE NUS 以 0xA5 帧（ADPCM 压缩）发给 duck 直接播放。
class DuckTts {

  /// 蓝牙流式传输采样率：16 kHz 单声道 = 32 KB/s，BLE 可稳定承载，
  /// duck 端 PersistentSpeaker 会重采样回 22050 Hz 播放。
  static const int targetRate = 16000;

  sherpa.OfflineTts? _tts;
  String? _lastError;

  bool get ready => _tts != null;
  String? get lastError => _lastError;

  /// 模型原生输出采样率（duck_voice 为 22050）。
  int get nativeSampleRate => _tts?.sampleRate ?? 22050;

  /// 加载 TTS 引擎（幂等）。失败时记录 [_lastError]，可重试。
  Future<void> init() async {
    if (_tts != null) return;
    try {
      sherpa.initBindings();
      final modelPath = await ModelAssets.resolveFile('duck_voice.onnx');
      final lexiconPath = await ModelAssets.resolveFile('lexicon.txt');
      final tokensPath = await ModelAssets.resolveFile('tokens.txt');
      if (modelPath == null || lexiconPath == null || tokensPath == null) {
        throw Exception(
            '缺少 TTS 模型：请通过「文件」App 导入 duck_voice.onnx / '
            'lexicon.txt / tokens.txt（见 设置 → 模型导入状态）');
      }
      final tts = sherpa.OfflineTts(sherpa.OfflineTtsConfig(
        model: sherpa.OfflineTtsModelConfig(
          vits: sherpa.OfflineTtsVitsModelConfig(
            model: modelPath,
            lexicon: lexiconPath,
            tokens: tokensPath,
          ),
          numThreads: 2,
          provider: 'cpu',
        ),
      ));
      _tts = tts;
      _lastError = null;
    } catch (e) {
      // 保留错误供排查；synthesize 返回 null 时调用方回退到文本通路。
      _lastError = '$e';
    }
  }

  /// 合成一段文本，返回 16 kHz S16_LE 单声道 PCM；引擎未就绪返回 null。
  Uint8List? synthesize(String text) {
    final tts = _tts;
    final trimmed = text.trim();
    if (tts == null || trimmed.isEmpty) return null;
    final flat = trimmed.replaceAll(RegExp(r'\s+'), ' ');
    final audio = tts.generate(text: flat);
    final samples = audio.samples;
    if (samples.isEmpty) return null;
    return _toS16leResampled(samples, audio.sampleRate, targetRate);
  }

  /// Float32 [-1,1] → S16_LE，线性重采样 src→dst（带相位连续的分数步进）。
  static Uint8List _toS16leResampled(Float32List s, int src, int dst) {
    final n = (s.length * dst / src).round();
    if (n <= 0) return Uint8List(0);
    final out = Uint8List(n * 2);
    final bd = ByteData.view(out.buffer);
    final step = src / dst;
    for (var i = 0; i < n; i++) {
      final x = i * step;
      final j = x.floor();
      final f = x - j;
      final v0 = s[j];
      final v1 = j + 1 < s.length ? s[j + 1] : v0;
      var v = (v0 + (v1 - v0) * f) * 32767.0;
      if (v > 32767) {
        v = 32767;
      } else if (v < -32768) {
        v = -32768;
      }
      bd.setInt16(i * 2, v.round(), Endian.little);
    }
    return out;
  }
}
