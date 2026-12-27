import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:flutter_application_1/main.dart';

void main() {
  testWidgets('voice/text input sends typed text', (WidgetTester tester) async {
    await tester.pumpWidget(const DuckCtlApp());
    await tester.pumpAndSettle();

    expect(find.text('duck-ctl 语音/文字输入'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    expect(find.byIcon(Icons.mic), findsOneWidget);

    await tester.enterText(find.byType(TextField), '你好 duck-ctl');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    expect(find.textContaining('发送：你好 duck-ctl'), findsOneWidget);
  });
}
