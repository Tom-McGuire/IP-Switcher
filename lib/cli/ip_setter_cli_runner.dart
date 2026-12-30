import 'dart:async';
import 'dart:io';

import 'package:network_suite_shared/network_suite_shared_core.dart';

import '../data/repositories/nic_repository.dart';
import '../data/repositories/profile_repository.dart';
import '../data/services/database_service.dart';
import '../data/services/gateway_ping_service.dart';
import '../data/services/nic_backend_service.dart';
import '../domain/models/ip_profile_model.dart';
import '../domain/models/ipv4_utils.dart';
import '../domain/models/network_interface_model.dart';

/// Canonical IP Profile Switcher version constant shared across CLI and Control Server.
const String ipSetterVersion = '0.7.0+8';

/// Pure-Dart CLI runner for **IP Profile Switcher** (`ip_setter_cli`), exposing
/// headless NIC inspection, SQLite profile listing/import/export, guarded
/// `apply` / `set-static` / `set-dhcp` operations (`--dry-run`, `--yes`,
/// `--rollback-sec`), gateway reachability checks, and `gui` control commands.
class IpSetterCliRunner extends SuiteCliRunner {
  IpSetterCliRunner({
    super.outSink,
    super.errSink,
    super.hasTerminal,
    super.environment,
    ProfileRepository Function()? profileRepositoryFactory,
    NicRepository Function()? nicRepositoryFactory,
    this.rollbackWaitHandler,
  }) : _profileRepositoryFactory =
            profileRepositoryFactory ??
                (() => ProfileRepository(DatabaseService())),
       _nicRepositoryFactory =
            nicRepositoryFactory ??
                (() => NicRepository(NicBackendService(), GatewayPingService())),
       super(
         appId: 'ip-setter',
         appName: 'IP Profile Switcher',
         version: ipSetterVersion,
         executableName: 'ip_setter_cli',
         description:
             'IP Profile Switcher pure-Dart CLI worker — inspect NICs, manage '
             'saved IPv4/DHCP presets, preview OS commands, and apply adapter '
             'configurations with dry-run, confirmation, and rollback guardrails.',
         defaultControlPort: SuiteControlPorts.ipSetter,
         supportedModes: const ['headless', 'connect'],
       ) {
    addCommand(_InterfacesCommand(this));
    addCommand(_ProfilesCommand(this));
    addCommand(_ApplyCommand(this));
    addCommand(_SetStaticCommand(this));
    addCommand(_SetDhcpCommand(this));
    addCommand(_PingGatewayCommand(this));
    addCommand(_GuiCommand());
  }

  final ProfileRepository Function() _profileRepositoryFactory;
  final NicRepository Function() _nicRepositoryFactory;

  /// Optional test hook overriding the delay before gateway verification during
  /// `--rollback-sec` auto-revert checks.
  final Future<void> Function(Duration)? rollbackWaitHandler;

  ProfileRepository createProfileRepository() => _profileRepositoryFactory();
  NicRepository createNicRepository() => _nicRepositoryFactory();
}

Map<String, dynamic> interfaceToCliJson(NetworkInterfaceModel nic) {
  return {
    'id': nic.id,
    'displayName': nic.displayName,
    if (nic.connectionName != null) 'connectionName': nic.connectionName,
    'macAddress': nic.macAddress,
    'isUp': nic.isUp,
    'isDhcpEnabled': nic.isDhcpEnabled,
    'currentIp': nic.currentIp,
    'currentSubnet': nic.currentSubnet,
    'currentCidr': nic.currentCidr,
    'currentGateway': nic.currentGateway,
    'currentDns': nic.currentDns,
    'secondaryIps': nic.secondaryIps,
    if (nic.mtu != null) 'mtu': nic.mtu,
    'isPlaceholder': nic.isPlaceholder,
  };
}

