import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'ble_service_api.dart';

/// 经手机蓝牙（BLE NUS TX）接收 duck 摄像头 JPEG 帧并显示。
class DuckCameraView extends StatefulWidget {
  const DuckCameraView({super.key, required this.ble});

  final BleSpeakerService ble;

  @override
  State<DuckCameraView> createState() => _DuckCameraViewState();
}

class _DuckCameraViewState extends State<DuckCameraView> {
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
    return Container(
      color: Colors.black,
      alignment: Alignment.center,
      child: frame != null
          ? Image.memory(
              frame,
              fit: BoxFit.contain,
              gaplessPlayback: true,
              width: double.infinity,
              height: double.infinity,
            )
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.videocam_off, color: Colors.white70, size: 40),
                const SizedBox(height: 8),
                Text(
                  widget.ble.hasError
                      ? '蓝牙异常，无法接收摄像头画面'
                      : '等待经蓝牙传来的 duck 摄像头画面…',
                  style: const TextStyle(color: Colors.white70),
                  textAlign: TextAlign.center,
                ),
              ],
            ),
    );
  }
}
