import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// 会话内一条消息。
class ChatMessage {
  ChatMessage({
    required this.id,
    required this.role,
    required this.text,
    required this.at,
    this.speaker,
  });

  /// 唯一 id（毫秒时间戳 + 序号），用于说话人识别完成后回填。
  final String id;

  /// 'user' | 'assistant'
  final String role;
  final String text;
  final DateTime at;

  /// 说话人名字（仅 user 消息有；识别完成前可能为 null，稍后回填）。
  String? speaker;

  factory ChatMessage.fromJson(Map<String, dynamic> j) => ChatMessage(
        id: j['id'] as String? ?? '',
        role: j['role'] as String? ?? 'user',
        text: j['text'] as String? ?? '',
        at: DateTime.fromMillisecondsSinceEpoch(j['at'] as int? ?? 0),
        speaker: j['speaker'] as String?,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'role': role,
        'text': text,
        'at': at.millisecondsSinceEpoch,
        if (speaker != null) 'speaker': speaker,
      };
}

/// 一段对话会话：按空闲超时自动划分，记录参与人，结束时由 LLM 生成摘要。
class ChatSession {
  ChatSession({required this.id, required this.startedAt});

  final String id;
  final DateTime startedAt;
  DateTime? endedAt;
  final List<ChatMessage> messages = <ChatMessage>[];

  /// 本会话中识别到的所有说话人（去重保序）。
  final List<String> speakers = <String>[];

  String? summary;
  DateTime? summaryAt;

  bool get isOpen => endedAt == null;
  DateTime get lastActivity =>
      messages.isEmpty ? startedAt : messages.last.at;

  factory ChatSession.fromJson(Map<String, dynamic> j) {
    final s = ChatSession(
      id: j['id'] as String? ?? '',
      startedAt: DateTime.fromMillisecondsSinceEpoch(j['startedAt'] as int? ?? 0),
    );
    s.endedAt = j['endedAt'] == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(j['endedAt'] as int);
    s.speakers.addAll((j['speakers'] as List?)?.cast<String>() ?? const []);
    s.messages.addAll(((j['messages'] as List?) ?? const [])
        .map((m) => ChatMessage.fromJson(m as Map<String, dynamic>)));
    s.summary = j['summary'] as String?;
    s.summaryAt = j['summaryAt'] == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(j['summaryAt'] as int);
    return s;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'startedAt': startedAt.millisecondsSinceEpoch,
        if (endedAt != null) 'endedAt': endedAt!.millisecondsSinceEpoch,
        'speakers': speakers,
        'messages': [for (final m in messages) m.toJson()],
        if (summary != null) 'summary': summary,
        if (summaryAt != null) 'summaryAt': summaryAt!.millisecondsSinceEpoch,
      };
}

/// 会话存储：单文件 `sessions.json` 持久化，空闲超时自动分会话。
class SessionStore {
  SessionStore({this.idleTimeout = const Duration(minutes: 5)});

  /// 空闲超过此时长，下一条消息到来时开新会话。
  final Duration idleTimeout;

  final List<ChatSession> _sessions = <ChatSession>[];
  ChatSession? _active;
  int _seq = 0;
  bool _loaded = false;

  /// 全部会话（含进行中的），最新在前。
  List<ChatSession> get all => List.unmodifiable(_sessions);
  ChatSession? get active => _active;
  bool get loaded => _loaded;

  Future<void> load() async {
    if (_loaded) return;
    try {
      final file = File('${(await getApplicationDocumentsDirectory()).path}/sessions.json');
      if (await file.exists()) {
        final json = jsonDecode(await file.readAsString()) as List;
        for (final item in json) {
          final s = ChatSession.fromJson(item as Map<String, dynamic>);
          if (s.id.isNotEmpty) _sessions.insert(0, s);
        }
        // 恢复上次未关闭的会话为活跃会话。
        for (final s in _sessions) {
          if (s.isOpen) {
            _active = s;
            break;
          }
        }
      }
    } catch (e) {
      // 文件损坏时不阻塞主流程，从空开始。
    }
    _loaded = true;
  }

  /// 确保有活跃会话；上个会话空闲超时则关闭它。
  /// 返回被关闭的会话（调用方负责生成摘要），活跃会话挂在 [active]。
  Future<ChatSession?> ensureActive() async {
    await load();
    final now = DateTime.now();
    ChatSession? closed;
    final activeSession = _active;
    if (activeSession != null) {
      if (now.difference(activeSession.lastActivity) >= idleTimeout) {
        activeSession.endedAt = now;
        closed = activeSession;
        _active = null;
      }
    }
    if (_active == null) {
      final s = ChatSession(
        id: '${now.millisecondsSinceEpoch}-${_seq++}',
        startedAt: now,
      );
      _sessions.insert(0, s);
      _active = s;
    }
    if (closed != null) await _save();
    return closed;
  }

  /// 追加一条消息并落盘；说话人识别完成后可回填。
  Future<ChatMessage> addMessage({
    required String role,
    required String text,
    String? speaker,
  }) async {
    await ensureActive();
    final msg = ChatMessage(
      id: '${DateTime.now().millisecondsSinceEpoch}-${_seq++}',
      role: role,
      text: text,
      at: DateTime.now(),
      speaker: speaker,
    );
    final session = _active!;
    session.messages.add(msg);
    if (speaker != null && speaker.isNotEmpty && !session.speakers.contains(speaker)) {
      session.speakers.add(speaker);
    }
    await _save();
    return msg;
  }

  /// 说话人识别完成后回填到消息与会话。
  Future<void> attachSpeaker(String messageId, String name) async {
    if (name.isEmpty) return;
    ChatSession? owner;
    ChatMessage? msg;
    for (final s in _sessions) {
      for (final m in s.messages) {
        if (m.id == messageId) {
          owner = s;
          msg = m;
          break;
        }
      }
      if (msg != null) break;
    }
    if (msg == null || owner == null) return;
    msg.speaker = name;
    if (!owner.speakers.contains(name)) owner.speakers.add(name);
    await _save();
  }

  /// 手动结束当前会话（历史页「结束会话」按钮）；返回被关闭的会话。
  Future<ChatSession?> closeActive() async {
    final s = _active;
    if (s == null) return null;
    if (s.messages.isEmpty) {
      // 空会话不保留。
      _sessions.remove(s);
      _active = null;
      await _save();
      return null;
    }
    s.endedAt = DateTime.now();
    _active = null;
    await _save();
    return s;
  }

  /// 保存摘要（LLM 生成后调用）。
  Future<void> setSummary(String sessionId, String summary) async {
    for (final s in _sessions) {
      if (s.id == sessionId) {
        s.summary = summary.trim();
        s.summaryAt = DateTime.now();
        await _save();
        return;
      }
    }
  }

  Future<void> delete(String sessionId) async {
    _sessions.removeWhere((s) => s.id == sessionId);
    if (_active?.id == sessionId) _active = null;
    await _save();
  }

  Future<void> _save() async {
    try {
      final file = File(
          '${(await getApplicationDocumentsDirectory()).path}/sessions.json');
      final data = [for (final s in _sessions) s.toJson()];
      await file.writeAsString(jsonEncode(data), flush: true);
    } catch (e) {
      // 写盘失败不阻塞 UI。
    }
  }
}
