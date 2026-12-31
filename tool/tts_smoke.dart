// 本地冒烟测试：验证 sherpa_onnx TTS 配置（与 lib/tts_service.dart 相同参数）
// 运行：dart run tool/tts_smoke.dart <model_dir> <espeak_dir>
// ignore_for_file: avoid_print
import 'package:sherpa_onnx/sherpa_onnx.dart';

void main(List<String> args) {
  initBindings();
  final modelDir = args[0];
  final espeakDir = args[1];
  final tts = OfflineTts(OfflineTtsConfig(
    model: OfflineTtsModelConfig(
      vits: OfflineTtsVitsModelConfig(
        model: '$modelDir/zh_CN-xiao_ya-medium.onnx',
        lexicon: '$modelDir/lexicon.txt',
        tokens: '$modelDir/tokens.txt',
        dataDir: espeakDir,
      ),
      numThreads: 2,
      provider: 'cpu',
    ),
    ruleFsts: [
      '$modelDir/date.fst',
      '$modelDir/number.fst',
      '$modelDir/phone.fst',
    ].join(','),
  ));
  print('engine ok: sampleRate=${tts.sampleRate} lang=${tts.lang} '
      'speakers=${tts.numSpeakers}');
  final sw = Stopwatch()..start();
  final audio = tts.generate(text: '你好，我是小鸭，延迟测试，今天有 25 度。');
  sw.stop();
  print('generated ${audio.samples.length} samples @${audio.sampleRate} Hz '
      'in ${sw.elapsedMilliseconds} ms '
      '(${(audio.samples.length / audio.sampleRate).toStringAsFixed(2)} s audio)');
  tts.free();
}
