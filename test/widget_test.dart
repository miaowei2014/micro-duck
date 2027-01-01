import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:flutter_application_1/joystick_pad.dart';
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
    expect(find.text('语音聊天'), findsOneWidget);
    expect(find.text('问答模式'), findsOneWidget);
    expect(find.text('发送'), findsOneWidget);
    // 默认语音聊天模式：发送按钮自动灰掉（禁用），靠语音停顿自动发送；
    // 输入框只读，键盘不弹出（自动语音输入）。
    final sendBtn = tester.widget<ElevatedButton>(
        find.widgetWithText(ElevatedButton, '发送'));
    expect(sendBtn.onPressed, isNull);
    expect(find.text('扫描'), findsOneWidget);
    expect(find.text('连接'), findsOneWidget);
    expect(find.textContaining('未选择蓝牙'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('连接蓝牙'), findsNothing);

    // 语音聊天模式：输入框只读 → iPhone 键盘不弹出，识别结果仅展示。
    final voiceField =
        tester.widget<TextField>(find.byType(TextField));
    expect(voiceField.readOnly, isTrue);

    // 切到问答模式后恢复键盘输入。
    await tester.tap(find.widgetWithText(ChoiceChip, '问答模式'));
    await tester.pumpAndSettle();
    final textField =
        tester.widget<TextField>(find.byType(TextField));
    expect(textField.readOnly, isFalse);

    await tester.enterText(find.byType(TextField), '你好 duck-ctl');
    expect(find.text('你好 duck-ctl'), findsOneWidget);
  });

  testWidgets('摇杆圆环内拖动输出方向，松手回中并停止', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(600, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final moves = <(double, double)>[];
    var ended = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: JoystickPad(
            onChange: (nx, ny) => moves.add((nx, ny)),
            onEnd: () => ended++,
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('joystick_pad')), findsOneWidget);

    // 向上拖 → ny 为负（前进方向）。
    await tester.timedDrag(
      find.byKey(const Key('joystick_pad')),
      const Offset(0, -80),
      const Duration(milliseconds: 300),
    );
    await tester.pumpAndSettle();

    expect(moves, isNotEmpty);
    expect(moves.last.$2, lessThan(-0.5), reason: '上拖 ny 应为负');
    expect(moves.last.$1, inInclusiveRange(-0.2, 0.2), reason: '水平应接近 0');
    expect(ended, 1, reason: '松手应回调 onEnd');
  });
}
