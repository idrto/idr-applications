import 'package:idr_session/idr_session.dart' show TargetFqhn;
/// How an admin signs a CSR (leaf device vs intermediate CA).
enum CertSignKind {
  leaf,
  intermediate,
}

/// A zone CA issued under the enterprise root and registered on billing.
/// Its private key stays on the root admin machine.
typedef ZoneAuthority = ({
  String zone,
  String ski,
  String certPem,
  String? deviceId,
  DateTime issuedAt,
});

extension CertSignKindInfo on CertSignKind {
  String get title => switch (this) {
        CertSignKind.leaf => 'Sign leaf',
        CertSignKind.intermediate => 'Sign intermediate',
      };

  String get shortLabel => switch (this) {
        CertSignKind.leaf => 'leaf',
        CertSignKind.intermediate => 'intermediate',
      };
}

/// How this device joins a Personal or Enterprise entity.
enum EntityDeviceRole {
  /// This machine is (or will be) an admin / CA authority.
  adminCa,

  /// This machine enrolls as a Target: local key + CSR → admin signs leaf.
  enrollTarget,
}

extension EntityDeviceRoleInfo on EntityDeviceRole {
  String get title => switch (this) {
        EntityDeviceRole.adminCa => 'Admin',
        EntityDeviceRole.enrollTarget => 'This machine',
      };

  String get summary => switch (this) {
        EntityDeviceRole.adminCa =>
          'You manage the enterprise: zones, admins, devices, and certificates. '
              'Root Admin does not need a host FQHN.',
        EntityDeviceRole.enrollTarget =>
          'This device joins under an admin as a Target. Hostname / FQHN is '
              'configured only after the device is registered.',
      };
}

/// Enterprise identity — brand/company name and/or verified email.
class EnterpriseEntityProfile {
  const EnterpriseEntityProfile({
    this.adminEmail,
    this.brandName,
  });

  /// Verified admin / org email (optional if [brandName] is set).
  final String? adminEmail;

  /// Brand / company name (optional if [adminEmail] is set).
  final String? brandName;

  String get identityLabel {
    final brand = brandName?.trim() ?? '';
    if (brand.isNotEmpty) return brand;
    return adminEmail?.trim() ?? '';
  }

  /// DNS-safe org id from brand, else email local-part.
  String get brandDnsId {
    final brand = brandName?.trim() ?? '';
    final source =
        brand.isNotEmpty ? brand : (adminEmail?.split('@').first ?? 'org');
    final lower = source.trim().toLowerCase();
    final slug = lower
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    return slug.isEmpty ? 'org' : slug;
  }
}

/// Optional SP custom-domain path (CNAME → native FQHN + Let's Encrypt on Target).
class SpCustomDomainChoice {
  const SpCustomDomainChoice({
    required this.enabled,
    this.domain,
  });

  final bool enabled;
  final String? domain;

  static const disabled = SpCustomDomainChoice(enabled: false);
}

enum EnrollmentRequestStatus { pending, signed, rejected }

/// CSR enroll request from a sub-device — admin signs or rejects.
class EnrollmentRequest {
  EnrollmentRequest({
    required this.id,
    required this.hostLabel,
    required this.requesterEmail,
    required this.csrPem,
    required this.submittedAt,
    this.zonePath = const [],
    this.verifiedFqhn,
    this.entityId,
    this.subjectSki,
    this.publicJwk,
    this.status = EnrollmentRequestStatus.pending,
    this.kind = 'machine_target',
    this.target,
    this.external = false,
  });

  final String id;
  final String hostLabel;
  final String requesterEmail;
  final String csrPem;
  final DateTime submittedAt;

  /// Zone under brand, e.g. `['fin']` → host.fin--brand.idr.to
  final List<String> zonePath;
  final String? verifiedFqhn;
  final String? entityId;
  final String? subjectSki;
  final Map<String, dynamic>? publicJwk;
  EnrollmentRequestStatus status;

