import 'dart:typed_data';

import 'package:flutter_vision/flutter_vision.dart';

import 'model_assets.dart';

/// 视频模式物体识别（YOLOv11n / LiteRT，手机端推理）。
///
/// 模型与其它模型一起经「文件」App 导入本 App 文档目录；
/// 首次打开识别开关时才加载。缺失/失败时给出中文提示并降级（不识别），
/// 不影响视频画面与其它功能。
class VisionService {
  VisionService._();
  static final VisionService instance = VisionService._();

  YoloModel? _model;
  Future<YoloModel?>? _loading;
  String? _error;

  /// 最近一次加载/检测失败的中文提示（成功后清空）。
  String? get error => _error;

  /// 模型是否已加载成功。
  bool get ready => _model != null;

  /// 加载模型（幂等）；失败返回 null 并记录 [error]。
  Future<YoloModel?> ensureLoaded() {
    if (_model != null) return Future.value(_model);
    return _loading ??= _load();
  }

  Future<YoloModel?> _load() async {
    try {
      final modelPath = await ModelAssets.resolveFile('yolov11n.tflite');
      final labelsPath = await ModelAssets.resolveFile('yolo_labels.txt');
      if (modelPath == null || labelsPath == null) {
        _error = '识别模型未导入（需 yolov11n.tflite + yolo_labels.txt），'
            '请在设置里查看「模型导入状态」';
        return null;
      }
      final model = await YoloModel.load(
        modelPath: modelPath,
        labelsPath: labelsPath,
        source: ModelSource.file,
        // iOS 上为 Metal；模型不支持时插件自动回退 CPU。
        accelerator: Accelerator.gpu,
        numThreads: 4,
      );
      _model = model;
      _error = null;
      return model;
    } catch (e) {
      _error = '识别模型加载失败：$e';
      _loading = null; // 允许下次重试
      return null;
    }
  }

  /// 检测一帧 JPEG；模型不可用返回 null（原因见 [error]）。
  Future<YoloResult?> detect(Uint8List jpeg) async {
    final model = await ensureLoaded();
    if (model == null) return null;
    try {
      final result = await model.detectImage(jpeg);
      _error = null;
      return result;
    } catch (e) {
      _error = '识别失败：$e';
      return null;
    }
  }

  /// 模型文件被重新导入后调用：释放旧句柄，下次 [ensureLoaded] 重新加载。
  Future<void> reset() async {
    final model = _model;
    _model = null;
    _loading = null;
    _error = null;
    if (model != null) {
      try {
        await model.dispose();
      } catch (_) {
        // 释放失败忽略
      }
    }
  }

  /// 类别名 → 中文（仅影响显示，未知类别原样返回）。
  static String zhLabel(String label) => kZhCoco[label] ?? label;
}

/// COCO 80 类英文名 → 中文。
const Map<String, String> kZhCoco = {
  'person': '人',
  'bicycle': '自行车',
  'car': '汽车',
  'motorcycle': '摩托车',
  'airplane': '飞机',
  'bus': '公交车',
  'train': '火车',
  'truck': '卡车',
  'boat': '船',
  'traffic light': '红绿灯',
  'fire hydrant': '消防栓',
  'stop sign': '停车标志',
  'parking meter': '停车计时器',
  'bench': '长椅',
  'bird': '鸟',
  'cat': '猫',
  'dog': '狗',
  'horse': '马',
  'sheep': '羊',
  'cow': '牛',
  'elephant': '大象',
  'bear': '熊',
  'zebra': '斑马',
  'giraffe': '长颈鹿',
  'backpack': '背包',
  'umbrella': '雨伞',
  'handbag': '手提包',
  'tie': '领带',
  'suitcase': '行李箱',
  'frisbee': '飞盘',
  'skis': '滑雪板',
  'snowboard': '滑雪板',
  'sports ball': '球',
  'kite': '风筝',
  'baseball bat': '棒球棒',
  'baseball glove': '棒球手套',
  'skateboard': '滑板',
  'surfboard': '冲浪板',
  'tennis racket': '网球拍',
  'bottle': '瓶子',
  'wine glass': '酒杯',
  'cup': '杯子',
  'fork': '叉子',
  'knife': '刀',
  'spoon': '勺子',
  'bowl': '碗',
  'banana': '香蕉',
  'apple': '苹果',
  'sandwich': '三明治',
  'orange': '橙子',
  'broccoli': '西兰花',
  'carrot': '胡萝卜',
  'hot dog': '热狗',
  'pizza': '披萨',
  'donut': '甜甜圈',
  'cake': '蛋糕',
  'chair': '椅子',
  'couch': '沙发',
  'potted plant': '盆栽',
  'bed': '床',
  'dining table': '餐桌',
  'toilet': '马桶',
  'tv': '电视',
  'laptop': '笔记本电脑',
  'mouse': '鼠标',
  'remote': '遥控器',
  'keyboard': '键盘',
  'cell phone': '手机',
  'microwave': '微波炉',
  'oven': '烤箱',
  'toaster': '烤面包机',
  'sink': '水槽',
  'refrigerator': '冰箱',
  'book': '书',
  'clock': '时钟',
  'vase': '花瓶',
  'scissors': '剪刀',
  'teddy bear': '泰迪熊',
  'hair drier': '吹风机',
  'toothbrush': '牙刷',
};
