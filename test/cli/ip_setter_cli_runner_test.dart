import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ip_setter/cli/ip_setter_cli_runner.dart';
import 'package:ip_setter/data/repositories/nic_repository.dart';
import 'package:ip_setter/data/repositories/profile_repository.dart';
import 'package:ip_setter/data/services/database_service.dart';
import 'package:ip_setter/data/services/demo_profile_generator.dart';
import 'package:ip_setter/data/services/gateway_ping_service.dart';
import 'package:ip_setter/data/services/nic_backend_service.dart';
import 'package:ip_setter/domain/models/inbound_subnet_suggestion.dart';
import 'package:ip_setter/domain/models/ip_profile_model.dart';
import 'package:ip_setter/domain/models/network_interface_model.dart';
import 'package:network_suite_shared/network_suite_shared_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FakeCliNicRepository extends NicRepository {
  _FakeCliNicRepository() : super(NicBackendService(), GatewayPingService());

  bool elevated = true;
  bool gatewayReachable = true;
  final List<IpProfileModel> appliedProfiles = [];

  static const NetworkInterfaceModel fakeEth0 = NetworkInterfaceModel(
    id: 'eth0',
    displayName: 'Ethernet (eth0)',
    connectionName: 'Wired connection 1',
    macAddress: '00:1A:2B:3C:4D:5E',
    isUp: true,
    isDhcpEnabled: false,
    currentIp: '192.168.1.50',
    currentSubnet: '255.255.255.0',
    currentCidr: 24,
    currentGateway: '192.168.1.1',
    currentDns: ['1.1.1.1'],
  );

  @override
  Future<bool> checkIsElevated() async => elevated;

  @override
  Future<List<NetworkInterfaceModel>> fetchInterfaces() async => [fakeEth0];

  @override
  Future<CommandRunResult> applyProfileToNic({
    required NetworkInterfaceModel nic,
    required IpProfileModel profile,
    required bool isElevated,
    required bool dryRun,
  }) async {
    appliedProfiles.add(profile);
    return const CommandRunResult(
      exitCode: 0,
      stdout: 'OK',
      stderr: '',
      executedCommands: ['mock apply'],
    );
  }

  @override
  Future<GatewayPingResult> verifyGateway(String? gatewayIp) async {
    final ip = gatewayIp ?? '';
    return GatewayPingResult(
      gatewayIp: ip,
      isReachable: ip.isNotEmpty && gatewayReachable,
      latencyMs: (ip.isNotEmpty && gatewayReachable) ? 1.2 : null,
      rawOutput:
          (ip.isNotEmpty && gatewayReachable) ? '64 bytes from $ip' : '100% packet loss',
    );
  }
}

