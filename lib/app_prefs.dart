import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// App 本地设置（应用文档目录 settings.json，与 sessions.json 同级）。
class AppPrefs {
  AppPrefs._();
  static final AppPrefs instance = AppPrefs._();

  /// 视频显示模式：'day' 白天（原始画面）/ 'night' 晚上（提亮滤镜）。
  String videoMode = 'day';

  Future<void> load() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final f = File('${dir.path}/settings.json');
      if (!f.existsSync()) return;
      final map = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      final m = map['videoMode'];
      if (m == 'day' || m == 'night') videoMode = m;
    } catch (_) {
      // 读取失败沿用默认值
    }
  }

  Future<void> save() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      await File('${dir.path}/settings.json')
          .writeAsString(jsonEncode({'videoMode': videoMode}));
    } catch (_) {
      // 写失败忽略（下次设置时再试）
    }
  }
}