  /// `machine_target`, `machine_source`, or `zone_authority` (a zone key
  /// request: a zone admin's key, or a new sub-zone).
  final String kind;

  /// Source: the Target it enrolls for.
  final String? target;

  /// Source from outside the organization (an SSO user, not a member).
  final bool external;

  bool get isZoneKey => kind == 'zone_authority';

  String? get zone => zonePath.isEmpty ? null : zonePath.join('.');
  CertSignKind? signedAs;

  bool get isPending => status == EnrollmentRequestStatus.pending;

  String get zoneLabel =>
      zonePath.isEmpty ? 'organization' : zonePath.join('.');

  /// Map a control-plane enroll-list row into a typed request.
  factory EnrollmentRequest.fromApi(Map<String, dynamic> row) {
    final host = (row['host'] as String?) ?? '';
    final hostLabel = (TargetFqhn.parts(host)?.host ?? host.split('--').first)
        .split('.')
        .first;
    final publicJwk = row['publicJwk'];
    return EnrollmentRequest(
      id: (row['enrollId'] as String?) ?? (row['id'] as String?) ?? '',
      hostLabel: hostLabel.isNotEmpty ? hostLabel : 'device',
      requesterEmail: (row['requestedBy'] as String?) ?? '',
      csrPem: (row['csrPem'] as String?) ?? '',
      submittedAt: row['createdAt'] != null
          ? DateTime.tryParse(row['createdAt'].toString()) ?? DateTime.now()
          : DateTime.now(),
      zonePath: row['zone'] != null && (row['zone'] as String).isNotEmpty
          ? [(row['zone'] as String)]
          : const [],
      verifiedFqhn: host.isNotEmpty ? host : null,
      entityId: row['entityId'] as String?,
      subjectSki: (row['ski'] as String?) ?? (row['subjectSki'] as String?),
      publicJwk:
          publicJwk is Map ? Map<String, dynamic>.from(publicJwk) : null,
      kind: (row['kind'] as String?) ?? 'machine_target',
      target: row['target'] as String?,
      external: row['external'] == true,
    );
  }
}

/// Which Targets an approved Source may reach (billing `access`).
enum SourceTargetMode {
  /// Only the Target it asked for (default).
  requested,

  /// Chosen Targets ([SourceTargetAccess.targets]).
  selected,

  /// Every Target of exactly its zone, now and later (not sub-zones).
  zone,
}

class SourceTargetAccess {
  const SourceTargetAccess(this.mode, [this.targets = const []]);

  final SourceTargetMode mode;

  /// Target FQHNs or device ids (selected mode).
  final List<String> targets;

  Map<String, dynamic> toJson() => {
        'mode': mode.name,
        if (mode == SourceTargetMode.selected) 'targets': targets,
      };

  static SourceTargetAccess? fromJson(Object? json) {
    if (json is! Map) return null;
    final mode = SourceTargetMode.values
        .where((m) => m.name == json['mode'])
        .firstOrNull;
    if (mode == null) return null;
    final t = json['targets'];
    return SourceTargetAccess(
      mode,
      t is List ? t.map((e) => e.toString()).toList() : const [],
    );
  }
}

/// Inherit (global), Allow or Deny for one Source and one service.
enum ServiceRule { inherit, allow, deny }

/// One Source's settings on a Target's service policy.
class SourceServiceSettings {
  SourceServiceSettings({this.all = false, Map<String, ServiceRule>? rules})
      : rules = rules ?? {};

  /// All current and future services for this Source.
  bool all;
  final Map<String, ServiceRule> rules;

  ServiceRule rule(String service) => rules[service] ?? ServiceRule.inherit;

  Map<String, dynamic> toJson() => {
        if (all) 'all': true,
        'rules': {
          for (final e in rules.entries)
            if (e.value != ServiceRule.inherit) e.key: e.value.name,
        },
      };
}

