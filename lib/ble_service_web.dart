import 'dart:typed_data';

import 'ble_service_api.dart';

/// Web 端无法使用手机 BLE GATT 连接，仅保留占位。
class BleSpeakerServiceImpl implements BleSpeakerService {
  final String _status = '蓝牙异常：Web 端不支持 BLE，请使用 iOS App 连接 duck';
  BleDeviceInfo? _target;

  @override
  String get status => _status;

  @override
  bool get isConnected => false;

  @override
  bool get hasError => true;

  @override
  Stream<Uint8List>? get cameraFrames => null;

  @override
  BleDeviceInfo? get targetDevice => _target;

  @override
  void setTargetDevice(BleDeviceInfo device) {
    _target = device;
  }

  @override
  Future<List<BleDeviceInfo>> scanDevices({
    Duration timeout = const Duration(seconds: 6),
  }) async =>
      <BleDeviceInfo>[];

  @override
  Future<bool> connectTo(BleDeviceInfo device) async => false;

  @override
  Future<void> connect() async {}

  @override
  Future<bool> sendText(String text) async => false;

  @override
  Future<bool> sendAudioPcm(Uint8List pcmS16le, int sampleRate) async => false;

  @override
  Future<bool> setCameraStreaming(bool enable) async => false;
}
