import 'package:idr_target/idr_target.dart';
import 'package:test/test.dart';

/// Enterprise V1 SDK conversions (U-05 labels, U-59 enums/policy round trip).
void main() {
  test('U-05 host/zone labels: DNS labels without "--"', () {
    for (final ok in ['fin', 'game-x', 'a1', 'a' * 63]) {
      expect(EnterpriseFqhn.isValidZoneLabel(ok), isTrue, reason: ok);
    }
    for (final bad in ['', '-a', 'a-', 'Fin', 'a_b', 'fin--evil', 'h--a']) {
      expect(EnterpriseFqhn.isValidZoneLabel(bad), isFalse, reason: bad);
      expect(EnterpriseFqhn.isValidHostLabel(bad), isFalse, reason: bad);
    }
    expect(EnterpriseFqhn.isValidHostLabel('laptop.fin'), isFalse);
    expect(EnterpriseFqhn.parseZonePath(' Game.FIN '), ['game', 'fin']);
  });

  test('U-59 Source access round trip; unknown mode is null, not a grant', () {
    for (final a in [
      const SourceTargetAccess(SourceTargetMode.requested),
      const SourceTargetAccess(SourceTargetMode.zone),
      const SourceTargetAccess(SourceTargetMode.selected, ['t1.fin--acme.idr.to']),
    ]) {
      final back = SourceTargetAccess.fromJson(a.toJson())!;
      expect(back.mode, a.mode);
      expect(back.targets, a.targets);
    }
    expect(SourceTargetAccess.fromJson({'mode': 'everything'}), isNull);
    expect(SourceTargetAccess.fromJson('zone'), isNull);
    expect(SourceTargetAccess.fromJson(null), isNull);
  });

  test('U-59 service policy round trip; unknown rules dropped (inherit)', () {
    final p = TargetServicePolicy.fromJson({
      'all': false,
      'services': ['ssh'],
      'version': 4,
      'sources': {
        'ski-a': {
          'rules': {'ssh': 'deny', 'postgresql': 'allow', 'http': 'superuser'},
        },
        'ski-b': {'all': true},
        'ski-c': 'garbage',
      },
    });
    expect(p.version, 4);
    expect(p.sources.keys, ['ski-a', 'ski-b']);
    expect(p.sources['ski-a']!.rule('http'), ServiceRule.inherit);
    final back = TargetServicePolicy.fromJson(p.toJson());
    expect(back.toJson(), p.toJson());
    expect(TargetServicePolicy.fromJson(null).toJson(), {
      'all': false,
      'services': <String>[],
      'sources': <String, Object>{},
    });
  });

  test('U-47..U-51 effective access: deny > allow > Source all > global', () {
    final p = TargetServicePolicy(
      services: {'ssh'},
      sources: {
        'a': SourceServiceSettings(rules: {'ssh': ServiceRule.deny}),
        'b': SourceServiceSettings(all: true, rules: {'db': ServiceRule.deny}),
        'c': SourceServiceSettings(rules: {'db': ServiceRule.allow}),
      },
    );
    expect(p.allows('a', 'ssh'), isFalse, reason: 'deny beats global allow');
    expect(p.allows('b', 'web'), isTrue, reason: 'Source all');
    expect(p.allows('b', 'db'), isFalse, reason: 'deny beats Source all');
    expect(p.allows('c', 'db'), isTrue);
    expect(p.allows('c', 'web'), isFalse, reason: 'default deny');
    expect(p.allows('unknown', 'ssh'), isTrue, reason: 'global');
    expect(p.allows('unknown', 'web'), isFalse);
    p.all = true;
    expect(p.allows('a', 'ssh'), isFalse, reason: 'deny beats global all');
    expect(p.allows('unknown', 'future'), isTrue);
  });
}