Map<String, dynamic> profileToCliJson(IpProfileModel p) {
  return {
    'id': p.id,
    'name': p.name,
    'category': p.category,
    'isDhcp': p.isDhcp,
    if (p.ipAddress != null) 'ipAddress': p.ipAddress,
    if (p.subnetMask != null) 'subnetMask': p.subnetMask,
    if (p.cidrPrefix != null) 'cidrPrefix': p.cidrPrefix,
    if (p.defaultGateway != null) 'defaultGateway': p.defaultGateway,
    if (p.primaryDns != null) 'primaryDns': p.primaryDns,
    if (p.secondaryDns != null) 'secondaryDns': p.secondaryDns,
    'secondaryIps': p.secondaryIps,
    if (p.vlanId != null) 'vlanId': p.vlanId,
    if (p.mtu != null) 'mtu': p.mtu,
    'notes': p.notes,
    'isFavorite': p.isFavorite,
  };
}

NetworkInterfaceModel? _findInterfaceByQuery(
  List<NetworkInterfaceModel> interfaces,
  String query,
) {
  final q = query.trim().toLowerCase();
  for (final nic in interfaces) {
    if (nic.id.toLowerCase() == q ||
        nic.displayName.toLowerCase() == q ||
        (nic.connectionName?.toLowerCase() == q)) {
      return nic;
    }
  }
  for (final nic in interfaces) {
    if (nic.displayName.toLowerCase().contains(q) ||
        nic.id.toLowerCase().contains(q)) {
      return nic;
    }
  }
  return null;
}

int? _parseRollbackSec(String? raw) {
  if (raw == null || raw.trim().isEmpty) return null;
  final parsed = int.tryParse(raw.trim());
  if (parsed == null || parsed < 0) {
    throw SuiteCliException(
      exitCode: SuiteExitCode.usageError,
      code: 'INVALID_ARGUMENT',
      message: '--rollback-sec must be a non-negative integer (got "$raw").',
    );
  }
  return parsed;
}

