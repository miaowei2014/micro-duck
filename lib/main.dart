import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:stt_record/stt_record.dart';

import 'app_prefs.dart';
import 'ble_service.dart';
import 'ble_service_api.dart';
import 'camera_view.dart';
import 'joystick_pad.dart';
import 'model_assets.dart';
import 'model_service.dart';
import 'model_service_api.dart';
import 'session_list_page.dart';
import 'session_store.dart';
import 'speaker_service.dart';
import 'studio_service.dart';
import 'tts_service.dart';
import 'volume_api.dart';

enum _InputMode { voice, text }
enum _AppMode { text, video }

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const DuckCtlApp());
}

class DuckCtlApp extends StatelessWidget {
  const DuckCtlApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'duck-ctl',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.deepPurple),
        useMaterial3: true,
      ),
      home: const VoiceInputPage(),
    );
  }
}

class VoiceInputPage extends StatefulWidget {
  const VoiceInputPage({super.key});

  @override
  State<VoiceInputPage> createState() => _VoiceInputPageState();
}

class _VoiceInputPageState extends State<VoiceInputPage> {
  final SttRecord _stt = SttRecord();
  final SpeakerService _spk = SpeakerService();
  final SessionStore _sessions = SessionStore();
  final ModelService _model = createModelService();
  final BleSpeakerService _ble = createBleSpeakerService();
  final DuckTts _tts = DuckTts();
  final StudioService _studio = createStudioService();
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  final List<String> _sentLines = <String>[];

  StreamSubscription<String>? _studioSub;
  StreamSubscription<SttRecordTranscript>? _sttSub;
  bool _speechReady = false;
  bool _isListening = false;
  bool _isSending = false;
  _InputMode _mode = _InputMode.voice;
  _AppMode _appMode = _AppMode.text;
  String _speechStatus = '语音识别初始化中…';
  BleDeviceInfo? _selectedDevice;
  bool _bleBusy = false;

  /// 本轮聆听的中间结果（手动停止且无 final 时兜底）。
  String _lastPartial = '';

  /// 最近一次声纹识别出的说话人（用于会话消息归属）。
  String? _lastSpeaker;

  /// LLM 调用串行链：普通对话与会话摘要共用一个模型，避免并发请求。
  Future<void> _modelChain = Future<void>.value();

  bool get _canQuickConnect => !_bleBusy && (_selectedDevice != null || !_ble.isConnected);

  // 视频模式状态（画面经 BLE NUS TX 接收，见 camera_view.dart）
  String _videoStatus = '';

  /// 摇杆运动状态：拖动中持续下发速度帧，松手/回中位即停止。
  bool _joyMoving = false;
  DateTime _joyLastSent = DateTime.fromMillisecondsSinceEpoch(0);

  /// 视频显示模式：false 白天（原图）/ true 晚上（提亮滤镜）。
  bool _videoNight = false;

  /// 视频模式「识别」开关：打开后 YOLO 画框 + 标注名称（见 camera_view.dart）。
  bool _videoDetect = false;

  @override
  void initState() {
    super.initState();
    _initSpeech();
    _prepareModel();
    _warmupTts();
    unawaited(_sessions.load());
    unawaited(_warmupSpeaker());
    unawaited(AppPrefs.instance.load().then((_) {
      if (mounted) {
        setState(() {
          _videoNight = AppPrefs.instance.videoMode == 'night';
          _videoDetect = AppPrefs.instance.videoDetect;
        });
      }
    }));
    _ble.connect().then((_) {
      if (mounted) setState(() {});
    });
    _studioSub = _studio.messages.listen((message) {
      if (!mounted) return;
      setState(() => _videoStatus = message);
    });
  }

  Future<void> _prepareModel() async {
    try {
      await _model.prepare();
    } catch (e) {
      debugPrint('[duck-ctl] model prepare error: $e');
    }
    if (mounted) setState(() {});
  }

  /// 预热手机端 TTS（模型由「文件」App 导入到文档目录，提前加载避免首句卡顿）。
  Future<void> _warmupTts() async {
    try {
      await _tts.init();
    } catch (e) {
      debugPrint('[duck-ctl] tts init error: $e');
    }
  }

  /// 预热声纹引擎（模型由「文件」App 导入到文档目录，见 ModelAssets）。
  Future<void> _warmupSpeaker() async {
    try {
      await _spk.init();
      debugPrint('[duck-ctl] speaker engine ready=${_spk.ready} '
          'err=${_spk.lastError ?? '-'}');
    } catch (e) {
      debugPrint('[duck-ctl] speaker init error: $e');
    }
    if (mounted) setState(() {});
  }

