import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'ble_service.dart';
import 'ble_service_api.dart';
import 'model_service.dart';
import 'model_service_api.dart';
import 'studio_service.dart';
import 'tts_service.dart';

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
  final SpeechToText _speech = SpeechToText();
  final ModelService _model = createModelService();
  final BleSpeakerService _ble = createBleSpeakerService();
  final DuckTts _tts = DuckTts();
  final StudioService _studio = createStudioService();
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  final List<String> _sentLines = <String>[];

  StreamSubscription<String>? _studioSub;
  bool _speechReady = false;
  bool _isListening = false;
  bool _isSending = false;
  _InputMode _mode = _InputMode.voice;
  _AppMode _appMode = _AppMode.text;
  String _speechStatus = '语音识别初始化中…';
  BleDeviceInfo? _selectedDevice;
  bool _bleBusy = false;

  bool get _canQuickConnect => !_bleBusy && (_selectedDevice != null || !_ble.isConnected);

  // 视频模式状态
  WebViewController? _webController;
  bool _webLoading = false;
  String? _webError;
  String _videoStatus = '';
  String? _pressedDir;

  @override
  void initState() {
    super.initState();
    _initSpeech();
    _prepareModel();
    _warmupTts();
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

  /// 预热手机端 TTS（首次需解包 ~67MB 模型资产，提前做避免首句卡顿）。
  Future<void> _warmupTts() async {
    try {
      await _tts.init();
    } catch (e) {
      debugPrint('[duck-ctl] tts init error: $e');
    }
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
      final ok = await _speech.initialize(
        onStatus: (status) {
          if (!mounted) return;
          setState(() {
            if (status == 'done' || status == 'notListening') {
              _isListening = false;
            }
            _speechStatus = '语音：$status';
          });
        },
        onError: (error) {
          debugPrint('[duck-ctl] speech error: ${error.errorMsg}');
          if (!mounted) return;
          setState(() {
            _isListening = false;
            _speechStatus = '语音错误：${error.errorMsg}';
          });
        },
        debugLogging: false,
      );
      if (!mounted) return;
      setState(() {
        _speechReady = ok;
        _speechStatus = ok ? '语音：中文就绪（zh_CN）' : '语音：不可用（需 HTTPS/localhost 与麦克风权限）';
      });
    } catch (e) {
      debugPrint('[duck-ctl] speech init error: $e');
      if (!mounted) return;
      setState(() {
        _speechReady = false;
        _speechStatus = '语音：初始化失败';
      });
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
      await _speech.stop();
      if (mounted) {
        setState(() {
          _isListening = false;
          _speechStatus = '语音：已停止';
        });
      }
      return;
    }
    if (!_speechReady) {
      _addLine('语音识别不可用，请切换到文本输入');
      if (_appMode == _AppMode.video) {
        setState(() => _videoStatus = '语音识别不可用');
      }
      return;
    }
    try {
      setState(() {
        _isListening = true;
        _speechStatus = '语音：正在聆听中文…';
        if (_appMode == _AppMode.video) _videoStatus = '正在聆听语音…';
      });
      await _speech.listen(
        onResult: (result) {
          final words = result.recognizedWords.trim();
          if (words.isEmpty || !mounted) return;
          if (result.finalResult) {
            if (_appMode == _AppMode.video) {
              setState(() {
                _isListening = false;
                _speechStatus = '语音：已识别 $words';
                _videoStatus = '已识别：$words';
              });
              _speech.stop();
              unawaited(_sendTextValue(words));
            } else {
              _appendInput(words);
              setState(() => _speechStatus = '语音：已识别，点「发送」');
            }
          } else {
            setState(() => _speechStatus = '语音：识别中 $words');
          }
        },
        listenOptions: SpeechListenOptions(
          localeId: 'zh_CN',
          partialResults: true,
          cancelOnError: false,
          listenMode: ListenMode.dictation,
        ),
      );
    } catch (e) {
      debugPrint('[duck-ctl] listen error: $e');
      if (mounted) {
        setState(() {
          _isListening = false;
          _speechStatus = '语音：启动失败 $e';
        });
      }
    }
  }

  void _switchMode(_InputMode next) {
    if (_isListening) _speech.stop();
    setState(() {
      _mode = next;
      _isListening = false;
      _speechStatus = next == _InputMode.voice ? '语音：中文就绪（zh_CN）' : '文本输入模式';
    });
    if (next == _InputMode.text) {
      _focusNode.requestFocus();
    }
  }

  Future<void> _sendTextValue(String text) async {
    if (_isSending) return;
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      _addLine('（空输入，未发送）');
      return;
    }
    _addLine('发送：$trimmed');
    setState(() {
      _isSending = true;
      if (_appMode == _AppMode.video) _videoStatus = 'Qwen 思考中…';
    });
    try {
      final reply = await _model.ask(trimmed);
      final answer = reply.trim().isEmpty ? '（模型返回为空）' : reply.trim();
      _addLine('Qwen2.5：$answer');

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
      if (mounted) setState(() => _isSending = false);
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

  void _switchAppMode(_AppMode next) {
    if (_appMode == next) return;
    if (_isListening) {
      _speech.stop();
    }
    if (next == _AppMode.video) {
      setState(() {
        _appMode = _AppMode.video;
        _isListening = false;
        _webController = null;
        _webLoading = true;
        _webError = null;
        _videoStatus = '正在连接摄像头…';
        _speechStatus = '语音：中文就绪（zh_CN）';
      });
      unawaited(_studio.connect());
      unawaited(_initVideoWebView());
    } else {
      unawaited(_studio.disconnect());
      setState(() {
        _appMode = _AppMode.text;
        _isListening = false;
        _pressedDir = null;
        _webController = null;
        _webLoading = false;
        _webError = null;
        _videoStatus = '';
      });
    }
  }

  Future<void> _initVideoWebView() async {
    final token = await _studio.getToken();
    if (!mounted || _appMode != _AppMode.video) return;
    if (token != null) {
      try {
        await WebViewCookieManager().setCookie(WebViewCookie(
          name: 'studio_session',
          value: token,
          domain: StudioConfig.host,
          path: '/',
        ));
      } catch (e) {
        debugPrint('[duck-ctl] webview cookie error: $e');
      }
    }
    if (!mounted || _appMode != _AppMode.video) return;
    final controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.black)
      ..setNavigationDelegate(NavigationDelegate(
        onPageFinished: (url) {
          if (!mounted || _appMode != _AppMode.video) return;
          setState(() {
            _webLoading = false;
            if (_videoStatus == '正在连接摄像头…') _videoStatus = '摄像头页面已加载';
          });
        },
        onWebResourceError: (error) {
          if (!mounted || _appMode != _AppMode.video) return;
          if (error.isForMainFrame == false) return;
          setState(() {
            _webLoading = false;
            _webError = '页面加载失败：${error.description}';
          });
        },
      ));
    try {
      await controller.loadRequest(Uri.parse(StudioConfig.cameraPageUrl));
    } catch (e) {
      if (mounted && _appMode == _AppMode.video) {
        setState(() {
          _webLoading = false;
          _webError = '页面加载失败：$e';
        });
      }
      return;
    }
    if (!mounted || _appMode != _AppMode.video) return;
    setState(() => _webController = controller);
  }

  void _retryVideoPage() {
    setState(() {
      _webController = null;
      _webLoading = true;
      _webError = null;
      _videoStatus = '正在连接摄像头…';
    });
    unawaited(_initVideoWebView());
  }

  void _onDirDown(String dir, double vx, double vyaw) {
    setState(() => _pressedDir = dir);
    unawaited(_studio.startMove(vx: vx, vyaw: vyaw));
  }

  void _onDirUp(String dir) {
    if (_pressedDir != null) setState(() => _pressedDir = null);
    _studio.stopMove();
  }

  @override
  void dispose() {
    _studioSub?.cancel();
    _studio.dispose();
    _speech.cancel();
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        backgroundColor: color.inversePrimary,
        title: const Text('duck-ctl'),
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
                onSelectionChanged: (selected) => _switchAppMode(selected.first),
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
                    child: Text('暂无记录，输入文字或语音后点「发送」'),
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
          decoration: InputDecoration(
            labelText: _mode == _InputMode.voice
                ? '点下方「语音输入」说话，或在此编辑文字'
                : '输入文字',
            border: const OutlineInputBorder(),
          ),
          minLines: 1,
          maxLines: 3,
          onSubmitted: (_) => _sendText(),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            ChoiceChip(
              label: Text(_isListening ? '停止聆听' : '语音输入'),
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
                  _switchMode(_InputMode.voice);
                }
              },
            ),
            const SizedBox(width: 8),
            ChoiceChip(
              label: const Text('文本输入'),
              avatar: const Icon(Icons.keyboard, size: 18),
              selected: _mode == _InputMode.text,
              onSelected: (selected) {
                if (selected) _switchMode(_InputMode.text);
              },
            ),
            const Spacer(),
            ElevatedButton.icon(
              onPressed: _isSending ? null : _sendText,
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
    final controller = _webController;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Container(
              color: Colors.black,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (controller != null) WebViewWidget(controller: controller),
                  if (_webLoading || controller == null)
                    const Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          CircularProgressIndicator(color: Colors.white),
                          SizedBox(height: 10),
                          Text('正在加载摄像头页面…', style: TextStyle(color: Colors.white70)),
                        ],
                      ),
                    ),
                  if (_webError != null)
                    Container(
                      color: Colors.black87,
                      alignment: Alignment.center,
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            _webError!,
                            style: const TextStyle(color: Colors.white),
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 10),
                          ElevatedButton(onPressed: _retryVideoPage, child: const Text('重试')),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          _videoStatus,
          style: Theme.of(context).textTheme.bodySmall,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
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
    return SizedBox(
      width: 52 * 3,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildDirButton(context, 'up', Icons.keyboard_arrow_up, 0.25, 0, '前进'),
          Row(
            children: [
              _buildDirButton(context, 'left', Icons.keyboard_arrow_left, 0, 1.0, '左转'),
              const Spacer(),
              _buildDirButton(context, 'right', Icons.keyboard_arrow_right, 0, -1.0, '右转'),
            ],
          ),
          _buildDirButton(context, 'down', Icons.keyboard_arrow_down, -0.25, 0, '后退'),
        ],
      ),
    );
  }

  Widget _buildDirButton(
    BuildContext context,
    String dir,
    IconData icon,
    double vx,
    double vyaw,
    String label,
  ) {
    final active = _pressedDir == dir;
    final color = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      label: label,
      child: GestureDetector(
        key: Key('dir_$dir'),
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => _onDirDown(dir, vx, vyaw),
        onTapUp: (_) => _onDirUp(dir),
        onTapCancel: () => _onDirUp(dir),
        child: Container(
          width: 52,
          height: 52,
          decoration: BoxDecoration(
            color: active ? color.primary : Colors.grey.shade800.withValues(alpha: 0.9),
            shape: BoxShape.circle,
          ),
          child: Icon(icon, size: 32, color: active ? color.onPrimary : Colors.white),
        ),
      ),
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
