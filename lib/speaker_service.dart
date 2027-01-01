import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import 'model_assets.dart';

/// 声纹识别结果：name 为空字符串表示未匹配到已注册说话人（陌生人）。
typedef SpeakerMatch = ({String name, double score});

/// 手机端声纹识别（sherpa-onnx 3dspeaker eres2net 中文模型，~40MB）。
///
/// 模型不随 IPA 打包，由用户通过「文件」App 导入到本 App 文档目录
/// （见 [ModelAssets]）。录音 WAV（stt_record 输出 16 kHz S16 单声道）→
/// 能量裁剪 → embedding，与本地声纹库做余弦相似度比对；低于 [threshold]
/// 视为陌生声音。声纹库持久化在 `speakers.json`（名字 → 若干条参考 embedding）。
class SpeakerService {
  static const String _modelFile =
      '3dspeaker_speech_eres2net_base_sv_zh-cn_3dspeaker_16k.onnx';

  /// 余弦相似度阈值：≥ 此值判定为已注册说话人（3dspeaker 常用 0.5）。
  static const double threshold = 0.5;

  /// 低于此幅度视为静音/噪声，不做识别。
  static const double _silenceFloor = 0.01;

  /// 识别用音频上限：太长的片段（含多人）反而稀释 embedding。
  static const int _maxClipSamples = 16000 * 15;

  /// 每人最多保留的参考 embedding 条数。
  static const int _maxRefsPerSpeaker = 5;

  sherpa.SpeakerEmbeddingExtractor? _extractor;
  final Map<String, List<Float32List>> _speakers =
      <String, List<Float32List>>{};
  String? _lastError;
  String? _registryPath;
  bool _registryDirty = false;

  bool get ready => _extractor != null;
  String? get lastError => _lastError;
  List<String> get names => _speakers.keys.toList();

  /// 加载声纹引擎 + 声纹库（幂等）。失败时记录 [_lastError]。
  Future<void> init() async {
    if (_extractor != null) return;
    try {
      sherpa.initBindings();
      final docs = await getApplicationDocumentsDirectory();
      final modelPath = await ModelAssets.resolveFile(_modelFile);
      if (modelPath == null) {
        throw Exception(
            '缺少声纹模型：请通过「文件」App 导入 $_modelFile'
            '（见 设置 → 模型导入状态）');
      }
      _createExtractor(modelPath);
      _registryPath = '${docs.path}/speakers.json';
      await _loadRegistry();
      _lastError = null;
    } catch (e) {
      _lastError = '$e';
    }
  }

  /// CLI 冒烟测试用：从指定目录直接加载模型与同目录 speakers.json。
  Future<void> initFromDir(String dir) async {
    sherpa.initBindings();
    _createExtractor('$dir/$_modelFile');
    _registryPath = '$dir/speakers.json';
    await _loadRegistry();
  }

  void _createExtractor(String modelPath) {
    _extractor = sherpa.SpeakerEmbeddingExtractor(
      config: sherpa.SpeakerEmbeddingExtractorConfig(
        model: modelPath,
        numThreads: 2,
        provider: 'cpu',
      ),
    );
  }

  /// 从 16 kHz WAV 文件识别说话人；引擎未就绪/音频无效返回 null。
  Future<SpeakerMatch?> identifyFromWav(String path) async {
    final samples = await _loadSpeechSamples(path);
    if (samples == null) return null;
    return identify(samples);
  }

  /// 从 16 kHz Float32 音频识别说话人（自动能量裁剪）。
  SpeakerMatch? identify(Float32List samples16k) {
    final extractor = _extractor;
    if (extractor == null) return null;
    final clip = _trim(samples16k);
    if (clip == null) return null;
    final emb = _extract(extractor, clip);
    if (emb == null) return null;
    var bestName = '';
    var bestScore = -1.0;
    _speakers.forEach((name, refs) {
      for (final ref in refs) {
        final s = _cosine(emb, ref);
        if (s > bestScore) {
          bestScore = s;
          bestName = name;
        }
      }
    });
    if (bestName.isEmpty) {
      // 声纹库为空：返回 0 分的陌生人结果（调用方据此弹注册框）。
      return (name: '', score: 0.0);
    }
    return (name: bestScore >= threshold ? bestName : '', score: bestScore);
  }

  /// 注册（或追加）一个说话人的声纹，持久化到 speakers.json。
  Future<bool> register(String name, Float32List samples16k) async {
    final extractor = _extractor;
    final trimmedName = name.trim();
    if (extractor == null || trimmedName.isEmpty) return false;
    final clip = _trim(samples16k);
    if (clip == null) return false;
    final emb = _extract(extractor, clip);
    if (emb == null) return false;
    final refs = _speakers.putIfAbsent(trimmedName, () => <Float32List>[]);
    refs.add(emb);
    while (refs.length > _maxRefsPerSpeaker) {
      refs.removeAt(0);
    }
    _registryDirty = true;
    await _saveRegistry();
    return true;
  }

