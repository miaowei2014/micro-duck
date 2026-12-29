import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import 'ble_service_api.dart';

/// 自动使用手机当前蓝牙连接 duck-db21：
/// - 文字经 NUS RX 发给 227 扬声器
/// - 摄像头 JPEG 帧经 NUS TX 通知回传到 App
class BleSpeakerServiceImpl implements BleSpeakerService {
  static const String nusService = '6e400001-b5a3-f393-e0a9-e50e24dcca9e';
  static const String nusRx = '6e400002-b5a3-f393-e0a9-e50e24dcca9e';
  static const String nusTx = '6e400003-b5a3-f393-e0a9-e50e24dcca9e';
  static const String duckName = 'duck-db21';

  BluetoothDevice? _device;
  BluetoothCharacteristic? _rx;
  StreamSubscription<List<int>>? _notifySub;
  final StreamController<Uint8List> _frames = StreamController<Uint8List>.broadcast();
  final List<int> _jpegBuf = <int>[];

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

  Future<({BluetoothCharacteristic? rx, BluetoothCharacteristic? tx})> _findNus(
      BluetoothDevice device) async {
    final services = await device.discoverServices();
    BluetoothCharacteristic? rx;
    BluetoothCharacteristic? tx;
    for (final s in services) {
      if (s.uuid.toString().toLowerCase() == nusService) {
        for (final c in s.characteristics) {
          final u = c.uuid.toString().toLowerCase();
          if (u == nusRx) rx = c;
          if (u == nusTx) tx = c;
        }
      }
    }
    return (rx: rx, tx: tx);
  }

  Future<void> _startVideo(BluetoothCharacteristic tx) async {
    try {
      if (!tx.isNotifying) {
        await tx.setNotifyValue(true);
      }
      await _notifySub?.cancel();
      _jpegBuf.clear();
      _notifySub = tx.onValueReceived.listen((chunk) {
        _jpegBuf.addAll(chunk);
        // JPEG: SOI FFD8 ... EOI FFD9
        final len = _jpegBuf.length;
        if (len > 2 && _jpegBuf[0] == 0xFF && _jpegBuf[1] == 0xD8) {
          for (var i = 3; i < len; i++) {
            if (_jpegBuf[i - 1] == 0xFF && _jpegBuf[i] == 0xD9) {
              final frame = Uint8List.fromList(_jpegBuf.sublist(0, i + 1));
              _jpegBuf.clear();
              if (!_frames.isClosed) _frames.add(frame);
              break;
            }
          }
        }
        if (_jpegBuf.length > 65536) _jpegBuf.clear();
      });
    } catch (e) {
      debugPrint('[duck-ctl] BLE video notify failed: $e');
    }
  }

  Future<void> _bind(BluetoothDevice device) async {
    final chrs = await _findNus(device);
    if (chrs.rx == null) return;
    _device = device;
    _rx = chrs.rx;
    _hasError = false;
    _status = '蓝牙已连接：$duckName（正常，语音/视频经蓝牙传输）';
    if (chrs.tx != null) await _startVideo(chrs.tx!);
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