Future<int> _executeGuardedMutation({
  required SuiteCliCommand cmd,
  required IpSetterCliRunner runner,
  required NicRepository nicRepo,
  required String interfaceQuery,
  required IpProfileModel targetProfile,
  required bool dryRun,
  required bool confirmed,
  required bool verifyGateway,
  required int? rollbackSec,
}) async {
  final validationError = targetProfile.validate();
  if (validationError != null) {
    return cmd.emitFailure(
      exitCode: SuiteExitCode.usageError,
      code: 'INVALID_PROFILE',
      message: validationError,
    );
  }

  final interfaces = await nicRepo.fetchInterfaces();
  final nic = _findInterfaceByQuery(interfaces, interfaceQuery);
  if (nic == null) {
    return cmd.emitFailure(
      exitCode: SuiteExitCode.usageError,
      code: 'INTERFACE_NOT_FOUND',
      message: 'No network interface matched "$interfaceQuery".',
      data: {
        'availableInterfaces': interfaces.map((i) => i.id).toList(),
      },
    );
  }

  final platform = TargetOsPlatform.current;
  final commands = nicRepo.previewCommands(
    platform: platform,
    nic: nic,
    profile: targetProfile,
  );

  // 1. Dry-Run guardrail: return exact OS commands without mutating NICs
  if (dryRun) {
    return cmd.emitSuccess(
      {
        'dryRun': true,
        'applied': false,
        'platform': platform.shortLabel,
        'interface': interfaceToCliJson(nic),
        'profile': profileToCliJson(targetProfile),
        'commands': commands,
      },
      tableRenderer: (_) {
        final buf = StringBuffer();
        buf.writeln(
          'DRY-RUN (${platform.label}) — ${targetProfile.name} -> ${nic.id}',
        );
        for (final c in commands) {
          buf.writeln('  \$ $c');
        }
        return buf.toString().trimRight();
      },
    );
  }

  // 2. Mandatory --yes confirmation guardrail (exit code 4)
  if (!confirmed) {
    return cmd.emitFailure(
      exitCode: SuiteExitCode.permissionDenied,
      code: 'CONFIRMATION_REQUIRED',
      message:
          'Refusing to mutate network interface "${nic.id}" without --yes confirmation. '
          'Use --dry-run to preview commands or pass --yes to apply.',
      data: {
        'interface': nic.id,
        'profile': targetProfile.name,
        'commands': commands,
      },
    );
  }

  // 3. Elevation guardrail (exit code 4)
  final elevated = await nicRepo.checkIsElevated();
  if (!elevated) {
    return cmd.emitFailure(
      exitCode: SuiteExitCode.permissionDenied,
      code: 'ELEVATION_REQUIRED',
      message:
          'Administrator / root privileges are required to modify network interface "${nic.id}". '
          'Re-run elevated or pass --dry-run to preview commands.',
      data: {
        'interface': nic.id,
        'commands': commands,
      },
    );
  }

  if (nic.isPlaceholder) {
    return cmd.emitFailure(
      exitCode: SuiteExitCode.runtimeError,
      code: 'PLACEHOLDER_INTERFACE',
      message:
          'Cannot apply live configuration to placeholder interface "${nic.id}".',
    );
  }

  // 4. Snapshot live NIC for rollback safety, then apply
  final snapshot = nicRepo.createSnapshotProfileFromNic(
    nic,
    name: 'CLI Pre-Switch Snapshot (${nic.id})',
  );

  final log = await nicRepo.applyProfileToNic(
    nic: nic,
    profile: targetProfile,
    isElevated: elevated,
    dryRun: false,
  );

  if (log.exitCode != 0) {
    return cmd.emitFailure(
      exitCode: SuiteExitCode.runtimeError,
      code: 'APPLY_FAILED',
      message: log.stderr.isNotEmpty
          ? log.stderr
          : 'Failed to apply configuration to ${nic.id} (exit ${log.exitCode}).',
      data: {
        'interface': nic.id,
        'exitCode': log.exitCode,
        'commands': commands,
        'stdout': log.stdout,
        'stderr': log.stderr,
      },
    );
  }

  // 5. Optional gateway verification & automatic rollback guardrail
  GatewayPingResult? pingResult;
  var rolledBack = false;
  final shouldVerify = verifyGateway || (rollbackSec != null && rollbackSec > 0);
  final gw = targetProfile.defaultGateway?.trim();

  if (shouldVerify && gw != null && gw.isNotEmpty) {
    if (rollbackSec != null && rollbackSec > 0) {
      final wait = Duration(seconds: rollbackSec > 3 ? 2 : rollbackSec);
      if (runner.rollbackWaitHandler != null) {
        await runner.rollbackWaitHandler!(wait);
      } else {
        await Future<void>.delayed(wait);
      }
    }
    pingResult = await nicRepo.verifyGateway(gw);
    if (!pingResult.isReachable && rollbackSec != null && rollbackSec > 0) {
      await nicRepo.applyProfileToNic(
        nic: nic,
        profile: snapshot,
        isElevated: elevated,
        dryRun: false,
      );
      rolledBack = true;
      return cmd.emitFailure(
        exitCode: SuiteExitCode.runtimeError,
        code: 'GATEWAY_UNREACHABLE_ROLLED_BACK',
        message:
            'Gateway $gw was unreachable after apply; automatically reverted "${nic.id}" to previous configuration.',
        data: {
          'interface': nic.id,
          'profile': targetProfile.name,
          'rolledBack': true,
          'gatewayPing': {
            'gatewayIp': pingResult.gatewayIp,
            'isReachable': pingResult.isReachable,
            'latencyMs': pingResult.latencyMs,
          },
        },
      );
    }
  }

  return cmd.emitSuccess({
    'dryRun': false,
    'applied': true,
    'rolledBack': rolledBack,
    'interface': nic.id,
    'profile': profileToCliJson(targetProfile),
    'commands': commands,
    'stdout': log.stdout,
    if (pingResult != null)
      'gatewayPing': {
        'gatewayIp': pingResult.gatewayIp,
        'isReachable': pingResult.isReachable,
        'latencyMs': pingResult.latencyMs,
      },
  });
}

// =============================================================================
// interfaces
// =============================================================================

class _InterfacesCommand extends SuiteCliCommand {
  _InterfacesCommand(this._runner);

  final IpSetterCliRunner _runner;

  @override
  String get name => 'interfaces';

  @override
  String get description => 'List local network interfaces and live IPv4 config.';

