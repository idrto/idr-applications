import 'package:idr_session/idr_session.dart';
import 'package:test/test.dart';

/// Same vectors as `idr_protocol::fqhn` (Rust) and billing `target-fqhn`.
void main() {
  String def(String body) => body
      .split('--')
      .map((c) => c.codeUnits
          .map((b) => (b >= 0x61 && b <= 0x7a) || (b >= 0x30 && b <= 0x39)
              ? String.fromCharCode(b)
              : '-${b.toRadixString(16).padLeft(2, '0')}')
          .join())
      .join('--');

  void roundTrip(String host, String entity, String want) {
    expect(TargetFqhn.fromParts(host, entity), want, reason: '$host--$entity');
    expect(TargetFqhn.canonical(want), want, reason: '$want idempotent');
    final p = TargetFqhn.parts(want)!;
    expect((p.host, p.entity), (host, entity), reason: want);
  }

  test('escape-like slugs round-trip; encode only what DEF misreads', () {
    for (final (slug, kept) in [
      ('acme-40', true),
      ('acme-2e', true),
      ('acme-2d', true),
      ('acme-148092', true),
      ('a-40-2e-2d', true),
      ('acme.com', true),
      ('acme-2d40', false),
      ('a-2db', false),
      ('x-40y-2ecom', false),
      ('sp_tenant', false),
    ]) {
      for (final host in ['hq', 'm2.game.fin']) {
        roundTrip(host, slug,
            kept ? '$host--$slug.idr.to' : '${def('$host--$slug')}.idr.to');
      }
    }
    expect(TargetFqhn.fromParts('hq', 'acme-2d40'), 'hq--acme-2d2d40.idr.to');
  });

  test('Personal emails, already encoded, no double encoding', () {
    const personal = 'laptop--muzamiltest9-40gmail-2ecom.idr.to';
    expect(TargetFqhn.canonical('laptop--muzamiltest9@gmail.com'), personal);
    expect(TargetFqhn.canonical(personal), personal);
    roundTrip('ollama-box', 'syed.m.shah8989@gmail.com',
        'ollama-2dbox--syed-2em-2eshah8989-40gmail-2ecom.idr.to');
    expect(TargetFqhn.canonical('my-2dlaptop--acme.idr.to'),
        'my-laptop--acme.idr.to');
    expect(TargetFqhn.tryCanonical('hq--acme@'), isNull);
    expect(TargetFqhn.tryCanonical('hq--a--b'), isNull);
  });

  test('zone and entity of root / nested / personal names', () {
    expect(TargetFqhn.zone('m2.game.fin--acme-40.idr.to'), 'game.fin');
    expect(TargetFqhn.zone('laptop--acme.idr.to'), isNull);
    expect(TargetFqhn.parts('laptop--me-40x-2ecom.idr.to')!.entity, 'me@x.com');
    expect(TargetFqhn.parts('hq--acme-148092.idr.to')!.entity, 'acme-148092');
  });
}
