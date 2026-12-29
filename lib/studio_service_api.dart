import 'dart:async';

/// 227 上 Studio / WebRTC 摄像头页面的地址与登录信息。
class StudioConfig {
  static const String host = '192.168.1.188';
  static const int port = 8000;
  static const String password = 'michel';
  static const String baseUrl = 'http://$host:$port';
  static const String cameraPageUrl = '$baseUrl/#/camera';
  static const String wsUrl = 'ws://$host:$port/ws';
}

/// 通过 Studio 的 WebSocket 遥控鸭子（四个方向键）。
abstract class StudioService {
  String get status;
  bool get connected;

  /// 登录 Studio 并返回会话 cookie 值（供 WebView 注入，自动登录摄像头页）。
  Future<String?> getToken();

  /// 建立 WebSocket 连接并进入手柄遥控区。
  Future<void> connect();

  /// 开始走路（robot.enable on）；成功或已可走返回 null，否则返回原因。
  Future<String?> startWalk();

  /// 按住方向键：以 10 Hz 持续发送速度指令。
  Future<void> startMove({double vx = 0, double vy = 0, double vyaw = 0});

  /// 松开方向键：发送停止。
  void stopMove();

  Future<void> disconnect();

  Stream<String> get messages;

  void dispose();
}
