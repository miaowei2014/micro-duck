import 'dart:async';
import 'dart:convert';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import 'ble_service_api.dart';

/// 自动使用手机当前蓝牙连接 duck-db21，通过 BLE NUS 把文字发给 227 扬声器。
class BleSpeakerServiceImpl implements BleSpeakerService {
  static const String nusService = '6e400001-b5a3-f393-e0a9-e50e24dcca9e';
  static const String nusRx = '6e400002-b5a3-f393-e0a9-e50e24dcca9e';
  static const String duckName = 'duck-db21';

  BluetoothDevice? _device;
  BluetoothCharacteristic? _rx;
  String _status = '蓝牙检测中…';
  bool _hasError = false;

  @override
  String get status => _status;

  @override
  bool get isConnected => _device != null && _rx != null;

  @override
  bool get hasError => _hasError;

  Future<BluetoothCharacteristic?> _findNus(BluetoothDevice device) async {
    final services = await device.discoverServices();
    for (final s in services) {
      if (s.uuid.toString().toLowerCase() == nusService) {
        for (final c in s.characteristics) {
          if (c.uuid.toString().toLowerCase() == nusRx) return c;
        }
      }
    }
    return null;
  }

  @override
  Future<void> connect() async {
    if (isConnected) return;
    _hasError = false;
    _status = '蓝牙检测中…';

    try {
      // 1) 先看手机已连接的 BLE 设备是否包含 duck-db21
      final connected = FlutterBluePlus.connectedDevices;
      for (final dev in connected) {
        final name = dev.platformName;
        if (name.contains('duck')) {
          final rx = await _findNus(dev);
          if (rx != null) {
            _device = dev;
            _rx = rx;
            _hasError = false;
            _status = '蓝牙已连接：$duckName（正常，语音将由 duck 扬声器输出）';
            return;
          }
        }
      }

      // 2) 手机连了别的蓝牙设备但没连 duck-db21 → 状态异常
      final others = connected
          .map((d) => d.platformName.isNotEmpty ? d.platformName : d.remoteId.str)
          .where((n) => !n.contains('duck'))
          .toList();
      if (others.isNotEmpty) {
        _hasError = true;
        _status = '蓝牙异常：手机当前连接的是 ${others.join('、')}，请改连 $duckName';
      }

      // 3) 自动扫描并连接 duck-db21（无需用户点按钮）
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
      final rx = await _findNus(device);
      if (rx == null) {
        _hasError = true;
        _status = '蓝牙异常：已连 ${device.platformName} 但未找到语音服务（检查 227 ble-tts）';
        await device.disconnect();
        return;
      }

      _device = device;
      _rx = rx;
      _hasError = false;
      _status = '蓝牙已连接：$duckName（正常，语音将由 duck 扬声器输出）';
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
