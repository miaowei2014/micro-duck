import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_vision/flutter_vision.dart';
import 'package:material_ui/material_ui.dart';

import 'ble_service_api.dart';
import 'vision_service.dart';

/// 经手机蓝牙（BLE NUS TX）接收 duck 摄像头 JPEG 帧并显示。
///
/// [detectEnabled] 打开后，对收到的帧跑 YOLO 物体识别（手机端 LiteRT），
/// 在画面上画出检测框并标注名称；识别与显示解耦——没拿到新结果时
/// 沿用上一帧的框，模型缺失时显示提示条并降级为纯画面。
class DuckCameraView extends StatefulWidget {
  const DuckCameraView({
    super.key,
    required this.ble,
    this.nightMode = false,
    this.detectEnabled = false,
  });

  final BleSpeakerService ble;

  /// 晚上模式：提亮滤镜（暗部提升、亮部轻微增益），白天模式为原始画面。
  final bool nightMode;

  /// 识别开关：打开后画框 + 标注名称。
  final bool detectEnabled;

  @override
  State<DuckCameraView> createState() => _DuckCameraViewState();
}

class _DuckCameraViewState extends State<DuckCameraView> {
  /// 晚上模式滤镜：增益 1.15 + 偏移 0.15（暗部 0.05→0.21 明显提亮，
  /// 亮部 0.9→1.0 附近不过曝；Skia ColorMatrix 偏移作用于 0..1 值域）。
  static const ColorFilter _nightFilter = ColorFilter.matrix(<double>[
    1.15, 0, 0, 0, 0.15,
    0, 1.15, 0, 0, 0.15,
    0, 0, 1.15, 0, 0.15,
    0, 0, 0, 1, 0,
  ]);

  /// 两次识别的最小间隔（毫秒）：BLE 帧率下限流，兼顾实时性与耗电。
  static const int _minInferIntervalMs = 120;

  StreamSubscription<Uint8List>? _sub;
  Uint8List? _frame;

  /// 最近一次识别结果（坐标为原图像素系，绘制时换算到显示区域）。
  YoloResult? _detect;

  /// 识别不可用时的提示（模型缺失/加载失败）。
  String? _detectNote;

  bool _inferring = false;
  DateTime _lastInfer = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    final stream = widget.ble.cameraFrames;
    if (stream != null) {
      _sub = stream.listen((bytes) {
        if (!mounted) return;
        setState(() => _frame = bytes);
        _maybeDetect(bytes);
      });
    }
    if (widget.detectEnabled) {
      _preload();
    }
  }

  @override
  void didUpdateWidget(DuckCameraView old) {
    super.didUpdateWidget(old);
    if (widget.detectEnabled == old.detectEnabled) return;
    if (widget.detectEnabled) {
      _preload();
    } else {
      setState(() {
        _detect = null;
        _detectNote = null;
      });
    }
  }

  /// 打开开关时先加载模型，尽早给出「模型未导入」提示。
  Future<void> _preload() async {
    await VisionService.instance.ensureLoaded();
    if (!mounted || !widget.detectEnabled) return;
    setState(() => _detectNote = VisionService.instance.error);
  }

  /// 对新帧跑一次识别；忙或未到限流间隔时直接丢帧（实时优先）。
  Future<void> _maybeDetect(Uint8List bytes) async {
    if (!widget.detectEnabled || _inferring) return;
    final now = DateTime.now();
    if (now.difference(_lastInfer).inMilliseconds < _minInferIntervalMs) {
      return;
    }
    _inferring = true;
    _lastInfer = now;
    YoloResult? result;
    try {
      result = await VisionService.instance.detect(bytes);
    } finally {
      _inferring = false;
    }
    if (!mounted || !widget.detectEnabled) return;
    setState(() {
      if (result != null) {
        _detect = result;
        _detectNote = null;
      } else {
        _detect = null;
        _detectNote = VisionService.instance.error ?? '识别不可用';
      }
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final frame = _frame;
    Widget child;
    if (frame != null) {
      Widget image = Image.memory(
        frame,
        fit: BoxFit.contain,
        gaplessPlayback: true,
        width: double.infinity,
        height: double.infinity,
      );
      if (widget.nightMode) {
        image = ColorFiltered(colorFilter: _nightFilter, child: image);
      }
      child = Stack(
        fit: StackFit.expand,
        children: [
          image,
          if (widget.detectEnabled && _detect != null)
            CustomPaint(painter: _DetectOverlayPainter(_detect!)),
          if (widget.detectEnabled && _detectNote != null)
            Positioned(
              top: 6,
              left: 8,
              right: 8,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  _detectNote!,
                  style: const TextStyle(
                    color: Colors.orangeAccent,
                    fontSize: 12,
                  ),
                  textAlign: TextAlign.center,
                ),
              ),
            ),
        ],
      );
    } else {
      child = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.videocam_off, color: Colors.white70, size: 40),
          const SizedBox(height: 8),
          Text(
            widget.ble.hasError
                ? '蓝牙异常，无法接收摄像头画面'
                : widget.ble.isConnected
                    ? '等待经蓝牙传来的 duck 摄像头画面…\n（若长时间无画面，可能摄像头被 Studio 网页占用）'
                    : '蓝牙未连接，无法接收摄像头画面',
            style: const TextStyle(color: Colors.white70),
            textAlign: TextAlign.center,
          ),
        ],
      );
    }
    return Container(
      color: Colors.black,
      alignment: Alignment.center,
      child: child,
    );
  }
}

