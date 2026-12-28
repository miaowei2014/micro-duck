import 'package:material_ui/material_ui.dart';
import 'package:speech_to_text/speech_to_text.dart';

import 'ble_service.dart';
import 'ble_service_api.dart';
import 'model_service.dart';
import 'model_service_api.dart';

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
      home: const VoiceInputPage(title: 'duck-ctl 语音/文字输入'),
    );
  }
}

class VoiceInputPage extends StatefulWidget {
  const VoiceInputPage({super.key, required this.title});

  final String title;

  @override
  State<VoiceInputPage> createState() => _VoiceInputPageState();
}

class _VoiceInputPageState extends State<VoiceInputPage> {
  final SpeechToText _speech = SpeechToText();
  final ModelService _model = createModelService();
  final BleSpeakerService _ble = createBleSpeakerService();
  final TextEditingController _controller = TextEditingController();
  final List<String> _sentLines = <String>[];

  bool _speechReady = false;
  bool _isListening = false;
  bool _isSending = false;
  String _status = '正在初始化语音识别…';
  String? _localeId;
  List<String> _locales = <String>['zh_CN', 'en_US'];

  @override
  void initState() {
    super.initState();
    _initSpeech();
    _prepareModel();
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
            _status = '语音状态：$status';
          });
        },
        onError: (error) {
          debugPrint('[duck-ctl] speech error: ${error.errorMsg}');
          if (!mounted) return;
          setState(() {
            _isListening = false;
            _status = '语音错误：${error.errorMsg}';
          });
        },
        debugLogging: false,
      );

      final List<String> deviceLocales = <String>[];
      if (ok) {
        try {
          final locales = await _speech.locales();
          for (final l in locales) {
            final id = l.localeId;
            if (id.isNotEmpty && !deviceLocales.contains(id)) {
              deviceLocales.add(id);
            }
          }
        } catch (e) {
          debugPrint('[duck-ctl] locales error: $e');
        }
      }

      final merged = <String>{'zh_CN', 'en_US', ...deviceLocales}.toList();
      final preferred = deviceLocales.contains('zh_CN')
          ? 'zh_CN'
          : (deviceLocales.contains('en_US') ? 'en_US' : merged.first);

      if (!mounted) return;
      setState(() {
        _speechReady = ok;
        _locales = merged;
        _localeId = preferred;
        _status = ok
            ? '就绪：点麦克风说语音，或直接输入文字后点「发送」'
            : '语音识别不可用：需 HTTPS/localhost 与麦克风权限，仍可手动输入文字';
      });
    } catch (e) {
      debugPrint('[duck-ctl] init error: $e');
      if (!mounted) return;
      setState(() {
        _speechReady = false;
        _status = '语音识别初始化失败（$e），仍可手动输入文字';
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

  void _sendLine(String text) {
    final line = '[${_timestamp()}] $text';
    debugPrint('[duck-ctl] $text');
    setState(() {
      _sentLines.insert(0, line);
    });
  }

  void _appendToInput(String text) {
    final existing = _controller.text.trim();
    _controller.text = existing.isEmpty ? text : '$existing $text';
    _controller.selection = TextSelection.fromPosition(
      TextPosition(offset: _controller.text.length),
    );
  }

  Future<void> _toggleListening() async {
    if (_isListening) {
      await _speech.stop();
      if (mounted) setState(() => _isListening = false);
      return;
    }

    if (!_speechReady) {
      _sendLine('语音识别不可用，请直接输入文字');
      return;
    }

    try {
      setState(() {
        _isListening = true;
        _status = '正在聆听…（说完自动识别并发送，或再次点麦克风结束）';
      });

      await _speech.listen(
        onResult: (result) {
          final words = result.recognizedWords.trim();
          if (words.isEmpty || !mounted) return;
          if (result.finalResult) {
            _appendToInput(words);
            _sendLine('语音发送：$words');
            setState(() => _status = '已识别并发送');
          } else {
            setState(() => _status = '识别中：$words');
          }
        },
        listenOptions: SpeechListenOptions(
          localeId: _localeId,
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
          _status = '启动语音识别失败：$e';
        });
      }
    }
  }

  Future<void> _sendText() async {
    if (_isSending) return;
    final text = _controller.text.trim();
    if (text.isEmpty) {
      _sendLine('（空输入，未发送）');
      return;
    }
    _sendLine('发送：$text');
    _controller.clear();

    setState(() => _isSending = true);
    try {
      final reply = await _model.ask(text);
      final answer = reply.trim().isEmpty ? '（模型返回为空）' : reply.trim();
      _sendLine('Qwen2.5：$answer');

      final bleOk = await _ble.sendText(answer);
      _sendLine(bleOk ? '蓝牙已发送 → duck 扬声器' : '蓝牙未发送：${_ble.status}');
    } catch (e) {
      _sendLine('Qwen2.5 回复失败：$e');
    } finally {
      if (mounted) setState(() => _isSending = false);
    }
  }

  Future<void> _connectBle() async {
    await _ble.connect();
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _speech.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
        title: Text(widget.title),
      ),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Text('识别语言：'),
                const SizedBox(width: 8),
                DropdownButton<String>(
                  value: _localeId,
                  items: _locales
                      .map((locale) => DropdownMenuItem<String>(
                            value: locale,
                            child: Text(locale),
                          ))
                      .toList(),
                  onChanged: (value) =>
                      setState(() => _localeId = value),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(_status, style: Theme.of(context).textTheme.bodyMedium),
            const SizedBox(height: 4),
            Text(
              _model.status,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 4),
            Text(
              _ble.status,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _controller,
              decoration: const InputDecoration(
                labelText: '输入文字（或点击麦克风后说话）',
                border: OutlineInputBorder(),
              ),
              minLines: 1,
              maxLines: 3,
              onSubmitted: (_) => _sendText(),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: _connectBle,
                  icon: const Icon(Icons.bluetooth),
                  label: const Text('连接蓝牙'),
                ),
                ElevatedButton.icon(
                  onPressed: _toggleListening,
                  icon: Icon(
                    _isListening ? Icons.stop : Icons.mic,
                    color: _isListening ? Colors.red : null,
                  ),
                  label: Text(_isListening ? '停止识别' : '麦克风语音输入'),
                ),
                ElevatedButton.icon(
                  onPressed: _isSending ? null : _sendText,
                  icon: _isSending
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.send),
                  label: Text(_isSending ? 'Qwen2.5 回复中…' : '发送'),
                ),
                TextButton.icon(
                  onPressed: () => setState(() => _sentLines.clear()),
                  icon: const Icon(Icons.delete_outline),
                  label: const Text('清空记录'),
                ),
              ],
            ),
            const SizedBox(height: 20),
            Text(
              '发送记录（同时输出到终端日志）：',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Flexible(
              fit: FlexFit.loose,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 120),
                child: Container(
                  decoration: BoxDecoration(
                    border: Border.all(color: Colors.grey.shade400),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  padding: const EdgeInsets.all(10),
                  child: _sentLines.isEmpty
                      ? const Center(
                          child: Text('暂无记录，点击麦克风说话或输入文字后点「发送」'),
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
    );
  }
}
