import 'ip_profile_model.dart';
import 'ipv4_utils.dart';

/// Represents an inbound subnet/VLAN suggestion passed via CLI flags
/// (`--suggest-subnet`, `--vlan`, `--label`, `--switch-name`) or loopback IPC
/// from Socket Scout.
class InboundSubnetSuggestion {
  final String rawSubnet;
  final String sourceIp;
  final int cidrPrefix;
  final int? vlanId;
  final String? label;
  final String? switchName;

  const InboundSubnetSuggestion({
    required this.rawSubnet,
    required this.sourceIp,
    required this.cidrPrefix,
    this.vlanId,
    this.label,
    this.switchName,
  });

  static String? _readArgValue(List<String> args, String flag) {
    for (var i = 0; i < args.length; i++) {
      final arg = args[i];
      if (arg == flag && i + 1 < args.length) {
        return args[i + 1].trim();
      }
      if (arg.startsWith('$flag=')) {
        return arg.substring(flag.length + 1).trim();
      }
    }
    return null;
  }

  /// Parses CLI arguments such as:
  /// `--suggest-subnet 10.101.50.1/24 --vlan 50 --label "Core Switch"`
  static InboundSubnetSuggestion? fromArgs(List<String> args) {
    final subnetRaw = _readArgValue(args, '--suggest-subnet');
    if (subnetRaw == null || subnetRaw.isEmpty) return null;

    final vlanRaw = _readArgValue(args, '--vlan');
    final parsedVlan = vlanRaw != null ? int.tryParse(vlanRaw) : null;
    final vlan =
        (parsedVlan != null && parsedVlan >= 1 && parsedVlan <= 4094)
            ? parsedVlan
            : null;

    final label = _readArgValue(args, '--label');
    final switchName = _readArgValue(args, '--switch-name');

    return parse(
      subnet: subnetRaw,
      vlanId: vlan,
      label: (label != null && label.isNotEmpty) ? label : null,
      switchName:
          (switchName != null && switchName.isNotEmpty) ? switchName : null,
    );
  }

  /// Parses a JSON payload (e.g. from `SuiteControlServer` IPC `suggest-subnet`).
  static InboundSubnetSuggestion? fromJson(Map<String, dynamic> map) {
    final subnetRaw = (map['subnet'] ?? map['suggestSubnet'] ?? '') as String;
    if (subnetRaw.trim().isEmpty) return null;
    final rawVlan = map['vlan'] ?? map['vlanId'];
    final parsedVlan = rawVlan is num
        ? rawVlan.toInt()
        : (rawVlan is String ? int.tryParse(rawVlan.trim()) : null);
    final vlan =
        (parsedVlan != null && parsedVlan >= 1 && parsedVlan <= 4094)
            ? parsedVlan
            : null;
    final label = (map['label'] as String?)?.trim();
    final switchName = (map['switchName'] as String?)?.trim();
    return parse(
      subnet: subnetRaw.trim(),
      vlanId: vlan,
      label: (label != null && label.isNotEmpty) ? label : null,
      switchName:
          (switchName != null && switchName.isNotEmpty) ? switchName : null,
    );
  }

  static InboundSubnetSuggestion? parse({
    required String subnet,
    int? vlanId,
    String? label,
    String? switchName,
  }) {
    final parts = subnet.trim().split('/');
    final ip = parts.first.trim();
    if (!Ipv4Utils.isValidIpv4(ip)) return null;
    final prefix = parts.length > 1 ? int.tryParse(parts[1].trim()) : 24;
    if (prefix == null || prefix < 1 || prefix > 32) return null;
    return InboundSubnetSuggestion(
      rawSubnet: '$ip/$prefix',
      sourceIp: ip,
      cidrPrefix: prefix,
      vlanId: vlanId,
      label: label,
      switchName: switchName,
    );
  }

  String get subnetMask => Ipv4Utils.cidrToMask(cidrPrefix);

  int get _networkInt {
    final ipInt = Ipv4Utils.ipToInt(sourceIp)!;
    final maskInt = Ipv4Utils.ipToInt(subnetMask)!;
    return (ipInt & maskInt) & 0xFFFFFFFF;
  }

