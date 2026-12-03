import 'package:flutter/widgets.dart';
import 'package:nexus_ssh/src/mcp/mcp_service.dart';

/// Optional InheritedWidget providing [McpService] down the widget tree without
/// coupling [WorkspaceScreen], [SettingsDialog], or [AppController] to MCP.
class McpScope extends InheritedWidget {
  const McpScope({
    super.key,
    required this.service,
    required super.child,
  });

  final McpService? service;

  static McpService? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<McpScope>()?.service;
  }

  /// Non-subscribing lookup safe to call inside `initState` and key handlers.
  static McpService? peekOf(BuildContext context) {
    return context.getInheritedWidgetOfExactType<McpScope>()?.service;
  }

  @override
  bool updateShouldNotify(McpScope oldWidget) => service != oldWidget.service;
}
