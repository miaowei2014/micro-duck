import 'dart:typed_data';

abstract class BleSpeakerService {
  Future<void> connect();
  Future<bool> sendText(String text);
  String get status;
  bool get isConnected;
  bool get hasError;
  /// 经 BLE NUS TX 传来的 duck 摄像头 JPEG 帧（每帧以 FFD8...FFD9 界定）
  Stream<Uint8List>? get cameraFrames;
}
