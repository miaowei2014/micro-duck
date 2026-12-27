import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:flutter_application_1/main.dart';

void main() {
  testWidgets('voice/text input UI loads and accepts text',
      (WidgetTester tester) async {
    // 给测试更大的视口，避免不同平台字体度量导致布局溢出
    tester.view.physicalSize = const Size(1000, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const DuckCtlApp());
    await tester.pumpAndSettle();

    expect(find.text('duck-ctl 语音/文字输入'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    expect(find.byIcon(Icons.mic), findsOneWidget);
    expect(find.text('发送'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '你好 duck-ctl');
    expect(find.text('你好 duck-ctl'), findsOneWidget);
  });
}
