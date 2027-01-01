import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// 外置模型清单：IPA 不再打包模型（曾占 ~593MB / 94% 体积），
/// 改为用户通过「文件」App 把模型文件手动放进本 App 的文档目录后加载。
///
/// 搜索顺序：文档目录根 → `models/`、`duck_voice/`、`tts/`、`spk/` 子目录
/// → 文档目录递归兜底（用户把文件放哪都能找到）。
class ModelAssets {
  ModelAssets._();

  /// 离线 LLM（nobodywho / Qwen2.5-0.5B GGUF）。
  static const ModelGroupSpec llm = ModelGroupSpec(
    id: 'llm',
    title: '离线 LLM（Qwen2.5-0.5B）',
    hint: '缺失时无法生成回复',
    files: [
      ModelFileSpec(
        fileName: 'qwen2.5-0.5b-instruct-q4_k_m.gguf',
        expectedSize: 491400032,
        label: '语言模型（491MB）',
      ),
    ],
  );

  /// 手机端 TTS（duck 定制音色，与 duck 端 Piper 原声一致）。
  static const ModelGroupSpec tts = ModelGroupSpec(
    id: 'tts',
    title: '语音合成 duck_voice（手机端 TTS）',
    hint: '缺失时回退到 duck 端 Piper 合成（慢约 15s）',
    files: [
      ModelFileSpec(
        fileName: 'duck_voice.onnx',
        expectedSize: 63516180,
        label: 'TTS 模型（63MB）',
      ),
      ModelFileSpec(
        fileName: 'lexicon.txt',
        expectedSize: 592059,
        label: '发音词典',
      ),
      ModelFileSpec(
        fileName: 'tokens.txt',
        expectedSize: 940,
        label: '音素表',
      ),
    ],
  );

  /// 声纹识别（说话人归属）。
  static const ModelGroupSpec spk = ModelGroupSpec(
    id: 'spk',
    title: '声纹识别（3dspeaker）',
    hint: '缺失时不做说话人识别，会话不按人区分',
    files: [
      ModelFileSpec(
        fileName: '3dspeaker_speech_eres2net_base_sv_zh-cn_3dspeaker_16k.onnx',
        expectedSize: 39593762,
        label: '声纹模型（40MB）',
      ),
    ],
  );

  /// 视频模式物体识别（YOLOv11n / LiteRT，手机端推理）。
  static const ModelGroupSpec vision = ModelGroupSpec(
    id: 'vision',
    title: '物体识别 YOLO（视频模式「识别」开关）',
    hint: '缺失时视频模式的识别开关不可用',
    files: [
      ModelFileSpec(
        fileName: 'yolov11n.tflite',
        expectedSize: 5434695,
        label: 'YOLO 模型（5.4MB）',
      ),
      ModelFileSpec(
        fileName: 'yolo_labels.txt',
        expectedSize: 620,
        label: '类别名称表（80 类）',
      ),
    ],
  );

  static const List<ModelGroupSpec> groups = [llm, tts, spk, vision];

  /// 查找一个模型文件的绝对路径；未导入返回 null。
  static Future<String?> resolveFile(String fileName) async {
    final docs = await getApplicationDocumentsDirectory();
    return _find(docs, fileName);
  }

  /// 检查全部模型组的导入状态（供设置页展示与「重新检查」）。
  static Future<List<ModelGroupStatus>> check() async {
    final docs = await getApplicationDocumentsDirectory();
    final out = <ModelGroupStatus>[];
    for (final group in groups) {
      final files = <ModelFileStatus>[];
      for (final spec in group.files) {
        final path = await _find(docs, spec.fileName);
        files.add(ModelFileStatus(
          spec: spec,
          path: path,
          size: path == null ? null : await _sizeOf(path),
        ));
      }
      out.add(ModelGroupStatus(spec: group, files: files));
    }
    return out;
  }

  // ---------------------------------------------------------------- 内部

  static Future<String?> _find(Directory docs, String name) async {
    const subdirs = ['', 'models', 'duck_voice', 'tts', 'tts/duck_voice', 'spk'];
    for (final sub in subdirs) {
      final path = sub.isEmpty ? '${docs.path}/$name' : '${docs.path}/$sub/$name';
      final file = File(path);
      if (await file.exists()) return path;
    }
    // 兜底：递归找同名文件（用户可能把文件放在任意子目录/解压出的文件夹里）。
    try {
      await for (final entity
          in docs.list(recursive: true, followLinks: false)) {
        if (entity is File && entity.path.endsWith('/$name')) {
          return entity.path;
        }
      }
    } catch (_) {
      // 目录不可读等异常：当作未找到。
    }
    return null;
  }

  static Future<int?> _sizeOf(String path) async {
    try {
      return await File(path).length();
    } catch (_) {
      return null;
    }
  }
}

/// 单个外置模型文件的规格。
class ModelFileSpec {
  const ModelFileSpec({
    required this.fileName,
    required this.expectedSize,
    required this.label,
  });

  /// 导入时必须使用的文件名（保持原名，App 按名查找）。
  final String fileName;

  /// 期望字节数：仅用于提示「可能没拷完整」，不一致也允许加载。
  final int expectedSize;

  /// 中文说明。
  final String label;
}

/// 一组模型（对应一个功能）。
class ModelGroupSpec {
  const ModelGroupSpec({
    required this.id,
    required this.title,
    required this.hint,
    required this.files,
  });

  final String id;
  final String title;

  /// 缺失时对功能的影响。
  final String hint;
  final List<ModelFileSpec> files;
}

/// 单文件检查结果。
class ModelFileStatus {
  const ModelFileStatus({required this.spec, this.path, this.size});

  final ModelFileSpec spec;
  final String? path;
  final int? size;

  bool get found => path != null;

  /// 文件存在但大小与期望差 >1% → 疑似拷贝不完整。
  bool get sizeSuspect =>
      found &&
      size != null &&
      (size! - spec.expectedSize).abs() > spec.expectedSize * 0.01;
}

/// 一组模型的检查结果。
class ModelGroupStatus {
  const ModelGroupStatus({required this.spec, required this.files});

  final ModelGroupSpec spec;
  final List<ModelFileStatus> files;

  bool get ok => files.every((f) => f.found);
}
