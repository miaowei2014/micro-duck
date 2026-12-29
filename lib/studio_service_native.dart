import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'studio_service_api.dart';

/// iOS/Android 原生实现：HTTP 登录拿 cookie，再用 dart:io WebSocket 连 Studio /ws。
class StudioServiceImpl implements StudioService {
  WebSocket? _ws;
  String? _token;
  Timer? _heartbeatTimer;
  Timer? _moveTimer;
  Timer? _reconnectTimer;
  final Map<String, Completer<Map<String, dynamic>>> _pending = {};
  final Set<String> _moveCmdIds = {};
  final StreamController<String> _messages = StreamController<String>.broadcast();

  String _status = '方向控制未连接';
  bool _wantConnected = false;
  Future<void>? _connectFuture;
  bool _disposed = false;
  bool _walkRequested = false;
  int _moveEpoch = 0;
  double _vx = 0, _vy = 0, _vyaw = 0;

  int _seq = 0;
  int _cmdSeq = 0;
  int _hbSeq = 0;
  String _lastMessage = '';
  DateTime _lastMessageAt = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  String get status => _status;

  @override
  bool get connected => _ws != null;

  @override
  Stream<String> get messages => _messages.stream;

  void _setStatus(String value) {
    _status = value;
    debugPrint('[duck-ctl] studio: $value');
  }

  void _emit(String message) {
    final now = DateTime.now();
    if (message == _lastMessage && now.difference(_lastMessageAt).inSeconds < 3) return;
    _lastMessage = message;
    _lastMessageAt = now;
    debugPrint('[duck-ctl] studio message: $message');
    if (!_messages.isClosed) _messages.add(message);
  }

  int _nextSeq() => ++_seq;

  @override
  Future<String?> getToken() async {
    if (_token != null) return _token;
    try {
      final resp = await http
          .post(
            Uri.parse('${StudioConfig.baseUrl}/api/login'),
            headers: {
              'Content-Type': 'application/json',
              'Origin': StudioConfig.baseUrl,
            },
            body: jsonEncode({'password': StudioConfig.password, 'remember': true}),
          )
          .timeout(const Duration(seconds: 5));
      if (resp.statusCode == 200) {
        final cookie = resp.headers['set-cookie'] ?? '';
        final match = RegExp(r'studio_session=([^;]+)').firstMatch(cookie);
        final token = match?.group(1);
        if (token != null && token.isNotEmpty) {
          _token = token;
          return token;
        }
      }
      _emit('Studio 登录失败（HTTP ${resp.statusCode}）');
    } catch (e) {
      debugPrint('[duck-ctl] studio login error: $e');
      _emit('Studio 登录失败：$e');
    }
    return null;
  }

  @override
  Future<void> connect() {
    if (_disposed) return Future.value();
    _wantConnected = true;
    if (_ws != null) return Future.value();
    final existing = _connectFuture;
    if (existing != null) return existing;
    final future = _connectOnce();
    _connectFuture = future;
    return future.whenComplete(() {
      if (identical(_connectFuture, future)) _connectFuture = null;
    });
  }

  Future<void> _connectOnce() async {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    try {
      final token = await getToken();
      if (token == null) {
        _setStatus('Studio 登录失败，无法连接方向控制');
        _scheduleReconnect();
        return;
      }
      final ws = await WebSocket.connect(
        StudioConfig.wsUrl,
        headers: {
          'Origin': StudioConfig.baseUrl,
          'Cookie': 'studio_session=$token',
        },
      ).timeout(const Duration(seconds: 5));
      if (_disposed || !_wantConnected) {
        await ws.close();
        return;
      }
      _ws = ws;
      _setStatus('方向控制已连接');
      ws.listen(
        _onMessage,
        onDone: _onDone,
        onError: (_) => _onDone(),
        cancelOnError: true,
      );
      _heartbeatTimer?.cancel();
      _heartbeatTimer = Timer.periodic(
        const Duration(seconds: 1),
        (_) => _heartbeat(),
      );
      _heartbeat();
      await _cmd('pad.op', {'op': 'drive', 'open': true, 'seq': _nextSeq()});
      await _cmd('pad.op', {'op': 'mode', 'mode': 'drive', 'seq': _nextSeq()});
    } catch (e) {
      debugPrint('[duck-ctl] studio connect error: $e');
      _setStatus('方向控制连接失败：$e');
      _emit('方向控制连接失败');
      _scheduleReconnect();
    }
  }

  void _scheduleReconnect() {
    if (_disposed || !_wantConnected || _reconnectTimer != null) return;
    _reconnectTimer = Timer(const Duration(seconds: 3), () {
      _reconnectTimer = null;
      if (!_disposed && _wantConnected && _ws == null) connect();
    });
  }