  @override
  Future<int> run() async {
    final nicRepo = _runner.createNicRepository();
    try {
      final list = await nicRepo.fetchInterfaces();
      final rows = list.map(interfaceToCliJson).toList(growable: false);
      return emitSuccess(
        {
          'count': rows.length,
          'interfaces': rows,
        },
        tableRenderer: (_) {
          final buf = StringBuffer();
          buf.writeln(
            '${'ID'.padRight(16)} ${'STATE'.padRight(8)} ${'MODE'.padRight(8)} ${'IPv4/CIDR'.padRight(20)} GATEWAY',
          );
          buf.writeln('-' * 72);
          for (final nic in list) {
            buf.writeln(
              '${nic.id.padRight(16)} '
              '${(nic.isUp ? 'UP' : 'DOWN').padRight(8)} '
              '${(nic.isDhcpEnabled ? 'DHCP' : 'STATIC').padRight(8)} '
              '${nic.formattedIpWithCidr.padRight(20)} '
              '${nic.formattedGateway}',
            );
          }
          return buf.toString().trimRight();
        },
      );
    } finally {
      await nicRepo.stopAll();
    }
  }
}

// =============================================================================
// profiles list | export | import
// =============================================================================

class _ProfilesCommand extends SuiteCliCommand {
  _ProfilesCommand(IpSetterCliRunner runner) {
    addSubcommand(_ProfilesListSubcommand(runner));
    addSubcommand(_ProfilesExportSubcommand(runner));
    addSubcommand(_ProfilesImportSubcommand(runner));
  }

  @override
  String get name => 'profiles';

  @override
  String get description => 'List, export, or import saved IP profile presets.';
}

class _ProfilesListSubcommand extends SuiteCliCommand {
  _ProfilesListSubcommand(this._runner) {
    argParser.addOption(
      'category',
      help: 'Filter presets by category name (case-insensitive).',
    );
  }

  final IpSetterCliRunner _runner;

  @override
  String get name => 'list';

  @override
  String get description => 'List saved IP profile presets from local SQLite.';

  @override
  Future<int> run() async {
    final categoryFilter =
        (argResults!.option('category') ?? '').trim().toUpperCase();
    final repo = _runner.createProfileRepository();
    try {
      var profiles = await repo.loadProfiles();
      if (categoryFilter.isNotEmpty) {
        profiles = profiles
            .where((p) => p.category.trim().toUpperCase() == categoryFilter)
            .toList(growable: false);
      }
      final rows = profiles.map(profileToCliJson).toList(growable: false);
      return emitSuccess(
        {
          'count': rows.length,
          if (categoryFilter.isNotEmpty) 'category': categoryFilter,
          'profiles': rows,
        },
        tableRenderer: (_) {
          final buf = StringBuffer();
          buf.writeln(
            '${'NAME'.padRight(28)} ${'CAT'.padRight(10)} ${'MODE'.padRight(8)} ${'IPv4/CIDR'.padRight(20)} GATEWAY',
          );
          buf.writeln('-' * 84);
          for (final p in profiles) {
            buf.writeln(
              '${p.name.padRight(28)} '
              '${p.category.padRight(10)} '
              '${(p.isDhcp ? 'DHCP' : 'STATIC').padRight(8)} '
              '${p.formattedIpWithCidr.padRight(20)} '
              '${p.formattedGateway}',
            );
          }
          return buf.toString().trimRight();
        },
      );
    } finally {
      await repo.close();
    }
  }
}

class _ProfilesExportSubcommand extends SuiteCliCommand {
  _ProfilesExportSubcommand(this._runner) {
    argParser.addOption(
      'out',
      help: 'Optional output JSON file path. Omit to return JSON in envelope.',
    );
  }

  final IpSetterCliRunner _runner;

  @override
  String get name => 'export';

  @override
  String get description => 'Export saved IP profiles as a JSON bundle.';

  @override
  Future<int> run() async {
    final outPath = argResults!.option('out')?.trim();
    final repo = _runner.createProfileRepository();
    try {
      final profiles = await repo.loadProfiles();
      final jsonStr = repo.exportProfilesToJson(profiles);
      if (outPath != null && outPath.isNotEmpty) {
        final file = File(outPath);
        await file.parent.create(recursive: true);
        await file.writeAsString(jsonStr);
        return emitSuccess({
          'count': profiles.length,
          'out': file.path,
        });
      }
      return emitSuccess({
        'count': profiles.length,
        'profiles': profiles.map(profileToCliJson).toList(growable: false),
        'json': jsonStr,
      });
    } finally {
      await repo.close();
    }
  }
}

