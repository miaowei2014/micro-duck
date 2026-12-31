import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

/// 手机端离线语音合成（sherpa-onnx VITS，duck 定制音色 duck_voice）。
///
/// 模型（~61MB：duck_voice.onnx + tokens.txt + lexicon.txt）在 `assets/tts/`
/// 随 App 打包（MANIFEST 文件清单），首次启动解包到文档目录后加载。音色与
/// duck 端 Piper 原声一致。合成结果重采样为 16 kHz S16_LE 单声道 PCM，
/// 经 BLE NUS 以 0xA5 帧（ADPCM 压缩）发给 duck 直接播放。
class DuckTts {
  static const String _assetPrefix = 'assets/tts/';
  static const String _modelSubdir = 'duck_voice';

  /// 解包完成标记的版本号：模型资产变化时递增，强制作废旧的解包缓存。
  static const String _materializeVersion = 'duck_voice-v1';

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
      final docs = await getApplicationDocumentsDirectory();
      final dir = '${docs.path}/tts';
      await _materialize(dir);
      final tts = sherpa.OfflineTts(sherpa.OfflineTtsConfig(
        model: sherpa.OfflineTtsModelConfig(
          vits: sherpa.OfflineTtsVitsModelConfig(
            model: '$dir/$_modelSubdir/duck_voice.onnx',
            lexicon: '$dir/$_modelSubdir/lexicon.txt',
            tokens: '$dir/$_modelSubdir/tokens.txt',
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

  /// 按 assets/tts/MANIFEST 把模型资产复制到文档目录（带版本化完成标记；
  /// 旧版 App 留下的 .ready 内容不同 → 重新解包，避免残留旧模型）。
  Future<void> _materialize(String dir) async {
    final marker = File('$dir/.ready');
    if (await marker.exists() &&
        (await marker.readAsString()).trim() == _materializeVersion) {
      return;
    }
    final manifest =
        (await rootBundle.loadString('${_assetPrefix}MANIFEST')).trim();
    await Directory(dir).create(recursive: true);
    for (final line in manifest.split('\n')) {
      final rel = line.trim();
      if (rel.isEmpty) continue;
      final data = await rootBundle.load('$_assetPrefix$rel');
      final out = File('$dir/$rel');
      await out.parent.create(recursive: true);
      await out.writeAsBytes(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        flush: true,
      );
    }
    await marker.writeAsString(_materializeVersion);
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