void main() {
  sqfliteFfiInit();

  late Directory tempDir;
  late String dbPath;
  late _FakeCliNicRepository fakeNicRepo;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('ip_setter_cli_test_');
    dbPath = p.join(tempDir.path, 'test_profiles.db');
    fakeNicRepo = _FakeCliNicRepository();
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<(int, Map<String, dynamic>)> runJson(
    List<String> args, {
    _FakeCliNicRepository? nicRepo,
  }) async {
    final outBuf = StringBuffer();
    final errBuf = StringBuffer();
    final runner = IpSetterCliRunner(
      outSink: outBuf,
      errSink: errBuf,
      hasTerminal: false,
      profileRepositoryFactory: () =>
          ProfileRepository(DatabaseService(overridePath: dbPath)),
      nicRepositoryFactory: () => nicRepo ?? fakeNicRepo,
      rollbackWaitHandler: (_) async {},
    );
    final code = await runner.run(['--json', ...args]);
    final raw = outBuf.toString().trim();
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    return (code, decoded);
  }

  group('IpSetterCliRunner Guardrails & Commands', () {
    test('version and capabilities return valid JSON envelopes', () async {
      final (vCode, vJson) = await runJson(['version']);
      expect(vCode, SuiteExitCode.ok);
      expect(vJson['ok'], isTrue);
      expect(vJson['data']['appId'], 'ip-setter');
      expect(vJson['data']['defaultControlPort'], 44112);

      final (cCode, cJson) = await runJson(['capabilities']);
      expect(cCode, SuiteExitCode.ok);
      expect(cJson['ok'], isTrue);
      expect(cJson['data']['defaultControlPort'], 44112);
    });

    test('interfaces lists discovered adapters', () async {
      final (code, json) = await runJson(['interfaces']);
      expect(code, SuiteExitCode.ok);
      expect(json['data']['count'], 1);
      expect(json['data']['interfaces'][0]['id'], 'eth0');
    });

    test('profiles list, export, and import round-trip cleanly', () async {
      final repo = ProfileRepository(DatabaseService(overridePath: dbPath));
      await repo.loadDemoProfiles();
      await repo.close();

      // List all
      final (listCode, listJson) = await runJson(['profiles', 'list']);
      expect(listCode, SuiteExitCode.ok);
      expect(listJson['data']['count'], DemoProfileGenerator.demoProfiles.length);

      // Filter by STAGE category (Issue #2)
      final (stageCode, stageJson) =
          await runJson(['profiles', 'list', '--category', 'STAGE']);
      expect(stageCode, SuiteExitCode.ok);
      expect(stageJson['data']['count'], 3);

      // Export to file
      final exportPath = p.join(tempDir.path, 'exported.json');
      final (expCode, expJson) =
          await runJson(['profiles', 'export', '--out', exportPath]);
      expect(expCode, SuiteExitCode.ok);
      expect(File(exportPath).existsSync(), isTrue);
      expect(expJson['data']['count'], DemoProfileGenerator.demoProfiles.length);

      // Clear DB and re-import via CLI
      final repo2 = ProfileRepository(DatabaseService(overridePath: dbPath));
      await repo2.clearAllProfiles();
      await repo2.close();

      final (impCode, impJson) =
          await runJson(['profiles', 'import', '--file', exportPath]);
      expect(impCode, SuiteExitCode.ok);
      expect(
        impJson['data']['importedCount'],
        DemoProfileGenerator.demoProfiles.length,
      );
    });

    test('set-static --dry-run previews OS commands without mutating NIC',
        () async {
      final (code, json) = await runJson([
        'set-static',
        '--interface',
        'eth0',
        '--ip',
        '10.10.0.50/24',
        '--gateway',
        '10.10.0.1',
        '--dns',
        '1.1.1.1,8.8.8.8',
        '--dry-run',
      ]);
      expect(code, SuiteExitCode.ok);
      expect(json['data']['dryRun'], isTrue);
      expect(json['data']['applied'], isFalse);
      expect((json['data']['commands'] as List).isNotEmpty, isTrue);
      expect(fakeNicRepo.appliedProfiles, isEmpty);
    });

    test('set-static refuses to mutate without --yes (exit code 4)', () async {
      final (code, json) = await runJson([
        'set-static',
        '--interface',
        'eth0',
        '--ip',
        '10.10.0.50/24',
      ]);
      expect(code, SuiteExitCode.permissionDenied);
      expect(code, 4);
      expect(json['ok'], isFalse);
      expect(json['error']['code'], 'CONFIRMATION_REQUIRED');
      expect(fakeNicRepo.appliedProfiles, isEmpty);
    });

    test('set-dhcp refuses to mutate without --yes (exit code 4)', () async {
      final (code, json) = await runJson([
        'set-dhcp',
        '--interface',
        'eth0',
      ]);
      expect(code, 4);
      expect(json['error']['code'], 'CONFIRMATION_REQUIRED');
      expect(fakeNicRepo.appliedProfiles, isEmpty);
    });

    test('apply refuses to mutate when non-elevated even with --yes (exit code 4)',
        () async {
      final repo = ProfileRepository(DatabaseService(overridePath: dbPath));
      await repo.loadDemoProfiles();
      await repo.close();

      fakeNicRepo.elevated = false;
      final (code, json) = await runJson([
        'apply',
        '--profile',
        'Lab Static',
        '--interface',
        'eth0',
        '--yes',
      ]);
      expect(code, 4);
      expect(json['error']['code'], 'ELEVATION_REQUIRED');
      expect(fakeNicRepo.appliedProfiles, isEmpty);
    });

    test('set-static --yes --rollback-sec auto-reverts when gateway ping fails',
        () async {
      fakeNicRepo.elevated = true;
      fakeNicRepo.gatewayReachable = false;

      final (code, json) = await runJson([
        'set-static',
        '--interface',
        'eth0',
        '--ip',
        '10.99.0.50/24',
        '--gateway',
        '10.99.0.1',
        '--yes',
        '--rollback-sec',
        '5',
      ]);
      expect(code, SuiteExitCode.runtimeError);
      expect(json['ok'], isFalse);
      expect(json['error']['code'], 'GATEWAY_UNREACHABLE_ROLLED_BACK');
      // Applied target profile, then rolled back to pre-switch snapshot
      expect(fakeNicRepo.appliedProfiles.length, 2);
      expect(fakeNicRepo.appliedProfiles[0].ipAddress, '10.99.0.50');
      expect(fakeNicRepo.appliedProfiles[1].ipAddress, '192.168.1.50');
    });

    test('ping-gateway returns reachability result', () async {
      final (code, json) =
          await runJson(['ping-gateway', '--ip', '192.168.1.1']);
      expect(code, SuiteExitCode.ok);
      expect(json['data']['isReachable'], isTrue);
      expect(json['data']['latencyMs'], 1.2);
    });
  });

  group('Issue #2 Entertainment Lighting & ProAV Demo Pack Tests', () {
    test('demoProfiles includes Art-Net Primary/Secondary, sACN/ETC, and Dante AV',
        () {
      final names =
          DemoProfileGenerator.demoProfiles.map((p) => p.name).toSet();
      expect(names, contains('Art-Net Primary'));
      expect(names, contains('Art-Net Secondary'));
      expect(names, contains('sACN / ETC Lighting'));
      expect(names, contains('Dante Primary AV'));

      final artNetPrimary = DemoProfileGenerator.demoProfiles
          .firstWhere((p) => p.name == 'Art-Net Primary');
      expect(artNetPrimary.ipAddress, '2.0.0.100');
      expect(artNetPrimary.subnetMask, '255.0.0.0');
      expect(artNetPrimary.category, 'STAGE');

      final dante = DemoProfileGenerator.demoProfiles
          .firstWhere((p) => p.name == 'Dante Primary AV');
      expect(dante.ipAddress, '192.168.10.100');
      expect(dante.subnetMask, '255.255.255.0');
      expect(dante.category, 'AV');
    });
  });

  group('Issue #1 InboundSubnetSuggestion Tests', () {
    test('parses --suggest-subnet, --vlan, and --switch-name CLI args', () {
      final suggestion = InboundSubnetSuggestion.fromArgs([
        '--suggest-subnet',
        '10.101.50.1/24',
        '--vlan',
        '50',
        '--switch-name',
        'Core-SW1',
      ]);
      expect(suggestion, isNotNull);
      expect(suggestion!.networkCidr, '10.101.50.0/24');
      expect(suggestion.subnetMask, '255.255.255.0');
      expect(suggestion.suggestedHostIp, '10.101.50.100');
      expect(suggestion.suggestedGateway, '10.101.50.1');
      expect(suggestion.vlanId, 50);

      final draft = suggestion.toDraftProfile();
      expect(draft.name, 'Core-SW1 (VLAN 50)');
      expect(draft.ipAddress, '10.101.50.100');
      expect(draft.defaultGateway, '10.101.50.1');
      expect(draft.vlanId, 50);
      expect(draft.category, 'VLAN');
    });

    test('matchesProfile detects saved presets on same subnet', () {
      final suggestion = InboundSubnetSuggestion.parse(
        subnet: '10.101.50.1/24',
        vlanId: 50,
      )!;
      const matching = IpProfileModel(
        id: 'p1',
        name: 'VLAN 50 Mgmt',
        category: 'VLAN',
        isDhcp: false,
        ipAddress: '10.101.50.25',
        subnetMask: '255.255.255.0',
        cidrPrefix: 24,
        vlanId: 50,
      );
      const other = IpProfileModel(
        id: 'p2',
        name: 'Lab Static',
        category: 'LAB',
        isDhcp: false,
        ipAddress: '192.168.1.50',
        subnetMask: '255.255.255.0',
        cidrPrefix: 24,
      );
      expect(suggestion.matchesProfile(matching), isTrue);
      expect(suggestion.matchesProfile(other), isFalse);
    });
  });
}
