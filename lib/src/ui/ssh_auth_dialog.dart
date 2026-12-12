import 'package:flutter/material.dart';
import 'package:nexus_ssh/src/models/ssh_models.dart';

/// RFC 4256 prompts stay outside the PTY, scrollback, history and MCP.
class SshAuthDialog extends StatefulWidget {
  const SshAuthDialog({
    super.key,
    required this.challenge,
    required this.onSubmit,
  });
  final AuthChallenge challenge;
  final ValueChanged<List<String>?> onSubmit;

  @override
  State<SshAuthDialog> createState() => _SshAuthDialogState();
}

class _SshAuthDialogState extends State<SshAuthDialog> {
  late final fields = [
    for (final _ in widget.challenge.prompts) TextEditingController(),
  ];
  void submit(bool accept) {
    final answers = accept ? fields.map((c) => c.text).toList() : null;
    for (final field in fields) {
      field.clear();
    }
    widget.onSubmit(answers);
  }

  @override
  void dispose() {
    for (final field in fields) {
      field.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final challenge = widget.challenge;
    return Stack(
      fit: StackFit.expand,
      children: [
        const ModalBarrier(dismissible: false, color: Colors.black54),
        AlertDialog(
          scrollable: true,
          title: const Text('SSH 交互认证'),
          content: SizedBox(
            width: 400,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(challenge.target),
                if (challenge.instructions.isNotEmpty)
                  Text(challenge.instructions),
                for (final (i, p) in challenge.prompts.indexed)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: TextField(
                      controller: fields[i],
                      autofocus: i == 0,
                      obscureText: !p.echo,
                      autocorrect: false,
                      enableSuggestions: false,
                      enableIMEPersonalizedLearning: false,
                      decoration: InputDecoration(
                        labelText: p.label.isEmpty ? '认证信息' : p.label,
                      ),
                      textInputAction: i + 1 == fields.length
                          ? TextInputAction.done
                          : TextInputAction.next,
                      onSubmitted: (_) {
                        if (i + 1 == fields.length) submit(true);
                      },
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => submit(false), child: const Text('取消')),
            FilledButton(
              onPressed: () => submit(true),
              child: const Text('提交验证'),
            ),
          ],
        ),
      ],
    );
  }
}
