import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:flutter_application_1/main.dart';

void main() {
  testWidgets('UI shows bluetooth status, records, input and mode switches',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const DuckCtlApp());
    await tester.pumpAndSettle();

    expect(find.text('duck-ctl'), findsOneWidget);
    expect(find.text('文本模式'), findsOneWidget);
    expect(find.text('视频模式'), findsOneWidget);
    expect(find.text('发送记录'), findsOneWidget);
    expect(find.text('清空记录'), findsOneWidget);
    expect(find.text('聊天模式'), findsOneWidget);
    expect(find.text('问答模式'), findsOneWidget);
    expect(find.text('发送'), findsOneWidget);
    // 默认聊天模式：发送按钮自动灰掉（禁用），靠语音停顿自动发送。
    final sendBtn = tester.widget<ElevatedButton>(
        find.widgetWithText(ElevatedButton, '发送'));
    expect(sendBtn.onPressed, isNull);
    expect(find.text('扫描'), findsOneWidget);
    expect(find.text('连接'), findsOneWidget);
    expect(find.textContaining('未选择蓝牙'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('连接蓝牙'), findsNothing);

    await tester.enterText(find.byType(TextField), '你好 duck-ctl');
    expect(find.text('你好 duck-ctl'), findsOneWidget);
  });
}