class _ProfilesImportSubcommand extends SuiteCliCommand {
  _ProfilesImportSubcommand(this._runner) {
    argParser.addOption(
      'file',
      help: 'Path to JSON preset bundle to import.',
      mandatory: true,
    );
  }

  final IpSetterCliRunner _runner;

  @override
  String get name => 'import';

  @override
  String get description => 'Import IP profiles from a JSON bundle file.';

  @override
  Future<int> run() async {
    final filePath = argResults!.option('file')!.trim();
    final file = File(filePath);
    if (!await file.exists()) {
      return emitFailure(
        exitCode: SuiteExitCode.usageError,
        code: 'FILE_NOT_FOUND',
        message: 'Import file does not exist: $filePath',
      );
    }

    final repo = _runner.createProfileRepository();
    try {
      final content = await file.readAsString();
      final importedCount = await repo.importProfilesFromJson(content);
      return emitSuccess({
        'file': file.path,
        'importedCount': importedCount,
      });
    } catch (e) {
      return emitFailure(
        exitCode: SuiteExitCode.usageError,
        code: 'IMPORT_FAILED',
        message: 'Failed to import JSON profiles: $e',
      );
    } finally {
      await repo.close();
    }
  }
}

// =============================================================================
// apply
// =============================================================================

class _ApplyCommand extends SuiteCliCommand {
  _ApplyCommand(this._runner) {
    argParser
      ..addOption(
        'profile',
        help: 'Saved preset ID or name to apply.',
        mandatory: true,
      )
      ..addOption(
        'interface',
        help: 'Target network interface ID or name.',
        mandatory: true,
      )
      ..addFlag(
        'dry-run',
        negatable: false,
        help: 'Preview generated OS commands without modifying any adapter.',
      )
      ..addFlag(
        'yes',
        negatable: false,
        help: 'Required confirmation flag to mutate a live network interface.',
      )
      ..addFlag(
        'verify-gateway',
        negatable: false,
        help: 'Ping the target default gateway after applying.',
      )
      ..addOption(
        'rollback-sec',
        help:
            'Auto-revert to previous NIC config if gateway ping fails (seconds).',
      );
  }

  final IpSetterCliRunner _runner;

  @override
  String get name => 'apply';

  @override
  String get description =>
      'Apply a saved IP profile preset to a network interface (guarded).';

  @override
  Future<int> run() async {
    final res = argResults!;
    final profileQuery = res.option('profile')!.trim();
    final ifaceQuery = res.option('interface')!.trim();
    final dryRun = res.flag('dry-run');
    final yes = res.flag('yes');
    final verifyGateway = res.flag('verify-gateway');
    final rollbackSec = _parseRollbackSec(res.option('rollback-sec'));

    final profileRepo = _runner.createProfileRepository();
    final nicRepo = _runner.createNicRepository();
    try {
      final profiles = await profileRepo.loadProfiles();
      final qLower = profileQuery.toLowerCase();
      IpProfileModel? match;
      for (final p in profiles) {
        if (p.id.toLowerCase() == qLower || p.name.toLowerCase() == qLower) {
          match = p;
          break;
        }
      }
      if (match == null) {
        return emitFailure(
          exitCode: SuiteExitCode.usageError,
          code: 'PROFILE_NOT_FOUND',
          message: 'No saved profile matched "$profileQuery".',
        );
      }

      return await _executeGuardedMutation(
        cmd: this,
        runner: _runner,
        nicRepo: nicRepo,
        interfaceQuery: ifaceQuery,
        targetProfile: match,
        dryRun: dryRun,
        confirmed: yes,
        verifyGateway: verifyGateway,
        rollbackSec: rollbackSec,
      );
    } finally {
      await profileRepo.close();
      await nicRepo.stopAll();
    }
  }
}

// =============================================================================
// set-static
// =============================================================================