  Future<void> _openBleScanDialog() async {
    final selected = await showDialog<BleDeviceInfo>(
      context: context,
      builder: (dialogContext) => _BleScanDialog(ble: _ble),
    );
    if (selected == null) return;
    _ble.setTargetDevice(selected);
    if (mounted) {
      setState(() => _selectedDevice = selected);
    }
  }

  Future<void> _openSettingsDialog() async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => _SettingsDialog(
        onVideoModeChanged: (mode) {
          if (mounted) setState(() => _videoNight = mode == 'night');
        },
        onRecheckModels: _recheckModels,
      ),
    );
  }

  /// 切换视频模式「识别」开关（YOLO 物体识别，模型缺失时画面内给出提示）。
  Future<void> _setVideoDetect(bool on) async {
    setState(() => _videoDetect = on);
    AppPrefs.instance.videoDetect = on;
    await AppPrefs.instance.save();
  }

  /// 用户通过「文件」App 导入模型后：重新检查并重试加载三个模型引擎。
  Future<void> _recheckModels() async {
    await Future.wait([
      _prepareModel(),
      _warmupTts(),
      _warmupSpeaker(),
    ]);
  }

  Future<void> _quickConnectBle() async {
    if (_bleBusy) return;
    setState(() => _bleBusy = true);
    try {
      final target = _selectedDevice;
      if (target != null) {
        await _ble.connectTo(target);
      } else {
        await _ble.connect();
      }
    } finally {
      if (mounted) setState(() => _bleBusy = false);
    }
  }

  Future<void> _initSpeech() async {
    try {
      _sttSub = _stt.transcripts.listen(
        _onSttTranscript,
        onError: (Object e) => debugPrint('[duck-ctl] stt stream error: $e'),
      );
      final ok = await _stt.requestPermission();
      if (!mounted) return;
      setState(() {
        _speechReady = ok;
        _speechStatus = ok
            ? '语音：中文就绪（zh_CN，含声纹识别）'
            : '语音：未获得麦克风/识别权限';
      });
      // 语音聊天模式：启动即自动聆听，无需手动点麦克风。
      if (ok && _mode == _InputMode.voice && _appMode == _AppMode.text) {
        unawaited(_toggleListening());
      }
    } catch (e) {
      debugPrint('[duck-ctl] stt init error: $e');
      if (!mounted) return;
      setState(() {
        _speechReady = false;
        _speechStatus = '语音：初始化失败';
      });
    }
  }

  /// stt_record 实时转写回调：final 结果 → 停止并识别声纹。
  void _onSttTranscript(SttRecordTranscript t) {
    if (!_isListening || !mounted) return;
    final words = t.text.trim();
    if (words.isEmpty) return;
    if (t.isFinal) {
      unawaited(_finishListening(finalText: words, auto: true));
    } else {
      _lastPartial = words;
      setState(() => _speechStatus = '语音：识别中 $words');
    }
  }

  /// 结束一次聆听：停止录音 → 声纹识别（陌生声音弹窗注册）→ 处理文本。
  /// [auto] 为 true 表示由语音停顿（final）触发；语音聊天模式下处理完
  /// 自动继续聆听，实现「语音间隔间自动发送」的连续对话。
  Future<void> _finishListening({String? finalText, bool auto = false}) async {
    if (!mounted || !_isListening) return;
    setState(() {
      _isListening = false;
      _speechStatus = '语音：处理中…';
    });
    String? wavPath;
    try {
      final res = await _stt.stop();
      wavPath = res.audioPath;
    } catch (e) {
      debugPrint('[duck-ctl] stt stop error: $e');
    }
    final text = (finalText ?? _lastPartial).trim();
    _lastPartial = '';

    // 声纹识别：找出说话人；陌生声音弹窗输入名字建档。
    if (wavPath != null && _spk.ready && mounted) {
      try {
        final match = await _spk.identifyFromWav(wavPath);
        if (match != null) {
          if (match.name.isNotEmpty) {
            _lastSpeaker = match.name;
          } else if (mounted) {
            final name = await _promptRegisterSpeaker(wavPath);
            if (name != null) _lastSpeaker = name;
          }
          if (mounted) {
            setState(() {
              if (_lastSpeaker != null) {
                _speechStatus = '语音：说话人 $_lastSpeaker'
                    '${match.name.isNotEmpty ? '（${match.score.toStringAsFixed(2)}）' : ''}';
              }
            });
          }
        }
      } catch (e) {
        debugPrint('[duck-ctl] speaker identify error: $e');
      }
    }

    if (text.isEmpty) {
      if (mounted) setState(() => _speechStatus = '语音：未识别到内容');
      unawaited(_maybeRestartVoiceChat(auto));
      return;
    }
    if (_appMode == _AppMode.video || _mode == _InputMode.voice) {
      // 语音聊天模式（或视频页）：语音停顿（final = 输入空闲）→ 自动发送。
      if (_isSending) {
        _appendInput(text);
        if (mounted) {
          setState(() => _speechStatus = '上一条还在处理，识别内容已填入输入框');
        }
        unawaited(_maybeRestartVoiceChat(auto));
        return;
      }
      if (mounted) {
        setState(() {
          _speechStatus = '语音聊天：已识别 $text，自动发送';
          if (_appMode == _AppMode.video) _videoStatus = '已识别：$text';
        });
      }
      await _sendTextValue(text);
      unawaited(_maybeRestartVoiceChat(auto));
    } else {
      // 问答模式：与文本输入一致，识别内容填入输入框，手动点「发送」。
      _appendInput(text);
      if (mounted) {
        setState(() => _speechStatus = _lastSpeaker == null
            ? '问答模式：已识别，点「发送」'
            : '问答模式：已识别（$_lastSpeaker），点「发送」');
      }
    }
  }

  /// 语音聊天模式连续对话：一次停顿处理完后自动恢复聆听
  /// （仅文本页；手动停止 / 切走模式不重启）。
  Future<void> _maybeRestartVoiceChat(bool auto) async {
    if (!auto || !mounted) return;
    if (_appMode != _AppMode.text || _mode != _InputMode.voice) return;
    if (!_speechReady || _isListening) return;
    // 等 STT 完全停稳再重启，避免 start/stop 竞争。
    await Future<void>.delayed(const Duration(milliseconds: 300));
    if (!mounted || _isListening) return;
    if (_appMode != _AppMode.text || _mode != _InputMode.voice) return;
    await _toggleListening();
  }

  /// 安静停止（模式切换等场景丢弃当前聆听内容）。
  Future<void> _stopQuietly() async {
    if (!_isListening) return;
    if (mounted) {
      setState(() {
        _isListening = false;
        _speechStatus = '语音：已停止';
      });
    }
    _lastPartial = '';
    try {
      await _stt.stop();
    } catch (e) {
      debugPrint('[duck-ctl] stt stop error: $e');
    }
  }

  /// 陌生声音注册对话框：输入名字建档；跳过则注册为「陌生人」（同一声音
  /// 后续命中「陌生人」不再弹窗）。返回注册的名字，失败返回 null。
  Future<String?> _promptRegisterSpeaker(String wavPath) async {
    if (!mounted) return null;
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: const Text('检测到新声音'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('这是没听过的声音，请输入名字建立声纹档案：'),
            const SizedBox(height: 10),
            TextField(
              controller: controller,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: '名字',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(''),
            child: const Text('作为陌生人'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(controller.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    controller.dispose();
    final target = (name == null || name.isEmpty) ? '陌生人' : name;
    try {
      final ok = await _spk.registerFromWav(target, wavPath);
      if (!ok) return null;
      debugPrint('[duck-ctl] speaker registered: $target');
      return target;
    } catch (e) {
      debugPrint('[duck-ctl] speaker register error: $e');
      return null;
    }
  }

  String _timestamp() {
    final now = DateTime.now();
    final h = now.hour.toString().padLeft(2, '0');
    final m = now.minute.toString().padLeft(2, '0');
    final s = now.second.toString().padLeft(2, '0');
    return '$h:$m:$s';
  }

  void _addLine(String text) {
    final line = '[${_timestamp()}] $text';
    debugPrint('[duck-ctl] $text');
    setState(() => _sentLines.insert(0, line));
  }

  void _appendInput(String text) {
    final existing = _controller.text.trim();
    _controller.text = existing.isEmpty ? text : '$existing $text';
    _controller.selection = TextSelection.fromPosition(
      TextPosition(offset: _controller.text.length),
    );
  }

  Future<void> _toggleListening() async {
    if (_isListening) {
      unawaited(_finishListening());
      return;
    }
    if (!_speechReady) {
      _addLine('语音识别不可用，请切换到问答模式');
      if (_appMode == _AppMode.video) {
        setState(() => _videoStatus = '语音识别不可用');
      }
      return;
    }
    try {
      setState(() {
        _isListening = true;
        _lastPartial = '';
        _speechStatus = '语音：正在聆听中文…';
        if (_appMode == _AppMode.video) _videoStatus = '正在聆听语音…';
      });
      await _stt.start(localeId: 'zh-CN', partialResults: true);
    } catch (e) {
      debugPrint('[duck-ctl] stt start error: $e');
      if (mounted) {
        setState(() {
          _isListening = false;
          _speechStatus = '语音：启动失败 $e';
        });
      }
    }
  }

  Future<void> _switchMode(_InputMode next) async {
    if (_isListening) await _stopQuietly();
    if (!mounted) return;
    setState(() {
      _mode = next;
      _isListening = false;
      _speechStatus = next == _InputMode.voice ? '语音聊天：中文就绪（zh_CN）' : '问答模式';
    });
    if (next == _InputMode.text) {
      _focusNode.requestFocus();
    } else {
      // 语音聊天模式：收起键盘，自动开始聆听（无需点麦克风）。
      _focusNode.unfocus();
      if (_speechReady) unawaited(_toggleListening());
    }
  }

  Future<void> _sendTextValue(String text) async {
    if (_isSending) return;
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      _addLine('（空输入，未发送）');
      return;
    }
    _addLine('发送：${_lastSpeaker != null ? '[$_lastSpeaker] ' : ''}$trimmed');
    setState(() {
      _isSending = true;
      if (_appMode == _AppMode.video) _videoStatus = 'Qwen 思考中…';
    });

    // 会话落盘：空闲超时自动分会话（被关闭的旧会话稍后排队生成摘要）。
    ChatSession? closedSession;
    try {
      closedSession = await _sessions.ensureActive();
      await _sessions.addMessage(
        role: 'user',
        text: trimmed,
        speaker: _lastSpeaker,
      );
    } catch (e) {
      debugPrint('[duck-ctl] session save error: $e');
    }

    try {
      final reply = await _withModel(() => _model.ask(trimmed));
      final answer = reply.trim().isEmpty ? '（模型返回为空）' : reply.trim();
      _addLine('Qwen2.5：$answer');
      try {
        await _sessions.addMessage(role: 'assistant', text: answer);
      } catch (e) {
        debugPrint('[duck-ctl] session save error: $e');
      }

      if (mounted && _appMode == _AppMode.video) {
        setState(() => _videoStatus = '语音合成中…');
      }
      final bleOk = await _speak(answer);
      _addLine(bleOk
          ? '语音已合成 → 蓝牙流发送 → duck 扬声器'
          : '蓝牙未发送：${_ble.status}');
      if (mounted && _appMode == _AppMode.video) {
        setState(() => _videoStatus = bleOk ? '已通过 duck 扬声器播报' : '蓝牙未发送：${_ble.status}');
      }
    } catch (e) {
      _addLine('Qwen2.5 回复失败：$e');
      if (mounted && _appMode == _AppMode.video) {
        setState(() => _videoStatus = 'Qwen 回复失败');
      }
    } finally {
      // 摘要排队在本次回复之后执行（_withModel 串行，不抢模型）。
      if (closedSession != null && closedSession.messages.isNotEmpty) {
        unawaited(_summarizeSession(closedSession));
      }
      if (mounted) setState(() => _isSending = false);
    }
  }

  /// 所有 LLM 调用走同一条串行链：对话与会话摘要不会并发请求模型。
  Future<T> _withModel<T>(Future<T> Function() job) {
    final run = _modelChain.then<T>((_) => job());
    _modelChain = run.then<void>((_) {}, onError: (_, _) {});
    return run;
  }

  String _summaryPrompt(ChatSession s) {
    final buf = StringBuffer('请用中文总结以下对话，不超过 80 字，突出关键信息和结论：\n');
    for (final m in s.messages) {
      final who = m.role == 'user' ? (m.speaker ?? '用户') : 'AI 助手';
      buf.writeln('$who：${m.text}');
    }
    return buf.toString();
  }

  /// 生成会话摘要并保存（幂等：已有摘要且未要求 force 时直接返回）。
  Future<String> _summarizeSession(ChatSession s, {bool force = false}) async {
    if (s.messages.isEmpty) return '';
    if (s.summary != null && !force) return s.summary!;
    try {
      final summary =
          await _withModel(() => _model.askAndReset(_summaryPrompt(s)));
      final trimmed = summary.trim();
      if (trimmed.isEmpty) return '';
      await _sessions.setSummary(s.id, trimmed);
      if (mounted) setState(() {});
      debugPrint('[duck-ctl] session ${s.id} summarized: $trimmed');
      return trimmed;
    } catch (e) {
      debugPrint('[duck-ctl] summarize failed: $e');
      return '';
    }
  }

  Future<void> _sendText() async {
    if (_isSending) return;
    final text = _controller.text.trim();
    if (text.isEmpty) {
      _addLine('（空输入，未发送）');
      return;
    }
    _controller.clear();
    await _sendTextValue(text);
  }

  /// 手机端 TTS 合成 → 0xA5 PCM 流经蓝牙发给 duck 播放。
  /// TTS 不可用时回退到文本通路（duck 端 Piper 合成，慢但可用）。
  Future<bool> _speak(String answer) async {
    try {
      await _tts.init();
      final pcm = _tts.synthesize(answer);
      if (pcm != null && pcm.isNotEmpty) {
        return await _ble.sendAudioPcm(pcm, DuckTts.targetRate);
      }
      debugPrint('[duck-ctl] tts unavailable: ${_tts.lastError}');
    } catch (e) {
      debugPrint('[duck-ctl] tts failed, fallback to text: $e');
    }
    return _ble.sendText(answer);
  }

  Future<void> _switchAppMode(_AppMode next) async {
    if (_appMode == next) return;
    if (_isListening) await _stopQuietly();
    if (!mounted) return;
    if (next == _AppMode.video) {
      setState(() {
        _appMode = _AppMode.video;
        _isListening = false;
        _videoStatus = '正在经蓝牙接收 duck 摄像头画面…';
        _speechStatus = '语音：中文就绪（zh_CN）';
      });
      // 方向控制仍走 studio WebSocket；视频数据只走 BLE。
      unawaited(_studio.connect());
      unawaited(_ble.setCameraStreaming(true).then((ok) {
        if (mounted && _appMode == _AppMode.video) {
          setState(() {
            _videoStatus = ok
                ? '视频经蓝牙传输（BLE）'
                : '${_ble.status}（蓝牙视频未开启）';
          });
        }
      }));
    } else {
      unawaited(_ble.setCameraStreaming(false));
      unawaited(_studio.disconnect());
      setState(() {
        _appMode = _AppMode.text;
        _isListening = false;
        _joyMoving = false;
        _videoStatus = '';
      });
      // 回到文本页：若处于语音聊天模式，恢复自动聆听。
      if (_mode == _InputMode.voice && _speechReady) {
        unawaited(_toggleListening());
      }
    }
  }

  /// 摇杆拖动中：归一化方向 → 速度（上=前进 vx+，左=左转 vyaw+），
  /// 120ms 节流下发；回到死区/中位即停止。
  void _onJoystickMove(double nx, double ny) {
    final vx = -0.25 * ny;
    final vyaw = -nx;
    final moving = vx != 0 || vyaw != 0;
    if (!moving) {
      if (_joyMoving) {
        _joyMoving = false;
        _studio.stopMove();
      }
      return;
    }
    final now = DateTime.now();
    if (_joyMoving && now.difference(_joyLastSent).inMilliseconds < 120) return;
    _joyMoving = true;
    _joyLastSent = now;
    unawaited(_studio.startMove(vx: vx, vyaw: vyaw));
  }

  /// 摇杆松手：停止运动。
  void _onJoystickEnd() {
    _joyMoving = false;
    _studio.stopMove();
  }

  @override
  void dispose() {
    unawaited(_ble.setCameraStreaming(false));
    _studioSub?.cancel();
    _sttSub?.cancel();
    _studio.dispose();
    unawaited(_shutdownStt());
    unawaited(_shutdownSessions());
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _shutdownStt() async {
    try {
      await _stt.cancel();
    } catch (_) {}
  }

  /// 退出前结束当前会话并尽力生成摘要（进程可能来不及完成，
  /// 下次启动后也可在历史页手动「生成摘要」）。
  Future<void> _shutdownSessions() async {
    try {
      final closed = await _sessions.closeActive();
      if (closed != null && closed.messages.isNotEmpty) {
        await _summarizeSession(closed);
      }
    } catch (e) {
      debugPrint('[duck-ctl] session shutdown error: $e');
    }
  }

  Future<void> _openHistory() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => SessionListPage(
          store: _sessions,
          summarizeFn: _summarizeSession,
          onChanged: () {
            if (mounted) setState(() {});
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        backgroundColor: color.inversePrimary,
        title: const Text('duck-ctl'),
        actions: [
          IconButton(
            key: const Key('history_button'),
            tooltip: '历史会话',
            icon: const Icon(Icons.history),
            onPressed: _openHistory,
          ),
          IconButton(
            key: const Key('settings_button'),
            tooltip: '设置',
            icon: const Icon(Icons.settings),
            onPressed: _openSettingsDialog,
          ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 蓝牙状态行
              Row(
                children: [
                  Icon(
                    _ble.hasError ? Icons.bluetooth_disabled : Icons.bluetooth_connected,
                    color: _ble.hasError ? Colors.red : Colors.green,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _ble.status,
                      style: TextStyle(
                        color: _ble.hasError ? Colors.red[800] : Colors.green[800],
                        fontWeight: FontWeight.w500,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              // 目标蓝牙 + 扫描 / 连接按钮
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _selectedDevice == null
                          ? '未选择蓝牙（默认自动查找 duck）'
                          : '目标蓝牙：${_selectedDevice!.name}',
                      style: Theme.of(context).textTheme.bodySmall,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 6),
                  OutlinedButton.icon(
                    key: const Key('ble_scan_button'),
                    onPressed: _bleBusy ? null : _openBleScanDialog,
                    icon: const Icon(Icons.search, size: 16),
                    label: const Text('扫描'),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      minimumSize: const Size(0, 32),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
                  const SizedBox(width: 6),
                  ElevatedButton.icon(
                    key: const Key('ble_connect_button'),
                    onPressed: _canQuickConnect ? _quickConnectBle : null,
                    icon: _bleBusy
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.bluetooth_searching, size: 16),
                    label: const Text('连接'),
                    style: ElevatedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      minimumSize: const Size(0, 32),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              SegmentedButton<_AppMode>(
                segments: const [
                  ButtonSegment<_AppMode>(
                    value: _AppMode.text,
                    label: Text('文本模式'),
                    icon: Icon(Icons.chat_outlined, size: 18),
                  ),
                  ButtonSegment<_AppMode>(
                    value: _AppMode.video,
                    label: Text('视频模式'),
                    icon: Icon(Icons.videocam_outlined, size: 18),
                  ),
                ],
                selected: {_appMode},
                onSelectionChanged: (selected) =>
                    unawaited(_switchAppMode(selected.first)),
              ),
              const SizedBox(height: 10),
              Expanded(
                child: _appMode == _AppMode.text
                    ? _buildTextMode(context)
                    : _buildVideoMode(context),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTextMode(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('发送记录', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 2),
        Text(
          '${_model.status} · $_speechStatus',
          style: Theme.of(context).textTheme.bodySmall,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 8),
        Expanded(
          child: Container(
            decoration: BoxDecoration(
              border: Border.all(color: Colors.grey.shade400),
              borderRadius: BorderRadius.circular(8),
            ),
            padding: const EdgeInsets.all(10),
            child: _sentLines.isEmpty
                ? const Center(
                    child: Text('暂无记录，开始聊天或问答吧'),
                  )
                : ListView.builder(
                    itemCount: _sentLines.length,
                    itemBuilder: (context, index) => Text(_sentLines[index]),
                  ),
          ),
        ),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: _sentLines.isEmpty ? null : () => setState(() => _sentLines.clear()),
            icon: const Icon(Icons.delete_outline, size: 18),
            label: const Text('清空记录'),
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ),
        ),
        const SizedBox(height: 4),
        TextField(
          controller: _controller,
          focusNode: _focusNode,
          // 语音聊天模式：只读展示识别结果，键盘保持隐藏（自动语音输入）。
          readOnly: _mode == _InputMode.voice,
          decoration: InputDecoration(
            labelText: _mode == _InputMode.voice
                ? '语音聊天：自动聆听，语音停顿后经蓝牙自动发送'
                : '问答模式：输入文字后点「发送」',
            border: const OutlineInputBorder(),
          ),
          minLines: 1,
          maxLines: 3,
          onSubmitted: (_) {
            if (_mode == _InputMode.text) _sendText();
          },
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            ChoiceChip(
              label: Text(_isListening ? '停止聆听' : '语音聊天'),
              avatar: Icon(
                _isListening ? Icons.stop : Icons.mic,
                size: 18,
                color: _isListening ? Colors.red : null,
              ),
              selected: _mode == _InputMode.voice,
              onSelected: (selected) {
                if (selected && _mode == _InputMode.voice) {
                  _toggleListening();
                } else {
                  unawaited(_switchMode(_InputMode.voice));
                }
              },
            ),
            const SizedBox(width: 8),
            ChoiceChip(
              label: const Text('问答模式'),
              avatar: const Icon(Icons.keyboard, size: 18),
              selected: _mode == _InputMode.text,
              onSelected: (selected) {
                if (selected) unawaited(_switchMode(_InputMode.text));
              },
            ),
            const Spacer(),
            ElevatedButton.icon(
              // 语音聊天模式自动发送，发送按钮禁用（灰掉）；问答模式手动发送。
              onPressed:
                  (_isSending || _mode == _InputMode.voice) ? null : _sendText,
              icon: _isSending
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.send),
              label: Text(_isSending ? '处理中…' : '发送'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildVideoMode(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Container(
              color: Colors.black,
              child: DuckCameraView(
                ble: _ble,
                nightMode: _videoNight,
                detectEnabled: _videoDetect,
              ),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: Text(
                _videoStatus,
                style: Theme.of(context).textTheme.bodySmall,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 8),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('识别', style: Theme.of(context).textTheme.bodySmall),
                const SizedBox(width: 2),
                Switch(
                  key: const Key('video_detect_switch'),
                  value: _videoDetect,
                  onChanged: _setVideoDetect,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            _buildDirectionPad(context),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ElevatedButton.icon(
                    key: const Key('video_voice_button'),
                    onPressed: _isSending ? null : _toggleListening,
                    icon: Icon(_isListening ? Icons.stop : Icons.mic, color: _isListening ? Colors.red : null),
                    label: Text(_isListening ? '停止聆听' : '语音输入'),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    _speechStatus,
                    style: Theme.of(context).textTheme.bodySmall,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildDirectionPad(BuildContext context) {
    // 手柄摇杆（assets/joystick）：圆环内拖动控制 4 个方向。
    return JoystickPad(
      onChange: _onJoystickMove,
      onEnd: _onJoystickEnd,
    );
  }
}

class _BleScanDialog extends StatefulWidget {
  const _BleScanDialog({required this.ble});

  final BleSpeakerService ble;

  @override
  State<_BleScanDialog> createState() => _BleScanDialogState();
}

class _BleScanDialogState extends State<_BleScanDialog> {
  List<BleDeviceInfo> _devices = const <BleDeviceInfo>[];
  bool _scanning = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    if (_scanning) return;
    setState(() {
      _scanning = true;
      _error = null;
    });
    try {
      final devices = await widget.ble.scanDevices(timeout: const Duration(seconds: 6));
      if (!mounted) return;
      setState(() {
        _devices = devices;
        _scanning = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '扫描失败：$e';
        _scanning = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Row(
        children: [
          const Expanded(child: Text('选择蓝牙设备')),
          TextButton.icon(
            key: const Key('ble_refresh_button'),
            onPressed: _scanning ? null : _refresh,
            icon: const Icon(Icons.refresh, size: 18),
            label: const Text('刷新'),
          ),
        ],
      ),
      content: SizedBox(
        width: 320,
        height: 360,
        child: _scanning
            ? const Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(),
                    SizedBox(height: 10),
                    Text('正在扫描附近蓝牙…'),
                  ],
                ),
              )
            : _error != null
                ? Center(child: Text(_error!, textAlign: TextAlign.center))
                : _devices.isEmpty
                    ? const Center(child: Text('未发现蓝牙设备，点右上角「刷新」重试'))
                    : ListView.separated(
                        itemCount: _devices.length,
                        separatorBuilder: (_, _) => const Divider(height: 1),
                        itemBuilder: (context, index) {
                          final d = _devices[index];
                          final rssi = d.rssi == -127 ? '' : '  RSSI ${d.rssi}';
                          return ListTile(
                            key: ValueKey('ble_item_${d.id}'),
                            dense: true,
                            leading: const Icon(Icons.bluetooth, size: 20),
                            title: Text(
                              d.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              '${d.id}$rssi',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            onTap: () => Navigator.of(context).pop(d),
                          );
                        },
                      ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
      ],
    );
  }
}

/// 设置对话框：调节 duck 扬声器音量（offagent /volume API）+ 试听提示音，
/// 以及视频白天/晚上模式（本地显示滤镜，选择即保存）。
class _SettingsDialog extends StatefulWidget {
  const _SettingsDialog({this.onVideoModeChanged, this.onRecheckModels});

  /// 视频模式变化回调（'day' / 'night'），用于实时刷新视频画面。
  final ValueChanged<String>? onVideoModeChanged;

  /// 重新检查外置模型并重试加载（用户导入模型后调用）。
  final Future<void> Function()? onRecheckModels;

  @override
  State<_SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<_SettingsDialog> {
  final VolumeApi _api = const VolumeApi();
  double _volume = 1.0;
  double _min = 0.0;
  double _max = 1.5;
  bool _loading = true;
  String _hint = '';
  String _videoMode = AppPrefs.instance.videoMode;

  /// 外置模型导入状态（null = 检查中）。
  List<ModelGroupStatus>? _models;
  bool _checkingModels = false;

  @override
  void initState() {
    super.initState();
    _load();
    _checkModels();
  }

  Future<void> _checkModels() async {
    final models = await ModelAssets.check();
    if (!mounted) return;
    setState(() => _models = models);
  }

  /// 「重新检查」：让父页面重试加载三个引擎，再刷新状态列表。
  Future<void> _recheck() async {
    setState(() => _checkingModels = true);
    try {
      await widget.onRecheckModels?.call();
      await _checkModels();
    } finally {
      if (mounted) setState(() => _checkingModels = false);
    }
  }

  Future<void> _load() async {
    try {
      final v = await _api.get();
      if (!mounted) return;
      setState(() {
        _volume = v.volume;
        _min = v.min;
        _max = v.max;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _hint = '无法连接 duck（${_api.host}）';
      });
    }
  }

  Future<void> _apply(double v) async {
    setState(() {
      _volume = v;
      _hint = '保存中…';
    });
    try {
      final confirmed = await _api.set(v);
      if (!mounted) return;
      setState(() => _hint = '已保存 ${(confirmed * 100).round()}%');
    } catch (e) {
      if (!mounted) return;
      setState(() => _hint = '保存失败');
    }
  }

  Future<void> _beep() async {
    setState(() => _hint = '试听中…');
    try {
      await _api.beep();
      if (!mounted) return;
      setState(() => _hint = '试听完毕（当前音量 ${( _volume * 100).round()}%）');
    } catch (e) {
      if (!mounted) return;
      setState(() => _hint = '试听失败');
    }
  }

  @override
  Widget build(BuildContext context) {
    final pct = (_volume * 100).round();
    return AlertDialog(
      title: const Text('设置'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '扬声器音量（duck ${_api.host}）',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: 4),
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Center(child: CircularProgressIndicator()),
              )
            else ...[
              Slider(
                value: _volume.clamp(_min, _max),
                min: _min,
                max: _max,
                divisions: 15,
                label: '$pct%',
                onChanged: (v) => setState(() {
                  _volume = v;
                  _hint = '';
                }),
                onChangeEnd: _apply,
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('$pct%',
                      style: Theme.of(context).textTheme.headlineSmall),
                  TextButton.icon(
                    onPressed: _beep,
                    icon: const Icon(Icons.hearing, size: 16),
                    label: const Text('试听'),
                  ),
                ],
              ),
              SizedBox(
                height: 18,
                child: Text(
                  _hint,
                  style: Theme.of(context).textTheme.bodySmall,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
            const SizedBox(height: 12),
            const Divider(height: 1),
            const SizedBox(height: 8),
            Text(
              '视频模式（画面显示）',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: 6),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(
                  value: 'day',
                  icon: Icon(Icons.wb_sunny_outlined, size: 18),
                  label: Text('白天'),
                ),
                ButtonSegment(
                  value: 'night',
                  icon: Icon(Icons.nightlight_round_outlined, size: 18),
                  label: Text('晚上'),
                ),
              ],
              selected: {_videoMode},
              onSelectionChanged: (values) async {
                final mode = values.first;
                if (mode == _videoMode) return;
                setState(() => _videoMode = mode);
                AppPrefs.instance.videoMode = mode;
                await AppPrefs.instance.save();
                widget.onVideoModeChanged?.call(mode);
              },
            ),
            const SizedBox(height: 4),
            Text(
              _videoMode == 'night'
                  ? '晚上模式：画面提亮，适合暗光环境'
                  : '白天模式：显示摄像头原始画面',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            const Divider(height: 1),
            const SizedBox(height: 8),
            Text(
              '模型导入状态',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: 6),
            ..._modelStatusWidgets(context),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }

  /// 模型状态列表 + 导入说明 +「重新检查」按钮。
  List<Widget> _modelStatusWidgets(BuildContext context) {
    final models = _models;
    if (models == null) {
      return const [
        Padding(
          padding: EdgeInsets.symmetric(vertical: 12),
          child: Center(child: CircularProgressIndicator()),
        ),
      ];
    }
    final bodySmall = Theme.of(context).textTheme.bodySmall;
    return [
      for (final group in models)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    group.ok ? Icons.check_circle : Icons.error_outline,
                    size: 16,
                    color: group.ok ? Colors.green : Colors.orange,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      group.spec.title,
                      style: Theme.of(context).textTheme.bodyMedium,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              for (final f in group.files)
                Padding(
                  padding: const EdgeInsets.only(left: 22, top: 2),
                  child: Text(
                    f.found
                        ? '✓ ${f.spec.fileName}'
                            '${f.sizeSuspect ? '（大小不符，可能没拷完整）' : ''}'
                        : '✗ ${f.spec.fileName}（${f.spec.label}）',
                    style: bodySmall,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              if (!group.ok)
                Padding(
                  padding: const EdgeInsets.only(left: 22, top: 2),
                  child: Text(
                    '缺失影响：${group.spec.hint}',
                    style: bodySmall?.copyWith(color: Colors.orange),
                  ),
                ),
            ],
          ),
        ),
      const SizedBox(height: 4),
      Text(
        '导入方法：把模型文件（保持文件名不变）放入「文件」→ 我的 iPhone → '
        'duck-ctl 文档目录（可先放进子文件夹再解压/移动），然后点「重新检查」。',
        style: bodySmall,
      ),
      const SizedBox(height: 4),
      TextButton.icon(
        onPressed: _checkingModels ? null : _recheck,
        icon: const Icon(Icons.refresh, size: 16),
        label: Text(_checkingModels ? '检查中…' : '重新检查'),
      ),
    ];
  }
}