  int get _broadcastInt {
    final maskInt = Ipv4Utils.ipToInt(subnetMask)!;
    return (_networkInt | (~maskInt & 0xFFFFFFFF)) & 0xFFFFFFFF;
  }

  String get networkAddress => Ipv4Utils.intToIp(_networkInt);

  String get networkCidr => '$networkAddress/$cidrPrefix';

  /// Picks an available host IPv4 address in the target subnet that avoids
  /// colliding with [sourceIp] (e.g. switch management IP).
  String get suggestedHostIp {
    if (cidrPrefix >= 31) return sourceIp;
    final sourceInt = Ipv4Utils.ipToInt(sourceIp)!;
    final firstUsable = _networkInt + 1;
    final lastUsable = _broadcastInt - 1;
    final usableCount = lastUsable - firstUsable + 1;

    if (usableCount >= 100) {
      final preferred = _networkInt + 100;
      if (preferred != sourceInt && preferred <= lastUsable) {
        return Ipv4Utils.intToIp(preferred);
      }
      if (preferred + 1 <= lastUsable) {
        return Ipv4Utils.intToIp(preferred + 1);
      }
    }

    for (var candidate = firstUsable; candidate <= lastUsable; candidate++) {
      if (candidate != sourceInt) {
        return Ipv4Utils.intToIp(candidate);
      }
    }
    return sourceIp;
  }

  /// Uses [sourceIp] as default gateway if it is a usable host in the subnet
  /// and distinct from [suggestedHostIp].
  String? get suggestedGateway {
    if (cidrPrefix >= 31) return null;
    final sourceInt = Ipv4Utils.ipToInt(sourceIp)!;
    if (sourceInt > _networkInt &&
        sourceInt < _broadcastInt &&
        sourceIp != suggestedHostIp) {
      return sourceIp;
    }
    return null;
  }

  /// Returns `true` if [profile] is a static IPv4 preset on the same subnet
  /// (and matching VLAN when both specify one).
  bool matchesProfile(IpProfileModel profile) {
    if (profile.isDhcp || profile.ipAddress == null) return false;
    final profCidr = profile.cidrPrefix ??
        (profile.subnetMask != null
            ? Ipv4Utils.maskToCidr(profile.subnetMask!)
            : null);
    if (profCidr != cidrPrefix) return false;

    final profIpInt = Ipv4Utils.ipToInt(profile.ipAddress!);
    final maskInt = Ipv4Utils.ipToInt(subnetMask);
    if (profIpInt == null || maskInt == null) return false;
    final profNetwork = (profIpInt & maskInt) & 0xFFFFFFFF;
    if (profNetwork != _networkInt) return false;

    if (vlanId != null && profile.vlanId != null && profile.vlanId != vlanId) {
      return false;
    }
    return true;
  }

  /// Builds an unsaved draft [IpProfileModel] ready to open in the editor dialog.
  IpProfileModel toDraftProfile() {
    final resolvedName = label ??
        (switchName != null
            ? (vlanId != null ? '$switchName (VLAN $vlanId)' : switchName!)
            : (vlanId != null
                ? 'VLAN $vlanId ($networkCidr)'
                : 'Subnet $networkCidr'));

    final noteParts = <String>[
      if (switchName != null) 'Switch: $switchName',
      'Subnet: $rawSubnet',
      if (vlanId != null) 'VLAN $vlanId',
    ];

    return IpProfileModel(
      id: 'profile-inbound-${DateTime.now().microsecondsSinceEpoch}',
      name: resolvedName,
      category: vlanId != null ? 'VLAN' : 'FIELD',
      isDhcp: false,
      ipAddress: suggestedHostIp,
      subnetMask: subnetMask,
      cidrPrefix: cidrPrefix,
      defaultGateway: suggestedGateway,
      vlanId: vlanId,
      notes: 'Pre-filled from Socket Scout (${noteParts.join(' • ')})',
    );
  }
}