  /// 从 WAV 注册说话人。
  Future<bool> registerFromWav(String name, String path) async {
    final samples = await _loadSpeechSamples(path);
    if (samples == null) return false;
    return register(name, samples);
  }

  // ---------------------------------------------------------------- 内部

  Float32List? _extract(
      sherpa.SpeakerEmbeddingExtractor extractor, Float32List clip) {
    final stream = extractor.createStream();
    try {
      stream.acceptWaveform(samples: clip, sampleRate: 16000);
      stream.inputFinished();
      if (!extractor.isReady(stream)) return null;
      final emb = extractor.compute(stream);
      if (emb.isEmpty) return null;
      return emb;
    } finally {
      stream.free();
    }
  }

  /// 读 WAV → 16 kHz Float32（能量裁剪后）；无效/静音返回 null。
  Future<Float32List?> _loadSpeechSamples(String path) async {
    try {
      final wave = sherpa.readWave(path);
      if (wave.samples.isEmpty || wave.sampleRate <= 0) return null;
      var samples = wave.samples;
      if (wave.sampleRate != 16000) {
        samples = _resample(samples, wave.sampleRate, 16000);
      }
      return _trim(samples);
    } catch (e) {
      _lastError = 'wav 读取失败: $e';
      return null;
    }
  }

  /// 能量裁剪：去掉首尾静音，只保留语音段；太短/太安静返回 null。
  Float32List? _trim(Float32List s) {
    if (s.isEmpty) return null;
    var peak = 0.0;
    for (final v in s) {
      final a = v.abs();
      if (a > peak) peak = a;
    }
    if (peak < _silenceFloor) return null;
    final gate = peak * 0.05;
    var start = 0;
    while (start < s.length && s[start].abs() < gate) {
      start++;
    }
    var end = s.length;
    while (end > start && s[end - 1].abs() < gate) {
      end--;
    }
    if (end - start < 16000 ~/ 2) return null; // 不足 0.5 秒
    final clip = s.sublist(start, end);
    if (clip.length > _maxClipSamples) {
      return clip.sublist(0, _maxClipSamples);
    }
    return clip;
  }

  static Float32List _resample(Float32List s, int src, int dst) {
    final n = (s.length * dst / src).round();
    if (n <= 0) return Float32List(0);
    final out = Float32List(n);
    final step = src / dst;
    for (var i = 0; i < n; i++) {
      final x = i * step;
      final j = x.floor();
      final f = x - j;
      final v0 = s[j];
      final v1 = j + 1 < s.length ? s[j + 1] : v0;
      out[i] = v0 + (v1 - v0) * f;
    }
    return out;
  }

  static double _cosine(Float32List a, Float32List b) {
    if (a.isEmpty || b.isEmpty || a.length != b.length) return -1;
    var dot = 0.0, na = 0.0, nb = 0.0;
    for (var i = 0; i < a.length; i++) {
      dot += a[i] * b[i];
      na += a[i] * a[i];
      nb += b[i] * b[i];
    }
    if (na <= 0 || nb <= 0) return -1;
    return dot / (sqrt(na) * sqrt(nb));
  }

  Future<void> _loadRegistry() async {
    try {
      final path = _registryPath;
      if (path == null) return;
      final file = File(path);
      if (!await file.exists()) return;
      final json =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      final list = (json['speakers'] as List?) ?? const [];
      for (final item in list) {
        final name = (item['name'] as String?) ?? '';
        if (name.isEmpty) continue;
        final embs = (item['embeddings'] as List?) ?? const [];
        final refs = <Float32List>[];
        for (final e in embs) {
          refs.add(Float32List.fromList(
              (e as List).cast<num>().map((v) => v.toDouble()).toList()));
        }
        if (refs.isNotEmpty) _speakers[name] = refs;
      }
    } catch (e) {
      _lastError = '声纹库读取失败: $e';
    }
  }

  Future<void> _saveRegistry() async {
    final path = _registryPath;
    if (!_registryDirty || path == null) return;
    final items = <Map<String, dynamic>>[];
    _speakers.forEach((name, refs) {
      items.add({
        'name': name,
        'embeddings': [
          for (final r in refs) [for (final v in r) v],
        ],
      });
    });
    final file = File(path);
    await file.parent.create(recursive: true);
    await file.writeAsString(jsonEncode({'speakers': items}), flush: true);
    _registryDirty = false;
  }
}