class _SetStaticCommand extends SuiteCliCommand {
  _SetStaticCommand(this._runner) {
    argParser
      ..addOption(
        'interface',
        help: 'Target network interface ID or name.',
        mandatory: true,
      )
      ..addOption(
        'ip',
        help: 'Static IPv4 address with CIDR prefix (e.g. 192.168.1.50/24).',
        mandatory: true,
      )
      ..addOption(
        'gateway',
        help: 'Optional default gateway IPv4 address.',
      )
      ..addOption(
        'dns',
        help: 'Optional comma-separated DNS servers (e.g. 1.1.1.1,8.8.8.8).',
      )
      ..addFlag(
        'dry-run',
        negatable: false,
        help: 'Preview generated OS commands without modifying any adapter.',
      )
      ..addFlag(
        'yes',
        negatable: false,
        help: 'Required confirmation flag to mutate a live network interface.',
      )
      ..addFlag(
        'verify-gateway',
        negatable: false,
        help: 'Ping the target default gateway after applying.',
      )
      ..addOption(
        'rollback-sec',
        help:
            'Auto-revert to previous NIC config if gateway ping fails (seconds).',
      );
  }

  final IpSetterCliRunner _runner;

  @override
  String get name => 'set-static';

  @override
  String get description =>
      'Configure a static IPv4 address on a network interface (guarded).';

  @override
  Future<int> run() async {
    final res = argResults!;
    final ifaceQuery = res.option('interface')!.trim();
    final ipSpec = res.option('ip')!.trim();
    final gateway = res.option('gateway')?.trim();
    final dnsRaw = res.option('dns')?.trim();
    final dryRun = res.flag('dry-run');
    final yes = res.flag('yes');
    final verifyGateway = res.flag('verify-gateway');
    final rollbackSec = _parseRollbackSec(res.option('rollback-sec'));

    final parts = ipSpec.split('/');
    final ipAddr = parts.first.trim();
    final cidr = parts.length > 1 ? int.tryParse(parts[1].trim()) : 24;
    if (!Ipv4Utils.isValidIpv4(ipAddr) ||
        cidr == null ||
        cidr < 1 ||
        cidr > 32) {
      return emitFailure(
        exitCode: SuiteExitCode.usageError,
        code: 'INVALID_IP',
        message: 'Invalid --ip value "$ipSpec". Expected format: <ipv4>/<prefix>.',
      );
    }

    final dnsList = (dnsRaw != null && dnsRaw.isNotEmpty)
        ? dnsRaw
            .split(',')
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .toList()
        : const <String>[];

    final profile = IpProfileModel(
      id: 'cli-static-$ipAddr',
      name: 'CLI Static $ipAddr/$cidr',
      category: 'CUSTOM',
      isDhcp: false,
      ipAddress: ipAddr,
      subnetMask: Ipv4Utils.cidrToMask(cidr),
      cidrPrefix: cidr,
      defaultGateway: (gateway != null && gateway.isNotEmpty) ? gateway : null,
      primaryDns: dnsList.isNotEmpty ? dnsList[0] : null,
      secondaryDns: dnsList.length > 1 ? dnsList[1] : null,
    );

    final nicRepo = _runner.createNicRepository();
    try {
      return await _executeGuardedMutation(
        cmd: this,
        runner: _runner,
        nicRepo: nicRepo,
        interfaceQuery: ifaceQuery,
        targetProfile: profile,
        dryRun: dryRun,
        confirmed: yes,
        verifyGateway: verifyGateway,
        rollbackSec: rollbackSec,
      );
    } finally {
      await nicRepo.stopAll();
    }
  }
}

// =============================================================================
// set-dhcp
// =============================================================================

class _SetDhcpCommand extends SuiteCliCommand {
  _SetDhcpCommand(this._runner) {
    argParser
      ..addOption(
        'interface',
        help: 'Target network interface ID or name.',
        mandatory: true,
      )
      ..addFlag(
        'dry-run',
        negatable: false,
        help: 'Preview generated OS commands without modifying any adapter.',
      )
      ..addFlag(
        'yes',
        negatable: false,
        help: 'Required confirmation flag to mutate a live network interface.',
      )
      ..addOption(
        'rollback-sec',
        help: 'Optional rollback window in seconds.',
      );
  }

  final IpSetterCliRunner _runner;

  @override
  String get name => 'set-dhcp';

