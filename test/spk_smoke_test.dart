// 声纹识别冒烟测试（需要模型文件，缺失时自动跳过）：
//
// 1) sherpa TTS 合成两句话写 WAV（同一音色、不同文本）
// 2) 空声纹库识别 → 陌生人（name=''）
// 3) 注册后自识别 → 相似度 ≥ 0.99
// 4) 同音色不同文本 → 应命中注册说话人（阈值 0.5）
// 5) 静音 WAV → null
//
// 模型来源：
//   CI：.github/workflows 下载到 assets/tts/ 与 assets/spk/（默认路径）
//   本地：export TTS_DIR=... ESPEAK_DIR=... SPK_DIR=... 后 flutter test
// ignore_for_file: avoid_print
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import 'package:flutter_application_1/speaker_service.dart';

void main() {
  test('speaker identification smoke (TTS synth -> register -> identify)',
      () async {
    final env = Platform.environment;
    final ttsDir =
        env['TTS_DIR'] ?? 'assets/tts/vits-piper-zh_CN-xiao_ya-medium';
    final espeakDir = env['ESPEAK_DIR'] ?? 'assets/tts/espeak-ng-data';
    final spkDir = env['SPK_DIR'] ?? 'assets/spk';
    final spkModel =
        '$spkDir/3dspeaker_speech_eres2net_base_sv_zh-cn_3dspeaker_16k.onnx';

    if (!File('$ttsDir/zh_CN-xiao_ya-medium.onnx').existsSync() ||
        !File(spkModel).existsSync()) {
      print('SKIP: 未找到模型（TTS_DIR/SPK_DIR），本地可用环境变量指定');
      return;
    }

    // flutter test 环境里 resolveSherpaOnnxPathSync() 返回 null（仅 dart CLI
    // 可用），显式从 pub cache 定位原生库；失败则跳过（不阻塞 CI）。
    try {
      sherpa.initBindings(_sherpaDylibDir());
    } catch (e) {
      print('SKIP: sherpa-onnx 原生库加载失败（$e）');
      return;
    }

    final tmp = Directory.systemTemp.createTempSync('spk_smoke');
    addTearDown(() => tmp.deleteSync(recursive: true));

    // 1) TTS 合成两句 → WAV
    final tts = sherpa.OfflineTts(sherpa.OfflineTtsConfig(
      model: sherpa.OfflineTtsModelConfig(
        vits: sherpa.OfflineTtsVitsModelConfig(
          model: '$ttsDir/zh_CN-xiao_ya-medium.onnx',
          lexicon: '$ttsDir/lexicon.txt',
          tokens: '$ttsDir/tokens.txt',
          dataDir: espeakDir,
        ),
        numThreads: 2,
        provider: 'cpu',
      ),
      ruleFsts: [
        '$ttsDir/date.fst',
        '$ttsDir/number.fst',
        '$ttsDir/phone.fst',
      ].join(','),
    ));
    final wav1 = _writeWav('${tmp.path}/a.wav',
        tts.generate(text: '你好，我是小鸭，今天天气不错。'));
    final wav2 = _writeWav('${tmp.path}/b.wav',
        tts.generate(text: '明天下午三点开会，请大家准时参加。'));
    tts.free();

    // 静音 WAV
    final silence = _writeRawWav('${tmp.path}/sil.wav', Float32List(16000), 16000);

    // 2) 声纹引擎（与 App 相同逻辑；模型拷到临时目录，registry 不污染 assets/）
    final workDir = Directory('${tmp.path}/spk')..createSync();
    File(spkModel).copySync(
        '${workDir.path}/${spkModel.split('/').last}');
    final registry = File('${workDir.path}/speakers.json');
    final spk = SpeakerService();
    await spk.initFromDir(workDir.path);
    expect(spk.ready, isTrue,
        reason: '声纹引擎加载失败: ${spk.lastError ?? '-'}');

    // 空库 → 陌生人
    final stranger = await spk.identifyFromWav(wav1);
    expect(stranger, isNotNull, reason: '有效语音应有识别结果');
    expect(stranger!.name, isEmpty, reason: '空声纹库应返回陌生人');

    // 3) 注册 → 自识别
    expect(await spk.registerFromWav('测试者', wav1), isTrue);
    final self = await spk.identifyFromWav(wav1);
    expect(self?.name, '测试者');
    expect(self!.score, greaterThanOrEqualTo(0.99),
        reason: '自识别相似度应≥0.99，实际 ${self.score}');

    // 4) 同音色不同文本
    final cross = await spk.identifyFromWav(wav2);
    print('cross-text score=${cross?.score}');
    expect(cross?.name, '测试者',
        reason: '同音色不同文本应命中（score=${cross?.score}）');

    // 5) 静音 → null
    final sil = await spk.identifyFromWav(silence);
    expect(sil, isNull, reason: '静音不应识别出说话人');

    // 持久化检查
    expect(registry.existsSync(), isTrue, reason: 'speakers.json 应已落盘');
    print('ALL PASS (self=${self.score}, cross=${cross?.score})');
  }, timeout: const Timeout(Duration(minutes: 3)));
}

