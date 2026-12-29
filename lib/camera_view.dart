import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:http/http.dart' as http;

/// 轮询 227 摄像头 JPEG 快照（/snapshot），在 App 内显示 duck 实时画面。
class DuckCameraView extends StatefulWidget {
  const DuckCameraView({super.key});

  static const String snapshotUrl = 'http://192.168.1.227:8082/snapshot';

  @override
  State<DuckCameraView> createState() => _DuckCameraViewState();
}

class _DuckCameraViewState extends State<DuckCameraView> {
  Timer? _timer;
  Uint8List? _image;
  String? _error;
  bool _fetching = false;

  @override
  void initState() {
    super.initState();
    _fetch();
    _timer = Timer.periodic(const Duration(milliseconds: 250), (_) => _fetch());
  }

  Future<void> _fetch() async {
    if (_fetching || !mounted) return;
    _fetching = true;
    try {
      final resp = await http
          .get(Uri.parse(DuckCameraView.snapshotUrl))
          .timeout(const Duration(seconds: 3));
      if (!mounted) return;
      if (resp.statusCode == 200 && resp.bodyBytes.isNotEmpty) {
        setState(() {
          _image = resp.bodyBytes;
          _error = null;
        });
      } else {
        setState(() => _error = '摄像头暂不可用（HTTP ${resp.statusCode}）');
      }
    } catch (e) {
      if (mounted) setState(() => _error = '摄像头连接失败：$e');
    } finally {
      _fetching = false;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final img = _image;
    return Container(
      color: Colors.black,
      alignment: Alignment.center,
      child: img != null
          ? Image.memory(
              img,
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
                  _error ?? '正在连接 duck 摄像头…',
                  style: const TextStyle(color: Colors.white70),
                  textAlign: TextAlign.center,
                ),
              ],
            ),
    );
  }
}
