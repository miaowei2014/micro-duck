import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import 'adpcm.dart';
import 'ble_service_api.dart';

/// 蓝牙连接与 NUS 文本发送：
/// - 支持扫描当前可见 BLE 设备、选择目标设备、快速连接目标设备
/// - 文字经 NUS RX 发给 duck 扬声器
/// - [setCameraStreaming] 开启 NUS TX 通知接收摄像头 JPEG 帧（BLE 视频），
///   只在视频模式期间开启（duck-camera 供帧时会占用 /dev/video0）。
class BleSpeakerServiceImpl implements BleSpeakerService {
  static const String nusService = '6e400001-b5a3-f393-e0a9-e50e24dcca9e';
  static const String nusRx = '6e400002-b5a3-f393-e0a9-e50e24dcca9e';
  static const String nusTx = '6e400003-b5a3-f393-e0a9-e50e24dcca9e';
  static const String duckName = 'duck-db21';

  /// JPEG 帧缓冲上限：单帧 240x180 q45 约 4-8 KB，留足余量防异常增长。
  static const int _maxFrameBuf = 512 * 1024;

  BluetoothDevice? _device;
  BluetoothCharacteristic? _rx;
  BluetoothCharacteristic? _tx;
  StreamSubscription<List<int>>? _txSub;
  final List<int> _frameBuf = <int>[];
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

  @override
  Future<bool> sendAudioPcm(Uint8List pcmS16le, int sampleRate) async {
    if (!isConnected) await connect();
    final rx = _rx;
    if (rx == null) return false;
    if (pcmS16le.isEmpty || sampleRate <= 0) return false;
    try {
      // 压缩：IMA ADPCM 4bit（16k S16 = 32KB/s → 8KB/s）。iOS BLE
      // withoutResponse 实测只有 ~16.5KB/s，不压缩播放必断续。
      final adpcm = ImaAdpcmEncoder().encode(pcmS16le);

      // START 帧：0xA5 01 [rate u32 LE] [channels u8] [codec u8]
      // codec: 0 = PCM S16_LE（旧版，缺省），1 = IMA ADPCM 4bit。
      final start = Uint8List(8);
      start[0] = 0xA5;
      start[1] = 0x01;
      start[2] = sampleRate & 0xFF;
      start[3] = (sampleRate >> 8) & 0xFF;
      start[4] = (sampleRate >> 16) & 0xFF;
      start[5] = (sampleRate >> 24) & 0xFF;
      start[6] = 1; // mono
      start[7] = 1; // codec: IMA ADPCM
      await rx.write(start, withoutResponse: true);

      // DATA 帧：0xA5 02 + ≤178 字节。
      // 180 字节整帧 ≤ iOS 协商的 ATT MTU 185-3。
      const payloadSize = 178;
      for (var i = 0; i < adpcm.length; i += payloadSize) {
        final end = (i + payloadSize < adpcm.length)
            ? i + payloadSize
            : adpcm.length;
        final frame = Uint8List(2 + (end - i));
        frame[0] = 0xA5;
        frame[1] = 0x02;
        frame.setRange(2, frame.length, adpcm, i);
        await rx.write(frame, withoutResponse: true);
        // 少量让出事件循环；ADPCM 仅需 8 KB/s，链路 16.5 KB/s 有 2 倍余量。
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }

      // END 帧：0xA5 03
      await rx.write(Uint8List.fromList(const [0xA5, 0x03]),
          withoutResponse: true);
      return true;
    } catch (e) {
      _hasError = true;
      _status = '蓝牙异常：语音流发送失败 $e';
      return false;
    }
  }

  @override
  Future<bool> setCameraStreaming(bool enable) async {
    if (!enable) {
      await _stopCameraStreaming();
      return true;
    }
    if (!isConnected) await connect();
    final device = _device;
    if (device == null) return false;
    try {
      // 发现 NUS TX 特征（与 RX 同服务）。
      BluetoothCharacteristic? tx;
      final services = await device.discoverServices();
      for (final s in services) {
        if (s.uuid.toString().toLowerCase() != nusService) continue;
        for (final c in s.characteristics) {
          if (c.uuid.toString().toLowerCase() == nusTx) {
            tx = c;
            break;
          }
        }
        if (tx != null) break;
      }
      if (tx == null) {
        _hasError = true;
        _status = '蓝牙异常：未找到视频服务（NUS TX 特征）';
        return false;
      }
      await _stopCameraStreaming();
      _tx = tx;
      _frameBuf.clear();
      await tx.setNotifyValue(true);
      _txSub = tx.onValueReceived.listen(
        _onTxChunk,
        onError: (Object e) {
          debugPrint('[duck-ctl] camera notify error: $e');
        },
      );
      return true;
    } catch (e) {
      _hasError = true;
      _status = '蓝牙异常：开启视频流失败 $e';
      await _stopCameraStreaming();
      return false;
    }
  }

  Future<void> _stopCameraStreaming() async {
    await _txSub?.cancel();
    _txSub = null;
    final tx = _tx;
    _tx = null;
    _frameBuf.clear();
    if (tx != null) {
      try {
        await tx.setNotifyValue(false);
      } catch (_) {
        // 断连时关闭通知失败可忽略
      }
    }
  }

  /// NUS TX notify 分块（duck 端 170B/块）→ 按 FFD8...FFD9 重组完整 JPEG。
  /// JPEG 熵编码中 0xFF 必须 stuffing（FF00），故 FFD8/FFD9 不会误匹配。
  void _onTxChunk(List<int> data) {
    final buf = _frameBuf;
    buf.addAll(data);
    if (buf.length > _maxFrameBuf) {
      // 无完整帧（起始丢失或链路错乱）：丢弃重来。
      buf.clear();
      return;
    }
    while (true) {
      var start = -1;
      for (var i = 0; i + 1 < buf.length; i++) {
        if (buf[i] == 0xFF && buf[i + 1] == 0xD8) {
          start = i;
          break;
        }
      }
      if (start < 0) {
        buf.clear(); // 没有帧起始，残留字节无用
        return;
      }
      if (start > 0) buf.removeRange(0, start);
      var end = -1;
      for (var i = 2; i + 1 < buf.length; i++) {
        if (buf[i] == 0xFF && buf[i + 1] == 0xD9) {
          end = i + 2;
          break;
        }
      }
      if (end < 0) return; // 帧未收齐，等下一个 notify
      final frame = Uint8List.fromList(buf.sublist(0, end));
      buf.removeRange(0, end);
      if (_frames.hasListener) _frames.add(frame);
    }
  }
}
