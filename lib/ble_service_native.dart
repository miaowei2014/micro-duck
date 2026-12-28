import 'dart:async';
import 'dart:convert';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import 'ble_service_api.dart';

/// 通过 BLE Nordic UART Service 把文字发到 duck 227，由其 Piper TTS 从扬声器播放。
class BleSpeakerServiceImpl implements BleSpeakerService {
  static const String nusService = '6e400001-b5a3-f393-e0a9-e50e24dcca9e';
  static const String nusRx = '6e400002-b5a3-f393-e0a9-e50e24dcca9e';
  static const String duckName = 'duck-db21';

  BluetoothDevice? _device;
  BluetoothCharacteristic? _rx;
  String _status = '蓝牙未连接（点「连接蓝牙」连接 duck-db21）';

  @override
  String get status => _status;

  @override
  bool get isConnected => _device != null && _rx != null;

  @override
  Future<void> connect() async {
    if (isConnected) return;
    _status = '正在扫描 duck-db21…';
    try {
      await FlutterBluePlus.startScan(
        withKeywords: ['duck'],
        timeout: const Duration(seconds: 10),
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
      await completer.future.timeout(const Duration(seconds: 12));
      await sub.cancel();
      await FlutterBluePlus.stopScan();

      final device = found;
      if (device == null) {
        _status = '未找到 duck-db21（确认 227 开机且蓝牙已开）';
        return;
      }

      _status = '已发现 ${device.platformName}，正在连接…';
      await device.connect(
        license: License.nonprofit,
        timeout: const Duration(seconds: 12),
        autoConnect: false,
      );
      final services = await device.discoverServices();
      BluetoothCharacteristic? rx;
      for (final s in services) {
        if (s.uuid.toString().toLowerCase() == nusService) {
          for (final c in s.characteristics) {
            if (c.uuid.toString().toLowerCase() == nusRx) {
              rx = c;
              break;
            }
          }
        }
      }
      if (rx == null) {
        _status = '已连接但未找到 NUS 语音服务（请检查 227 ble-tts.service）';
        await device.disconnect();
        return;
      }

      _device = device;
      _rx = rx;
      _status = '蓝牙已连接：${device.platformName} → duck 扬声器';
    } catch (e) {
      _status = '蓝牙连接失败：$e';
    }
  }

  @override
  Future<bool> sendText(String text) async {
    if (!isConnected) {
      await connect();
    }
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
      _status = '已通过蓝牙发送给 duck（${bytes.length} 字节）';
      return true;
    } catch (e) {
      _status = '蓝牙发送失败：$e';
      return false;
    }
  }
}