/// A Target's service access: global defaults plus Source overrides.
///
/// Services are keyed by their permanent ID ([IdrServiceEntry.id]), never
/// by name: a rename keeps the grants, delete-and-recreate starts with none.
class TargetServicePolicy {
  TargetServicePolicy({
    this.all = false,
    Set<String>? services,
    Map<String, SourceServiceSettings>? sources,
    this.version = 0,
  })  : services = services ?? {},
        sources = sources ?? {};

  /// Every exposed service, now and later, for all authorized Sources.
  bool all;

  /// When not [all]: the services every authorized Source gets.
  final Set<String> services;

  /// Per Source SKI.
  final Map<String, SourceServiceSettings> sources;
  final int version;

  SourceServiceSettings source(String ski) =>
      sources.putIfAbsent(ski, SourceServiceSettings.new);

  /// Policies saved before service IDs name services. Re-key the names this
  /// Target has to their IDs ([idByName]); other names are dropped, so
  /// nothing is ever widened. Returns whether anything changed.
  bool migrateNames(Map<String, String> idByName) {
    final ids = idByName.values.toSet();
    String? key(String k) => ids.contains(k) ? k : idByName[k];
    var changed = false;
    for (final k in services.toList()) {
      final id = key(k);
      if (id == k) continue;
      services.remove(k);
      if (id != null) services.add(id);
      changed = true;
    }
    for (final o in sources.values) {
      for (final e in o.rules.entries.toList()) {
        final id = key(e.key);
        if (id == e.key) continue;
        o.rules.remove(e.key);
        if (id != null) o.rules[id] = e.value;
        changed = true;
      }
    }
    return changed;
  }

  /// What [ski] may use among [exposed] (before zone ceilings).
  bool allows(String ski, String service) {
    final o = sources[ski];
    final r = o?.rule(service) ?? ServiceRule.inherit;
    if (r == ServiceRule.deny) return false;
    if (r == ServiceRule.allow) return true;
    return (o?.all ?? false) || all || services.contains(service);
  }

  Map<String, dynamic> toJson() => {
        'all': all,
        'services': (services.toList()..sort()),
        'sources': {for (final e in sources.entries) e.key: e.value.toJson()},
      };

  factory TargetServicePolicy.fromJson(Object? json) {
    if (json is! Map) return TargetServicePolicy();
    final sources = <String, SourceServiceSettings>{};
    final raw = json['sources'];
    if (raw is Map) {
      for (final e in raw.entries) {
        final v = e.value;
        if (v is! Map) continue;
        final rules = <String, ServiceRule>{};
        final r = v['rules'];
        if (r is Map) {
          for (final x in r.entries) {
            final rule = ServiceRule.values
                .where((m) => m.name == x.value)
                .firstOrNull;
            if (rule != null) rules[x.key.toString()] = rule;
          }
        }
        sources[e.key.toString()] =
            SourceServiceSettings(all: v['all'] == true, rules: rules);
      }
    }
    final svc = json['services'];
    return TargetServicePolicy(
      all: json['all'] == true,
      services: svc is List ? svc.map((e) => e.toString()).toSet() : {},
      sources: sources,
      version: (json['version'] as num?)?.toInt() ?? 0,
    );
  }
}

/// A Source that may reach a Target (service policy view).
class TargetServiceSource {
  const TargetServiceSource({
    required this.ski,
    required this.host,
    this.zone,
    this.requestedBy,
    this.external = false,
  });

  final String ski;
  final String host;
  final String? zone;
  final String? requestedBy;
  final bool external;

  factory TargetServiceSource.fromJson(Map<String, dynamic> j) =>
      TargetServiceSource(
        ski: j['ski'] as String? ?? '',
        host: j['host'] as String? ?? '',
        zone: j['zone'] as String?,
        requestedBy: j['requestedBy'] as String?,
        external: j['external'] == true,
      );
}