  void _onDone() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _stopMoveTimer();
    _ws = null;
    _failPending('和 Studio 的连接断了');
    if (_disposed || !_wantConnected) return;
    _setStatus('方向控制断开，重连中…');
    _scheduleReconnect();
  }

  void _failPending(String reason) {
    for (final c in _pending.values) {
      if (!c.isCompleted) c.complete({'ok': false, 'reason': reason});
    }
    _pending.clear();
    _moveCmdIds.clear();
  }

  void _heartbeat() {
    final ws = _ws;
    if (ws == null) return;
    ws.add(jsonEncode({
      't': 'hb',
      'seq': ++_hbSeq,
      'visible': true,
      'route': '/pad',
      'pad_visible': true,
    }));
  }

  void _onMessage(dynamic raw) {
    if (raw is! String) return;
    Map<String, dynamic> msg;
    try {
      msg = jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    final type = msg['t'];
    if (type == 'hb') {
      _heartbeat();
      return;
    }
    if (type != 'result') return;
    final id = msg['id'];
    if (id is! String) return;
    if (_moveCmdIds.remove(id)) {
      if (msg['ok'] != true) {
        final reason = msg['reason'];
        _emit(reason is String && reason.isNotEmpty ? reason : '方向指令没有执行');
      }
      return;
    }
    final pending = _pending.remove(id);
    if (pending != null && !pending.isCompleted) pending.complete(msg);
  }

  Future<Map<String, dynamic>> _cmd(
    String name,
    Map<String, dynamic> args, {
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final ws = _ws;
    if (ws == null) return {'ok': false, 'reason': '方向控制未连接'};
    final id = 'c${++_cmdSeq}';
    final completer = Completer<Map<String, dynamic>>();
    _pending[id] = completer;
    ws.add(jsonEncode({'t': 'cmd', 'id': id, 'name': name, 'args': args}));
    try {
      return await completer.future.timeout(timeout);
    } on TimeoutException {
      return {'ok': false, 'reason': '鸭子没回话（超时）'};
    } finally {
      _pending.remove(id);
    }
  }

  @override
  Future<String?> startWalk() async {
    final result = await _cmd('pad.op', {'op': 'walk'});
    if (result['ok'] == true) return null;
    final reason = result['reason'];
    return reason is String && reason.isNotEmpty ? reason : '现在不能开始走';
  }

  @override
  Future<void> startMove({double vx = 0, double vy = 0, double vyaw = 0}) async {
    final epoch = ++_moveEpoch;
    _vx = vx;
    _vy = vy;
    _vyaw = vyaw;
    await connect();
    if (epoch != _moveEpoch || _ws == null) {
      if (_ws == null && epoch == _moveEpoch) {
        _sendMoveReset();
        _emit('方向控制未连接');
      }
      return;
    }
    if (!_walkRequested) {
      _walkRequested = true;
      final reason = await startWalk();
      if (epoch != _moveEpoch) return;
      if (reason != null && !reason.contains('准备好走')) _emit(reason);
    }
    _moveTimer?.cancel();
    _sendMoveFrame();
    _moveTimer = Timer.periodic(
      const Duration(milliseconds: 100),
      (_) => _sendMoveFrame(),
    );
  }

  void _sendMoveFrame() {
    final ws = _ws;
    if (ws == null) return;
    final id = 'm${++_cmdSeq}';
    _moveCmdIds.add(id);
    if (_moveCmdIds.length > 128) _moveCmdIds.clear();
    ws.add(jsonEncode({
      't': 'cmd',
      'id': id,
      'name': 'pad.op',
      'args': {'op': 'move', 'vx': _vx, 'vy': _vy, 'vyaw': _vyaw, 'seq': _nextSeq()},
    }));
  }

  void _stopMoveTimer() {
    _moveTimer?.cancel();
    _moveTimer = null;
  }

  void _sendMoveReset() {
    _vx = 0;
    _vy = 0;
    _vyaw = 0;
  }

  @override
  void stopMove() {
    _moveEpoch++;
    _stopMoveTimer();
    if (_vx == 0 && _vy == 0 && _vyaw == 0) return;
    _vx = 0;
    _vy = 0;
    _vyaw = 0;
    final ws = _ws;
    if (ws == null) return;
    ws.add(jsonEncode({
      't': 'cmd',
      'id': 'c${++_cmdSeq}',
      'name': 'pad.op',
      'args': {'op': 'stop', 'seq': _nextSeq()},
    }));
  }

  @override
  Future<void> disconnect() async {
    _wantConnected = false;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    stopMove();
    final ws = _ws;
    if (ws != null) {
      try {
        await _cmd('pad.op', {
          'op': 'drive',
          'on': false,
          'seq': _nextSeq(),
          'why': 'App 切回文本模式',
        }, timeout: const Duration(milliseconds: 400));
      } catch (_) {
        // 连接断开时忽略
      }
    }
    _ws = null;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _stopMoveTimer();
    _failPending('已断开');
    try {
      await ws?.close();
    } catch (_) {
      // 已经关闭
    }
    _walkRequested = false;
    _setStatus('方向控制已断开');
  }

  @override
  void dispose() {
    _disposed = true;
    _wantConnected = false;
    _reconnectTimer?.cancel();
    _heartbeatTimer?.cancel();
    _stopMoveTimer();
    try {
      _ws?.close();
    } catch (_) {
      // 忽略
    }
    _ws = null;
    if (!_messages.isClosed) _messages.close();
  }
}
