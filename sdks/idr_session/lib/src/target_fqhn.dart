import 'dart:convert';

/// Target FQHN: one canonical DNS-safe name, computed exactly as the agent,
/// Relay and billing do (`idr_protocol::fqhn`; same test vectors).
///
/// - [fromParts]: raw host path + raw entity (email or org slug) → canonical.
/// - [parts]: any spelling of a Target name → raw `(host, entity)`.
/// - [canonical]: product input; a name holding a character DNS cannot (`@`,
///   `_`) is the raw `host--entity`, anything else is already DNS-safe.
///
/// The raw name keeps its spelling when it is already a DNS name and every
/// component reads back as itself; otherwise every component is DEF-encoded
/// (`laptop--me@x.com` → `laptop--me-40x-2ecom.idr.to`).
abstract final class TargetFqhn {
  static const _suffix = '.idr.to';
  static final _label = RegExp(r'^(?!.*--)[a-z0-9]([a-z0-9-]*[a-z0-9])?$');

  /// Raw host path (`laptop`, `laptop.fin`) + raw entity → canonical name.
  static String fromParts(String hostPath, String entity) {
    final host = hostPath.trim().toLowerCase();
    final ent = entity.trim().toLowerCase();
    if (!_isHost(host)) throw FormatException('invalid host: $hostPath');
    if (!_isEntity(ent)) throw FormatException('invalid entity: $entity');
    final body = '$host--$ent';
    if (_keepsSpelling(host, ent)) return '$body$_suffix';
    return '${body.split('--').map(_encodeComponent).join('--')}$_suffix';
  }

  /// Any spelling of a Target name → raw `(host, entity)`; null for a classic
  /// DNS name or an invalid one.
  static ({String host, String entity})? parts(String name) {
    final c = tryCanonical(name);
    if (c == null) return null;
    final body =
        c.endsWith(_suffix) ? c.substring(0, c.length - _suffix.length) : c;
    final at = body.indexOf('--');
    if (at < 0) return null;
    return (
      host: _read(body.substring(0, at), _isHost)!,
      entity: _read(body.substring(at + 2), _isEntity)!,
    );
  }

  /// Canonical name, or throws [FormatException].
  static String canonical(String input) {
    var n = input.trim().toLowerCase();
    if (n.endsWith('.')) n = n.substring(0, n.length - 1);
    if (n.isEmpty || n.contains('/') || n.contains(':')) {
      throw FormatException('invalid name: $input');
    }
    final dns = RegExp(r'^[a-z0-9.-]+$').hasMatch(n);
    final body = n.endsWith(_suffix) ? n.substring(0, n.length - _suffix.length) : n;
    final at = body.indexOf('--');
    if (at < 0) {
      if (!dns) throw FormatException('not a DNS name: $input');
      return n;
    }
    final hostEnc = body.substring(0, at);
    final entityEnc = body.substring(at + 2);
    if (!dns) return fromParts(hostEnc, entityEnc);
    if (hostEnc.isEmpty || entityEnc.isEmpty || entityEnc.contains('--')) {
      throw FormatException('invalid host--entity: $input');
    }
    final host = _read(hostEnc, _isHost);
    final entity = _read(entityEnc, _isEntity);
    if (host == null || entity == null) {
      throw FormatException('invalid name: $input');
    }
    return fromParts(host, entity);
  }

  static String? tryCanonical(String input) {
    try {
      return canonical(input);
    } on FormatException {
      return null;
    }
  }

  /// `laptop.fin.apac--acme.idr.to` → `fin.apac`; root Target → null.
  static String? zone(String name) {
    final host = parts(name)?.host ?? name.trim().toLowerCase().split('--').first;
    final dot = host.indexOf('.');
    return dot < 0 ? null : host.substring(dot + 1);
  }

  static bool _keepsSpelling(String host, String entity) {
    bool dns(String s) => s.split('.').every(_isLabel);
    return dns(host) &&
        dns(entity) &&
        _read(host, _isHost) == host &&
        _read(entity, _isEntity) == entity;
  }

  /// Valid DEF for a valid value → that value; else the spelling itself.
  static String? _read(String enc, bool Function(String) valid) {
    final raw = _decodeComponent(enc);
    if (raw != null && valid(raw)) return raw;
    return valid(enc) ? enc : null;
  }

  static bool _isLabel(String l) => l.length <= 63 && _label.hasMatch(l);

  static bool _isHost(String h) => h.split('.').every(_isLabel);

  static bool _isEntity(String e) {
    if (e.isEmpty || e.length > 254 || e.contains('--')) return false;
    bool label(String l, String extra) =>
        l.isNotEmpty &&
        l.length <= 63 &&
        RegExp(r'^[a-z0-9]').hasMatch(l) &&
        RegExp(r'[a-z0-9]$').hasMatch(l) &&
        l.split('').every((c) => RegExp(r'[a-z0-9-]').hasMatch(c) || extra.contains(c));
    final at = e.indexOf('@');
    if (at >= 0) {
      final local = e.substring(0, at);
      final domain = e.substring(at + 1);
      return local.isNotEmpty &&
          RegExp(r'^[a-z0-9._%+-]+$').hasMatch(local) &&
          domain.split('.').every((l) => label(l, ''));
    }
    return e.split('.').every((l) => label(l, '_'));
  }

  static String _encodeComponent(String s) {
    final out = StringBuffer();
    for (final b in utf8.encode(s.toLowerCase())) {
      final literal = (b >= 0x61 && b <= 0x7a) || (b >= 0x30 && b <= 0x39);
      out.write(literal ? String.fromCharCode(b) : '-${b.toRadixString(16).padLeft(2, '0')}');
    }
    return out.toString();
  }

  static String? _decodeComponent(String s) {
    final bytes = <int>[];
    int nibble(int c) => c >= 0x30 && c <= 0x39
        ? c - 0x30
        : (c >= 0x61 && c <= 0x66 ? c - 0x61 + 10 : -1);
    for (var i = 0; i < s.length;) {
      final c = s.codeUnitAt(i);
      if ((c >= 0x61 && c <= 0x7a) || (c >= 0x30 && c <= 0x39)) {
        bytes.add(c);
        i++;
        continue;
      }
      if (c != 0x2d || i + 3 > s.length) return null;
      final hi = nibble(s.codeUnitAt(i + 1));
      final lo = nibble(s.codeUnitAt(i + 2));
      if (hi < 0 || lo < 0) return null;
      bytes.add(hi * 16 + lo);
      i += 3;
    }
    try {
      return utf8.decode(bytes);
    } on FormatException {
      return null;
    }
  }
}
