import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import 'ble_service_api.dart';

/// 蓝牙连接与 NUS 文本发送：
/// - 支持扫描当前可见 BLE 设备、选择目标设备、快速连接目标设备
/// - 文字经 NUS RX 发给 duck 扬声器
///
/// 不自动开启 NUS TX 通知（BLE 视频流）：duck-camera.service 会因此长期占用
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
  BleDeviceInfo? _targetDevice;

  @override
  String get status => _status;

  @override
  bool get isConnected => _device != null && _rx != null;

  @override
  bool get hasError => _hasError;

  @override
  Stream<Uint8List> get cameraFrames => _frames.stream;

  @override
  BleDeviceInfo? get targetDevice => _targetDevice;

  @override
  void setTargetDevice(BleDeviceInfo device) {
    _targetDevice = device;
    if (!isConnected) {
      _status = '已选择蓝牙：${device.name}';
    }
  }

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

  Future<void> _bind(BluetoothDevice device, String displayName) async {
    final name = displayName.trim().isEmpty
        ? (device.platformName.isNotEmpty ? device.platformName : duckName)
        : displayName.trim();
    final rx = await _findNusRx(device);
    if (rx == null) return;
    _device = device;
    _rx = rx;
    _hasError = false;
    _targetDevice = BleDeviceInfo(id: device.remoteId.str, name: name);
    _status = '蓝牙已连接：$name（正常，语音经蓝牙传输）';
  }

  @override
  Future<List<BleDeviceInfo>> scanDevices({
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final found = <String, BleDeviceInfo>{};
    StreamSubscription<List<ScanResult>>? sub;
    try {
      try {
        await FlutterBluePlus.stopScan();
      } catch (_) {
        // 没有正在扫描时忽略
      }
      sub = FlutterBluePlus.scanResults.listen((results) {
        for (final r in results) {
          final platformName = r.device.platformName.trim();
          final advName = r.advertisementData.advName.trim();
          final name = platformName.isNotEmpty ? platformName : advName;
          final id = r.device.remoteId.str;
          final existing = found[id];
          final info = BleDeviceInfo(
            id: id,
            name: name.isNotEmpty ? name : id,
            rssi: r.rssi,
          );
          if (existing == null || r.rssi > existing.rssi) {
            found[id] = info;
          }
        }
      });
      await FlutterBluePlus.startScan(timeout: timeout);
      await Future<void>.delayed(timeout + const Duration(milliseconds: 600));
      await FlutterBluePlus.stopScan();
    } catch (e) {
      _hasError = true;
      _status = '蓝牙异常：扫描失败 $e';
      rethrow;
    } finally {
      await sub?.cancel();
    }
    final devices = found.values.toList()
      ..sort((a, b) => b.rssi.compareTo(a.rssi));
    return devices;
  }

  Future<bool> _connectAndBind(BluetoothDevice device, String displayName) async {
    try {
      if (!device.isConnected) {
        await device.connect(
          license: License.nonprofit,
          timeout: const Duration(seconds: 10),
          autoConnect: false,
        );
      }
      await _bind(device, displayName);
      if (isConnected) return true;
      _hasError = true;
      _status = '蓝牙异常：已连 $displayName 但未找到语音服务（检查 ble-tts NUS 服务）';
      try {
        await device.disconnect();
      } catch (_) {
        // 忽略断开异常
      }
      return false;
    } catch (e) {
      _hasError = true;
      _status = '蓝牙异常：连接 $displayName 失败 $e';
      return false;
    }
  }

  @override
  Future<bool> connectTo(BleDeviceInfo device) async {
    _targetDevice = device;
    _hasError = false;
    _status = '蓝牙连接中：${device.name}…';
    final target = BluetoothDevice.fromId(device.id);
    return _connectAndBind(target, device.name);
  }

  @override
  Future<void> connect() async {
    if (isConnected) return;
    final selected = _targetDevice;
    if (selected != null) {
      await connectTo(selected);
      return;
    }
    _hasError = false;
    _status = '蓝牙检测中…';
    try {
      final connected = FlutterBluePlus.connectedDevices;
      for (final dev in connected) {
        final name = dev.platformName.isNotEmpty ? dev.platformName : duckName;
        if (name.toLowerCase().contains('duck')) {
          if (await _connectAndBind(dev, name)) return;
        }
      }

      final devices = await scanDevices(timeout: const Duration(seconds: 6));
      BleDeviceInfo? duck;
      for (final d in devices) {
        if (d.name.toLowerCase().contains('duck')) {
          duck = d;
          break;
        }
      }
      if (duck == null) {
        _hasError = true;
        _status = '蓝牙异常：未发现 duck 设备（可点「扫描」手动选择）';
        return;
      }
      _targetDevice = duck;
      await connectTo(duck);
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
