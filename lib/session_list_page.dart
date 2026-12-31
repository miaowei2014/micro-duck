import 'package:material_ui/material_ui.dart';

import 'session_store.dart';

/// 会话摘要生成器：由 main.dart 注入（调用本地 Qwen，串行占用模型）。
typedef SessionSummarizer = Future<String> Function(
  ChatSession session, {
  bool force,
});

/// 历史会话页：按会话展示对话（说话人、时间、LLM 摘要）。
///
/// [summarizeFn] 由 main.dart 注入；[onChanged] 在数据变化
/// （删除、摘要更新、结束会话）后通知外层刷新。
class SessionListPage extends StatefulWidget {
  const SessionListPage({
    super.key,
    required this.store,
    required this.summarizeFn,
    this.onChanged,
  });

  final SessionStore store;
  final SessionSummarizer summarizeFn;
  final VoidCallback? onChanged;

  @override
  State<SessionListPage> createState() => _SessionListPageState();
}

class _SessionListPageState extends State<SessionListPage> {
  late List<ChatSession> _sessions;
  bool _summarizing = false;

  @override
  void initState() {
    super.initState();
    _sessions = widget.store.all.toList();
  }

  void _refresh() {
    if (mounted) setState(() => _sessions = widget.store.all.toList());
    widget.onChanged?.call();
  }

  Future<void> _endActive() async {
    final closed = await widget.store.closeActive();
    _refresh();
    if (closed == null || !mounted) return;
    await _generateSummary(closed);
  }

  Future<void> _generateSummary(ChatSession session) async {
    if (session.summary != null || _summarizing) return;
    setState(() => _summarizing = true);
    try {
      final summary = await widget.summarizeFn(session);
      if (summary.isNotEmpty) {
        await widget.store.setSummary(session.id, summary);
      }
    } finally {
      if (mounted) setState(() => _summarizing = false);
      _refresh();
    }
  }

  Future<void> _delete(ChatSession session) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除会话'),
        content: const Text('确定删除这段对话记录？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await widget.store.delete(session.id);
    _refresh();
  }

  static String _fmtTime(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${t.month}/${t.day} ${two(t.hour)}:${two(t.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final active = widget.store.active;
    return Scaffold(
      appBar: AppBar(
        title: const Text('历史会话'),
        actions: [
          if (active != null && active.messages.isNotEmpty)
            TextButton(
              key: const Key('end_session_button'),
              onPressed: _endActive,
              child: const Text('结束会话'),
            ),
        ],
      ),
      body: _sessions.isEmpty
          ? const Center(child: Text('暂无会话记录'))
          : ListView.separated(
              itemCount: _sessions.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (context, index) {
                final s = _sessions[index];
                final speaker = s.speakers.isEmpty
                    ? (s.isOpen ? '未识别说话人' : '未知说话人')
                    : s.speakers.join('、');
                final preview = s.summary ??
                    (s.messages.isEmpty ? '（暂无消息）' : '${s.messages.length} 条消息 · 摘要未生成');
                return ListTile(
                  key: ValueKey('session_${s.id}'),
                  leading: Icon(
                    s.speakers.length > 1 ? Icons.groups : Icons.person,
                    color: s.isOpen ? Colors.green : null,
                  ),
                  title: Text(
                    s.isOpen ? '$speaker（进行中）' : speaker,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    '${_fmtTime(s.startedAt)}${s.endedAt != null ? ' ~ ${_fmtTime(s.endedAt!)}' : ''}\n$preview',
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                  isThreeLine: true,
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () async {
                    await Navigator.of(context).push<void>(
                      MaterialPageRoute(
                        builder: (_) => _SessionDetailPage(
                          session: s,
                          store: widget.store,
                          summarizeFn: widget.summarizeFn,
                          onChanged: _refresh,
                        ),
                      ),
                    );
                    _refresh();
                  },
                  onLongPress: () => _delete(s),
                );
              },
            ),
    );
  }
}

class _SessionDetailPage extends StatefulWidget {
  const _SessionDetailPage({
    required this.session,
    required this.store,
    required this.summarizeFn,
    required this.onChanged,
  });

  final ChatSession session;
  final SessionStore store;
  final SessionSummarizer summarizeFn;
  final VoidCallback onChanged;

  @override
  State<_SessionDetailPage> createState() => _SessionDetailPageState();
}

class _SessionDetailPageState extends State<_SessionDetailPage> {
  bool _busy = false;

  Future<void> _summarize({bool force = false}) async {
    if (_busy) return;
    if (widget.session.summary != null && !force) return;
    setState(() => _busy = true);
    try {
      await widget.summarizeFn(widget.session, force: force);
    } finally {
      if (mounted) setState(() => _busy = false);
      widget.onChanged();
    }
  }

  static String _fmt(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${t.month}/${t.day} ${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.session;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(s.speakers.isEmpty ? '会话详情' : s.speakers.join('、')),
      ),
      body: ListView(
        padding: const EdgeInsets.all(14),
        children: [
          Text(
            '${_fmt(s.startedAt)}${s.endedAt != null ? ' ~ ${_fmt(s.endedAt!)}' : '（进行中）'}'
            ' · ${s.messages.length} 条消息',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 8),
          // 摘要卡片
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.summarize, size: 18, color: theme.colorScheme.primary),
                      const SizedBox(width: 6),
                      Expanded(child: Text('对话摘要', style: theme.textTheme.titleSmall)),
                      if (_busy)
                        const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      else
                        TextButton(
                          key: const Key('session_summary_button'),
                          onPressed: s.messages.isEmpty
                              ? null
                              : () => _summarize(force: s.summary != null),
                          child: Text(s.summary == null ? '生成摘要' : '刷新'),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    s.summary ?? '（点「生成摘要」用本地 Qwen 总结这段对话）',
                    style: s.summary == null ? theme.textTheme.bodySmall : theme.textTheme.bodyMedium,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          // 消息列表
          for (final m in s.messages)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    m.role == 'user' ? Icons.person : Icons.smart_toy_outlined,
                    size: 18,
                    color: m.role == 'user' ? theme.colorScheme.primary : null,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${m.role == 'user' ? (m.speaker ?? '我') : 'duck'} · ${_fmt(m.at)}',
                          style: theme.textTheme.labelSmall,
                        ),
                        Text(m.text, style: theme.textTheme.bodyMedium),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          if (s.messages.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 24),
              child: Center(child: Text('这段会话没有消息')),
            ),
        ],
      ),
    );
  }
}
