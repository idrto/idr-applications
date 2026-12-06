import 'package:idr_target/src/agent/toml_writer.dart';
import 'package:idr_target/src/auth/session_store.dart';
import 'package:idr_target/src/registration/enrollment_models.dart';
import 'package:idr_target/src/services/service_entry.dart';
import 'package:idr_target/src/services/services_manager.dart';
import 'package:test/test.dart';

import 'support/memory_storage.dart';

/// Permanent service IDs (Enterprise V1 fix 2): grants name IDs, not names.
void main() {
  final uuid = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$');

  test('entries saved before IDs get one on load, once, and keep it', () async {
    final store = SessionStore(storage: MemoryStorage());
    await store.writeJson('services', {
      'entries': [
        {'name': 'ollama', 'baseUrl': 'http://127.0.0.1:11434'},
      ],
    });
    final a = ServicesManager(store: store);
    await a.load();
    final id = a.services.single.id;
    expect(id, matches(uuid));

    // A restart (new manager, same store) sees the same ID.
    final b = ServicesManager(store: store);
    await b.load();
    expect(b.services.single.id, id);
  });

  test('rename keeps the ID; delete and recreate gets a new one', () async {
    final m = ServicesManager(store: SessionStore(storage: MemoryStorage()));
    await m.add(IdrServiceEntry(name: 'ollama', baseUrl: 'http://127.0.0.1:11434'));
    final id = m.services.single.id;

    expect(await m.rename('ollama', 'llm'), isNull);
    expect(m.services.single.name, 'llm');
    expect(m.services.single.id, id);

    await m.add(IdrServiceEntry(name: 'other', baseUrl: 'http://127.0.0.1:1'));
    expect(await m.rename('llm', 'other'), 'Name already used');

    await m.remove('llm');
    await m.add(IdrServiceEntry(name: 'llm', baseUrl: 'http://127.0.0.1:11434'));
    final again = m.services.firstWhere((s) => s.name == 'llm');
    expect(again.id, isNot(id));
  });

  test('agent config carries the ID', () {
    final s = IdrServiceEntry(
      id: '0190A000-0000-7000-8000-000000000001',
      name: 'ollama',
      baseUrl: 'http://127.0.0.1:11434',
    );
    final toml = TomlWriter(
      fqhn: 'laptop--acme.idr.to',
      agentRegion: 'eu',
      usingParty: 'a@acme.test',
      discoveryUrl: 'https://example/x',
      discoveryKey: 'k',
      services: [s],
    ).toToml();
    expect(toml, contains('id = "0190a000-0000-7000-8000-000000000001"'));
  });

  test('a policy saved by name is re-keyed to IDs without widening', () {
    const ollama = '0190a000-0000-7000-8000-00000000000a';
    const ssh = '0190a000-0000-7000-8000-00000000000c';
    final p = TargetServicePolicy(
      services: {'ollama', 'gone'},
      sources: {
        's1': SourceServiceSettings(rules: {'ssh': ServiceRule.allow, ollama: ServiceRule.deny}),
      },
    );
    expect(p.migrateNames({'ollama': ollama, 'ssh': ssh}), isTrue);
    expect(p.services, {ollama});
    expect(p.sources['s1']!.rules, {ssh: ServiceRule.allow, ollama: ServiceRule.deny});
    expect(p.migrateNames({'ollama': ollama, 'ssh': ssh}), isFalse);
  });
}
