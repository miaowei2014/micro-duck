import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';

/// 按 `<assetPrefix>/MANIFEST` 文件清单把打包资产复制到文档目录。
///
/// 一次性解包，带 `.ready` 完成标记（幂等）。MANIFEST 每行一个相对路径，
/// 由 CI 构建时用 `find` 生成（见 .github/workflows/ios-unsigned-ipa.yml）。
/// 返回解包后的目标目录绝对路径。
Future<String> materializeAssetDir({
  required String assetPrefix,
  required String subdir,
}) async {
  final docs = await getApplicationDocumentsDirectory();
  final dir = '${docs.path}/$subdir';
  final marker = File('$dir/.ready');
  if (await marker.exists()) return dir;
  final manifest =
      (await rootBundle.loadString('${assetPrefix}MANIFEST')).trim();
  await Directory(dir).create(recursive: true);
  for (final line in manifest.split('\n')) {
    final rel = line.trim();
    if (rel.isEmpty) continue;
    final data = await rootBundle.load('$assetPrefix$rel');
    final out = File('$dir/$rel');
    await out.parent.create(recursive: true);
    await out.writeAsBytes(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      flush: true,
    );
  }
  await marker.writeAsString('ok');
  return dir;
}
