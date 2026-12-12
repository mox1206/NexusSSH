import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_ssh/src/models/ssh_models.dart';
import 'package:nexus_ssh/src/ui/ssh_auth_dialog.dart';

void main() {
  testWidgets(
    'SSH challenge preserves order, masks sensitive fields and clears answers',
    (tester) async {
      final event = SessionStatusEvent.fromJson({
        'type': 'auth_prompt',
        'session_id': 'demo',
        'request_id': 'request',
        'instructions': 'Complete verification',
        'target': 'demo@10.0.1.1:22',
        'prompts': [
          ['Account', true],
          ['One-time code', false],
        ],
      });
      final responses = <List<String>?>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SshAuthDialog(
              challenge: event.authChallenge!,
              onSubmit: responses.add,
            ),
          ),
        ),
      );
      final inputs = find.byType(TextField);
      expect(tester.widget<TextField>(inputs.first).obscureText, isFalse);
      expect(tester.widget<TextField>(inputs.last).obscureText, isTrue);
      await tester.enterText(inputs.first, 'demo');
      await tester.enterText(inputs.last, 'sample');
      await tester.tap(find.text('提交验证'));
      await tester.pump();
      expect(responses.single, ['demo', 'sample']);
      expect(tester.widget<TextField>(inputs.last).controller!.text, isEmpty);
      await tester.tap(find.text('取消'));
      expect(responses.last, isNull);
    },
  );
}
