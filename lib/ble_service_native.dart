import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import 'ble_service_api.dart';

/// 自动使用手机当前蓝牙连接 duck-db21：
/// - 文字经 NUS RX 发给 227 扬声器
///
/// 不再自动开启 NUS TX 通知（BLE 视频流）：duck-camera.service 会因此长期占用
/// /dev/video0，导致 Studio `/#/camera` 的 mediad WebRTC 采集报设备忙。
class BleSpeakerServiceImpl implements BleSpeakerService {
  static const String nusService = '6e400001-b5a3-f393-e0a9-e50e24dcca9e';
  static const String nusRx = '6e400002-b5a3-f393-e0a9-e50e24dcca9e';
  static const String duckName = 'duck-db21';

  BluetoothDevice? _device;
  BluetoothCharacteristic? _rx;
  final StreamController<Uint8List> _frames = StreamController<Uint8List>.broadcast();

  String _status = '蓝牙检测中…';
  bool _hasError = false;

  @override
  String get status => _status;

  @override
  bool get isConnected => _device != null && _rx != null;

  @override
  bool get hasError => _hasError;

  @override
  Stream<Uint8List> get cameraFrames => _frames.stream;

  Future<BluetoothCharacteristic?> _findNusRx(BluetoothDevice device) async {
    final services = await device.discoverServices();
    for (final s in services) {
      if (s.uuid.toString().toLowerCase() != nusService) continue;
      for (final c in s.characteristics) {
        if (c.uuid.toString().toLowerCase() == nusRx) return c;
      }
    }
    return null;
  }

  Future<void> _bind(BluetoothDevice device) async {
    final rx = await _findNusRx(device);
    if (rx == null) return;
    _device = device;
    _rx = rx;
    _hasError = false;
    _status = '蓝牙已连接：$duckName（正常，语音经蓝牙传输）';
  }

  @override
  Future<void> connect() async {
    if (isConnected) return;
    _hasError = false;
    _status = '蓝牙检测中…';

    try {
      final connected = FlutterBluePlus.connectedDevices;
      for (final dev in connected) {
        if (dev.platformName.contains('duck')) {
          await _bind(dev);
          if (isConnected) return;
        }
      }

      final others = connected
          .map((d) => d.platformName.isNotEmpty ? d.platformName : d.remoteId.str)
          .where((n) => !n.contains('duck'))
          .toList();
      if (others.isNotEmpty) {
        _hasError = true;
        _status = '蓝牙异常：手机当前连接的是 ${others.join('、')}，请改连 $duckName';
      }

      await FlutterBluePlus.startScan(
        withKeywords: ['duck'],
        timeout: const Duration(seconds: 8),
      );
      BluetoothDevice? found;
      final completer = Completer<void>();
      late StreamSubscription<List<ScanResult>> sub;
      sub = FlutterBluePlus.scanResults.listen((results) {
        for (final r in results) {
          final name = r.device.platformName;
          final advName = r.advertisementData.advName;
          if (name.contains('duck') || advName.contains('duck')) {
            found = r.device;
            break;
          }
        }
        if (found != null && !completer.isCompleted) completer.complete();
      });
      await completer.future.timeout(const Duration(seconds: 10));
      await sub.cancel();
      await FlutterBluePlus.stopScan();

      final device = found;
      if (device == null) {
        _hasError = true;
        _status = '蓝牙异常：未发现 $duckName（请在手机系统蓝牙中连接 duck）';
        return;
      }

      await device.connect(
        license: License.nonprofit,
        timeout: const Duration(seconds: 10),
        autoConnect: false,
      );
      await _bind(device);
      if (!isConnected) {
        _hasError = true;
        _status = '蓝牙异常：已连 ${device.platformName} 但未找到语音服务（检查 227 ble-tts）';
        await device.disconnect();
      }
    } catch (e) {
      _hasError = true;
      _status = '蓝牙异常：$e';
    }
  }

  @override
  Future<bool> sendText(String text) async {
    if (!isConnected) await connect();
    final rx = _rx;
    if (rx == null) return false;

    try {
      final bytes = utf8.encode(text);
      const chunkSize = 180;
      for (var i = 0; i < bytes.length; i += chunkSize) {
        final end = (i + chunkSize < bytes.length) ? i + chunkSize : bytes.length;
        await rx.write(bytes.sublist(i, end), withoutResponse: true);
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      return true;
    } catch (e) {
      _hasError = true;
      _status = '蓝牙异常：发送失败 $e';
      return false;
    }
  }
}
