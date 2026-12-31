import 'dart:typed_data';

class BleDeviceInfo {
  final String id;
  final String name;
  final int rssi;

  const BleDeviceInfo({
    required this.id,
    required this.name,
    this.rssi = -127,
  });
}

abstract class BleSpeakerService {
  Future<void> connect();
  Future<bool> sendText(String text);

  /// 把手机端 TTS 合成的 PCM（S16_LE 单声道、[sampleRate] Hz）以 0xA5 二进制帧
  /// 经 NUS RX 流式发给 duck 播放（帧协议见 ble_tts_server.py）。
  Future<bool> sendAudioPcm(Uint8List pcmS16le, int sampleRate);

  String get status;
  bool get isConnected;
  bool get hasError;
  /// 经 BLE NUS TX 传来的 duck 摄像头 JPEG 帧（每帧以 FFD8...FFD9 界定）。
  /// 需先 [setCameraStreaming] 开启通知才会产生数据。
  Stream<Uint8List>? get cameraFrames;

  /// 开启/关闭 BLE 视频流（NUS TX 通知）。开启后 duck-camera 会持续供帧；
  /// 离开视频模式务必关闭，否则 duck-camera 长期占用 /dev/video0，
  /// Studio WebRTC 摄像头会报设备忙。未连接时开启会先尝试连接。
  Future<bool> setCameraStreaming(bool enable);

  /// 当前选中的目标蓝牙设备。
  BleDeviceInfo? get targetDevice;
  void setTargetDevice(BleDeviceInfo device);

  /// 扫描当前可见的 BLE 设备（用于扫描选择窗口）。
  Future<List<BleDeviceInfo>> scanDevices({Duration timeout});

  /// 连接指定蓝牙设备并绑定 NUS 服务；成功返回 true。
  Future<bool> connectTo(BleDeviceInfo device);
}
