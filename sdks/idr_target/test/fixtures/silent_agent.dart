// Stands in for a target-agent that never answers on its profile pipe (an
// older build without ADR-0020 IPC): it just stays alive.
Future<void> main() => Future<void>.delayed(const Duration(minutes: 2));