  @override
  String get description =>
      'Switch a network interface to automatic DHCP addressing (guarded).';

  @override
  Future<int> run() async {
    final res = argResults!;
    final ifaceQuery = res.option('interface')!.trim();
    final dryRun = res.flag('dry-run');
    final yes = res.flag('yes');
    final rollbackSec = _parseRollbackSec(res.option('rollback-sec'));

    const profile = IpProfileModel(
      id: 'cli-dhcp',
      name: 'CLI Automatic (DHCP)',
      category: 'OFFICE',
      isDhcp: true,
    );

    final nicRepo = _runner.createNicRepository();
    try {
      return await _executeGuardedMutation(
        cmd: this,
        runner: _runner,
        nicRepo: nicRepo,
        interfaceQuery: ifaceQuery,
        targetProfile: profile,
        dryRun: dryRun,
        confirmed: yes,
        verifyGateway: false,
        rollbackSec: rollbackSec,
      );
    } finally {
      await nicRepo.stopAll();
    }
  }
}

// =============================================================================
// ping-gateway
// =============================================================================

class _PingGatewayCommand extends SuiteCliCommand {
  _PingGatewayCommand(this._runner) {
    argParser.addOption(
      'ip',
      help: 'Gateway IPv4 address to verify via ICMP ping.',
      mandatory: true,
    );
  }

  final IpSetterCliRunner _runner;

  @override
  String get name => 'ping-gateway';

  @override
  String get description => 'Verify gateway reachability via ICMP ping.';

  @override
  Future<int> run() async {
    final ip = argResults!.option('ip')!.trim();
    if (!Ipv4Utils.isValidIpv4(ip)) {
      return emitFailure(
        exitCode: SuiteExitCode.usageError,
        code: 'INVALID_IP',
        message: 'Invalid gateway IPv4 address: "$ip".',
      );
    }

    final nicRepo = _runner.createNicRepository();
    try {
      final result = await nicRepo.verifyGateway(ip);
      return emitSuccess({
        'gatewayIp': ip,
        'isReachable': result.isReachable,
        'latencyMs': result.latencyMs,
        'rawOutput': result.rawOutput,
      });
    } finally {
      await nicRepo.stopAll();
    }
  }
}

// =============================================================================
// gui status | results | shutdown
// =============================================================================

class _GuiCommand extends SuiteCliCommand {
  _GuiCommand() {
    addSubcommand(
      _GuiActionSubcommand('status', 'Query GET /status on running GUI.'),
    );
    addSubcommand(
      _GuiActionSubcommand('results', 'Query GET /results on running GUI.'),
    );
    addSubcommand(
      _GuiActionSubcommand('shutdown', 'Send POST /shutdown to running GUI.'),
    );
  }

  @override
  String get name => 'gui';

  @override
  String get description =>
      'Inspect or shut down a running IP Profile Switcher GUI instance.';
}

class _GuiActionSubcommand extends SuiteCliCommand {
  _GuiActionSubcommand(this.name, this.description);

  @override
  final String name;

  @override
  final String description;

  @override
  String get executionMode => 'connect';

  @override
  Future<int> run() async {
    final client = SuiteControlClient.resolve(
      appIdOrAlias: 'ip-setter',
      hostOverride: suiteRunner.controlHost,
      portOverride: suiteRunner.controlPortOption,
      tokenOverride: suiteRunner.controlToken,
      timeout: suiteRunner.timeoutDuration ?? const Duration(seconds: 5),
    );

    final SuiteCliEnvelope response;
    switch (name) {
      case 'status':
        response = await client.getStatus();
      case 'results':
        response = await client.getResults();
      case 'shutdown':
        response = await client.shutdown();
      default:
        return emitFailure(
          exitCode: SuiteExitCode.usageError,
          code: 'UNKNOWN_SUBCOMMAND',
          message: 'Unknown gui subcommand: $name',
        );
    }

    if (!response.ok) {
      return emitFailure(
        exitCode: SuiteExitCode.runtimeError,
        code: response.error?.code ?? 'CONTROL_ERROR',
        message: response.error?.message ?? 'Control server returned error.',
        data: response.data,
      );
    }

    return emitSuccess(response.data);
  }
}
