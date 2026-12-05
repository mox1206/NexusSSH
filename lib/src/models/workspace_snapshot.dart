enum SavedSessionKind {
  ssh('ssh'),
  local('local');

  const SavedSessionKind(this.storageValue);

  final String storageValue;

  static SavedSessionKind? fromStorage(String? raw) {
    return switch (raw) {
      'ssh' => SavedSessionKind.ssh,
      'local' => SavedSessionKind.local,
      _ => null,
    };
  }
}

/// Non-sensitive snapshot of a single open terminal tab persisted across app
/// restarts and updates. Never stores passwords, private keys, or SFTP state.
class SavedSessionSnapshot {
  const SavedSessionSnapshot({
    required this.kind,
    this.hostId = '',
    this.localShellProgram = '',
    this.localShellName = '',
    this.workingDirectory = '',
  });

  final SavedSessionKind kind;
  final String hostId;
  final String localShellProgram;
  final String localShellName;
  final String workingDirectory;

  Map<String, dynamic> toJson() => {
    'type': kind.storageValue,
    if (hostId.isNotEmpty) 'host_id': hostId,
    if (localShellProgram.isNotEmpty) 'shell_program': localShellProgram,
    if (localShellName.isNotEmpty) 'shell_name': localShellName,
    if (workingDirectory.isNotEmpty) 'working_directory': workingDirectory,
  };

  static SavedSessionSnapshot? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final kind = SavedSessionKind.fromStorage(raw['type'] as String?);
    if (kind == null) return null;
    final hostId = (raw['host_id'] as String? ?? '').trim();
    if (kind == SavedSessionKind.ssh && hostId.isEmpty) {
      return null;
    }
    return SavedSessionSnapshot(
      kind: kind,
      hostId: hostId,
      localShellProgram: (raw['shell_program'] as String? ?? '').trim(),
      localShellName: (raw['shell_name'] as String? ?? '').trim(),
      workingDirectory: (raw['working_directory'] as String? ?? '').trim(),
    );
  }
}

class WorkspaceSessionSnapshot {
  const WorkspaceSessionSnapshot({this.sessions = const []});

  static const int currentVersion = 1;

  final List<SavedSessionSnapshot> sessions;

  Map<String, dynamic> toJson() => {
    'version': currentVersion,
    'sessions': sessions.map((s) => s.toJson()).toList(),
  };

  factory WorkspaceSessionSnapshot.fromJson(dynamic raw) {
    if (raw is! Map) return const WorkspaceSessionSnapshot();
    final rawList = raw['sessions'];
    if (rawList is! List) return const WorkspaceSessionSnapshot();
    final parsed = <SavedSessionSnapshot>[];
    for (final entry in rawList) {
      final snap = SavedSessionSnapshot.fromJson(entry);
      if (snap != null) parsed.add(snap);
    }
    return WorkspaceSessionSnapshot(sessions: parsed);
  }
}
