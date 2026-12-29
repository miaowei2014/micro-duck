import 'package:material_ui/material_ui.dart';
import 'package:speech_to_text/speech_to_text.dart';

import 'ble_service.dart';
import 'ble_service_api.dart';
import 'camera_view.dart';
import 'model_service.dart';
import 'model_service_api.dart';

enum _InputMode { voice, text }
enum _DisplayMode { records, video }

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
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  final List<String> _sentLines = <String>[];

  bool _speechReady = false;
  bool _isListening = false;
  bool _isSending = false;
  _InputMode _mode = _InputMode.voice;
  _DisplayMode _displayMode = _DisplayMode.records;
  String _speechStatus = '语音识别初始化中…';

  @override
  void initState() {
    super.initState();
    _initSpeech();
    _prepareModel();
    _ble.connect().then((_) {
      if (mounted) setState(() {});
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
      return;
    }
    try {
      setState(() {
        _isListening = true;
        _speechStatus = '语音：正在聆听中文…';
      });
      await _speech.listen(
        onResult: (result) {
          final words = result.recognizedWords.trim();
          if (words.isEmpty || !mounted) return;
          if (result.finalResult) {
            _appendInput(words);
            setState(() => _speechStatus = '语音：已识别，点「发送」');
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

  Future<void> _sendText() async {
    if (_isSending) return;
    final text = _controller.text.trim();
    if (text.isEmpty) {
      _addLine('（空输入，未发送）');
      return;
    }
    _addLine('发送：$text');
    _controller.clear();

    setState(() => _isSending = true);
    try {
      final reply = await _model.ask(text);
      final answer = reply.trim().isEmpty ? '（模型返回为空）' : reply.trim();
      _addLine('Qwen2.5：$answer');

      final bleOk = await _ble.sendText(answer);
      _addLine(bleOk ? '蓝牙已发送 → duck 扬声器' : '蓝牙未发送：${_ble.status}');
    } catch (e) {
      _addLine('Qwen2.5 回复失败：$e');
    } finally {
      if (mounted) setState(() => _isSending = false);
    }
  }

  @override
  void dispose() {
    _speech.cancel();
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme;
    final height = MediaQuery.sizeOf(context).height;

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
              // 第一行：只显示蓝牙状态，不提供连接按钮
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
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              // 第二排到屏幕 50%：发送记录
              SizedBox(
                height: height * 0.5,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          _displayMode == _DisplayMode.records ? '发送记录' : 'duck 摄像头',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const Spacer(),
                        TextButton.icon(
                          onPressed: () => setState(() {
                            _displayMode = _displayMode == _DisplayMode.records
                                ? _DisplayMode.video
                                : _DisplayMode.records;
                          }),
                          icon: Icon(
                            _displayMode == _DisplayMode.records
                                ? Icons.videocam
                                : Icons.list_alt,
                            size: 18,
                          ),
                          label: Text(_displayMode == _DisplayMode.records ? '视频' : '记录'),
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                        ),
                      ],
                    ),
                    if (_displayMode == _DisplayMode.records) ...[
                      const SizedBox(height: 2),
                      Text(
                        '${_model.status} · $_speechStatus',
                        style: Theme.of(context).textTheme.bodySmall,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                    const SizedBox(height: 8),
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: _displayMode == _DisplayMode.video
                            ? DuckCameraView(ble: _ble)
                            : Container(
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
                                        itemBuilder: (context, index) =>
                                            Text(_sentLines[index]),
                                      ),
                              ),
                      ),
                    ),
                  ],
                ),
              ),
              // 清空记录按钮（位于发送记录与输入框之间）
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: (_sentLines.isEmpty || _displayMode == _DisplayMode.video)
                      ? null
                      : () => setState(() => _sentLines.clear()),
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
              // 输入文字框（紧接发送记录区）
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
              const Spacer(),
              const SizedBox(height: 12),
              // 语音输入 / 文本输入 模式切换 + 发送按钮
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
          ),
        ),
      ),
    );
  }
}
