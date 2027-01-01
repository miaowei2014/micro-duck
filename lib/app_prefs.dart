import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// App 本地设置（应用文档目录 settings.json，与 sessions.json 同级）。
class AppPrefs {
  AppPrefs._();
  static final AppPrefs instance = AppPrefs._();

  /// 视频显示模式：'day' 白天（原始画面）/ 'night' 晚上（提亮滤镜）。
  String videoMode = 'day';

  /// 视频模式「识别」开关：打开后 YOLO 物体识别画框 + 标注名称。
  bool videoDetect = false;

  Future<void> load() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final f = File('${dir.path}/settings.json');
      if (!f.existsSync()) return;
      final map = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      final m = map['videoMode'];
      if (m == 'day' || m == 'night') videoMode = m;
      final d = map['videoDetect'];
      if (d is bool) videoDetect = d;
    } catch (_) {
      // 读取失败沿用默认值
    }
  }

  Future<void> save() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      await File('${dir.path}/settings.json').writeAsString(jsonEncode({
        'videoMode': videoMode,
        'videoDetect': videoDetect,
      }));
    } catch (_) {
      // 写失败忽略（下次设置时再试）
    }
  }
}