/// sherpa GeneratedAudio → 16-bit PCM WAV（写盘并返回路径）。
String _writeWav(String path, sherpa.GeneratedAudio audio) =>
    _writeRawWav(path, audio.samples, audio.sampleRate);

/// 从 pub cache 定位 sherpa-onnx 原生库目录（initBindings 的显式路径参数）。
String? _sherpaDylibDir() {
  final home = Platform.environment['HOME'] ?? '';
  final pubCache = Platform.environment['PUB_CACHE'] ?? '$home/.pub-cache';
  final hosted = Directory('$pubCache/hosted/pub.dev');
  if (!hosted.existsSync()) return null;
  String? findPkg(String prefix) {
    for (final e in hosted.listSync()) {
      if (e is Directory && e.path.split('/').last.startsWith(prefix)) {
        return e.path;
      }
    }
    return null;
  }

  if (Platform.isLinux) {
    final arch = Platform.version.contains('arm64') ||
            Platform.version.contains('aarch64')
        ? 'aarch64'
        : 'x64';
    final pkg = findPkg('sherpa_onnx_linux-');
    if (pkg == null) return null;
    final dir = '$pkg/linux/$arch';
    return File('$dir/libsherpa-onnx-c-api.so').existsSync() ? dir : null;
  }
  if (Platform.isMacOS) {
    // loadDylib 拼接 '$path/sherpa_onnx_macos/...' → path 需指向包内 macos/。
    final pkg = findPkg('sherpa_onnx_macos-');
    if (pkg == null) return null;
    final dir = '$pkg/macos';
    return File('$dir/sherpa_onnx_macos/sherpa-onnx.xcframework/'
            'macos-arm64_x86_64/libsherpa-onnx-c-api.dylib')
        .existsSync()
        ? dir
        : null;
  }
  if (Platform.isWindows) {
    final pkg = findPkg('sherpa_onnx_windows-');
    if (pkg == null) return null;
    final dir = '$pkg/windows/x64';
    return File('$dir/sherpa-onnx-c-api.dll').existsSync() ? dir : null;
  }
  return null;
}

String _writeRawWav(String path, Float32List samples, int sampleRate) {
  final n = samples.length;
  final bytes = BytesBuilder();
  void ascii(String s) => bytes.add(s.codeUnits);
  void u32(int v) =>
      bytes.add([v & 0xff, (v >> 8) & 0xff, (v >> 16) & 0xff, (v >> 24) & 0xff]);
  void u16(int v) => bytes.add([v & 0xff, (v >> 8) & 0xff]);
  final dataSize = n * 2;
  ascii('RIFF');
  u32(36 + dataSize);
  ascii('WAVE');
  ascii('fmt ');
  u32(16);
  u16(1); // PCM
  u16(1); // mono
  u32(sampleRate);
  u32(sampleRate * 2); // byte rate
  u16(2); // block align
  u16(16); // bits
  ascii('data');
  u32(dataSize);
  for (var i = 0; i < n; i++) {
    var v = samples[i] * 32767;
    if (v > 32767) v = 32767;
    if (v < -32768) v = -32768;
    final s = v.round();
    bytes.add([s & 0xff, (s >> 8) & 0xff]);
  }
  File(path).writeAsBytesSync(bytes.toBytes());
  return path;
}
