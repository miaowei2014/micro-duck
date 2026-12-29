import 'dart:async';

import 'studio_service_api.dart';

/// Web 端占位：不支持原生 WebSocket 遥控。
class StudioServiceImpl implements StudioService {
  final StreamController<String> _messages = StreamController<String>.broadcast();

  @override
  String get status => 'Web 端不支持方向遥控';

  @override
  bool get connected => false;

  @override
  Stream<String> get messages => _messages.stream;

  @override
  Future<String?> getToken() async => null;

  @override
  Future<void> connect() async {}

  @override
  Future<String?> startWalk() async => 'Web 端不支持方向遥控';

  @override
  Future<void> startMove({double vx = 0, double vy = 0, double vyaw = 0}) async {}

  @override
  void stopMove() {}

  @override
  Future<void> disconnect() async {}

  @override
  void dispose() {
    if (!_messages.isClosed) _messages.close();
  }
}
