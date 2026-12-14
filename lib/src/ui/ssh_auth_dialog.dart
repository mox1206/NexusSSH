import 'package:flutter/material.dart';
import 'package:nexus_ssh/src/models/ssh_models.dart';
import 'package:nexus_ssh/src/ui/app_theme.dart';
import 'package:nexus_ssh/src/ui/widgets/nexus_dialog_shell.dart';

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
        Center(
          child: NexusDialogShell(
            icon: Icons.verified_user_outlined,
            title: 'SSH 交互认证',
            subtitle: challenge.target,
            maxWidth: 420,
            onClose: () => submit(false),
            body: Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (challenge.instructions.isNotEmpty) ...[
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 9,
                        ),
                        decoration: BoxDecoration(
                          color: NexusColors.bgSurface,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: NexusColors.borderSubtle),
                        ),
                        child: Text(
                          challenge.instructions,
                          style: const TextStyle(
                            fontSize: 12,
                            height: 1.45,
                            color: NexusColors.textSecondary,
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                    for (final (i, p) in challenge.prompts.indexed)
                      Padding(
                        padding: EdgeInsets.only(top: i == 0 ? 0 : 12),
                        child: TextField(
                          controller: fields[i],
                          autofocus: i == 0,
                          obscureText: !p.echo,
                          autocorrect: false,
                          enableSuggestions: false,
                          enableIMEPersonalizedLearning: false,
                          style: const TextStyle(
                            fontSize: 13.2,
                            color: NexusColors.textPrimary,
                          ),
                          decoration: InputDecoration(
                            labelText: p.label.isEmpty ? '认证信息' : p.label,
                            labelStyle: const TextStyle(
                              fontSize: 12.4,
                              color: NexusColors.textSecondary,
                            ),
                            filled: true,
                            fillColor: NexusColors.bgSurface,
                            isDense: true,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 12,
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                              borderSide: const BorderSide(
                                color: NexusColors.borderSubtle,
                              ),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                              borderSide: BorderSide(
                                color: NexusColors.emerald.withValues(
                                  alpha: 0.75,
                                ),
                                width: 1.2,
                              ),
                            ),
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
            ),
            footer: Padding(
              padding: const EdgeInsets.fromLTRB(18, 2, 18, 16),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => submit(false),
                    child: const Text('取消'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () => submit(true),
                    style: FilledButton.styleFrom(
                      backgroundColor: NexusColors.emerald,
                      foregroundColor: NexusColors.bgCanvas,
                    ),
                    child: const Text(
                      '提交验证',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
