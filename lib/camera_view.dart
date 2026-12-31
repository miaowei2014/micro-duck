import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'ble_service_api.dart';

/// 经手机蓝牙（BLE NUS TX）接收 duck 摄像头 JPEG 帧并显示。
class DuckCameraView extends StatefulWidget {
  const DuckCameraView({super.key, required this.ble, this.nightMode = false});

  final BleSpeakerService ble;

  /// 晚上模式：提亮滤镜（暗部提升、亮部轻微增益），白天模式为原始画面。
  final bool nightMode;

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

  StreamSubscription<Uint8List>? _sub;
  Uint8List? _frame;

  @override
  void initState() {
    super.initState();
    final stream = widget.ble.cameraFrames;
    if (stream != null) {
      _sub = stream.listen((bytes) {
        if (mounted) {
          setState(() => _frame = bytes);
        }
      });
    }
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
      child = Image.memory(
        frame,
        fit: BoxFit.contain,
        gaplessPlayback: true,
        width: double.infinity,
        height: double.infinity,
      );
      if (widget.nightMode) {
        child = ColorFiltered(colorFilter: _nightFilter, child: child);
      }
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