/// 检测框 + 名称标签：把原图像素坐标的框映射到 BoxFit.contain 的显示区域。
class _DetectOverlayPainter extends CustomPainter {
  const _DetectOverlayPainter(this.result);

  final YoloResult result;

  /// 按类别给不同颜色，便于区分同帧多目标。
  static Color _colorFor(int cls) {
    const palette = <Color>[
      Colors.greenAccent,
      Colors.amberAccent,
      Colors.cyanAccent,
      Colors.pinkAccent,
      Colors.lightGreenAccent,
      Colors.orangeAccent,
      Colors.purpleAccent,
      Colors.tealAccent,
    ];
    return palette[cls % palette.length];
  }

  @override
  void paint(Canvas canvas, Size size) {
    final iw = result.imageSize.width;
    final ih = result.imageSize.height;
    if (iw <= 0 || ih <= 0 || size.isEmpty) return;

    // 与 Image(fit: BoxFit.contain) 一致：等比缩放后居中。
    final scale = math.min(size.width / iw, size.height / ih);
    final ox = (size.width - iw * scale) / 2;
    final oy = (size.height - ih * scale) / 2;

    final stroke = math.max(2.0, size.width / 320);
    final fontSize = math.max(11.0, size.width / 42);
    final labelStyle = TextStyle(
      color: Colors.white,
      fontSize: fontSize,
      fontWeight: FontWeight.w600,
    );

    for (final d in result.detections) {
      final r = Rect.fromLTRB(
        ox + d.box.left * scale,
        oy + d.box.top * scale,
        ox + d.box.right * scale,
        oy + d.box.bottom * scale,
      );
      canvas.drawRect(
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..color = _colorFor(d.classIndex),
      );

      final text =
          '${VisionService.zhLabel(d.label)} ${(d.confidence * 100).round()}%';
      final tp = TextPainter(
        text: TextSpan(text: text, style: labelStyle),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout();
      final chipW = math.min(tp.width + 8, size.width);
      final chipH = tp.height + 4;
      var chipTop = r.top - chipH;
      if (chipTop < 0) {
        // 顶到画面上沿了，改放框内顶部。
        chipTop = math.min(r.top + 2.0, math.max(0.0, size.height - chipH));
      }
      final chipLeft = math.max(
        0.0,
        math.min(r.left, size.width - chipW),
      );
      final chipRect = Rect.fromLTWH(chipLeft, chipTop, chipW, chipH);
      canvas.drawRRect(
        RRect.fromRectAndRadius(chipRect, const Radius.circular(3)),
        Paint()..color = Colors.black87,
      );
      tp.paint(canvas, Offset(chipRect.left + 4, chipRect.top + 2));
    }
  }

  @override
  bool shouldRepaint(_DetectOverlayPainter old) => old.result != result;
}
