import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:material_ui/material_ui.dart';
import 'package:network_suite_shared/network_suite_shared.dart';
import 'package:provider/provider.dart';
import 'cli/ip_setter_cli_runner.dart';
import 'data/repositories/nic_repository.dart';
import 'data/repositories/profile_repository.dart';
import 'data/services/database_service.dart';
import 'data/services/gateway_ping_service.dart';
import 'data/services/nic_backend_service.dart';
import 'domain/models/inbound_subnet_suggestion.dart';
import 'theme/app_theme.dart';
import 'ui/view_models/ip_setter_view_model.dart';
import 'ui/views/main_screen.dart';

String? _readArgValue(List<String> args, String flag) {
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

Future<void> main([List<String> args = const []]) async {
  WidgetsFlutterBinding.ensureInitialized();

  final dataDir = _readArgValue(args, '--data-dir');
  if (dataDir != null && dataDir.isNotEmpty) {
    SuitePaths.setDataDirOverride(dataDir);
  }

  final inboundSuggestion = InboundSubnetSuggestion.fromArgs(args);
  final controlPortStr = _readArgValue(args, '--control-port');
  final controlPort =
      controlPortStr != null ? int.tryParse(controlPortStr) : null;
  final controlHost = _readArgValue(args, '--control-host') ?? '127.0.0.1';
  final controlToken = _readArgValue(args, '--control-token') ??
      Platform.environment['SCOUT_CONTROL_TOKEN'];

  try {
    await SharedDeviceDatabase.instance.init();
    final initialMode = await SharedDeviceDatabase.instance.getThemeMode();
    AppTheme.isDark = (initialMode == 'dark');
  } catch (_) {
    AppTheme.isDark = true;
  }

  final databaseService = DatabaseService();
  final nicBackendService = NicBackendService();
  final gatewayPingService = GatewayPingService();

  final profileRepository = ProfileRepository(databaseService);
  final nicRepository = NicRepository(nicBackendService, gatewayPingService);

  final viewModel = IpSetterViewModel(
    profileRepository: profileRepository,
    nicRepository: nicRepository,
    initialSubnetSuggestion: inboundSuggestion,
  )..initialize();

  runApp(
    ChangeNotifierProvider<IpSetterViewModel>.value(
      value: viewModel,
      child: IpSetterApp(
        viewModel: viewModel,
        controlPort: controlPort,
        controlHost: controlHost,
        controlToken: controlToken,
      ),
    ),
  );
}

class IpSetterApp extends StatefulWidget {
  final SharedDeviceDatabase? sharedDatabase;
  final IpSetterViewModel? viewModel;
  final int? controlPort;
  final String controlHost;
  final String? controlToken;

  const IpSetterApp({
    super.key,
    this.sharedDatabase,
    this.viewModel,
    this.controlPort,
    this.controlHost = '127.0.0.1',
    this.controlToken,
  });

  @override
  State<IpSetterApp> createState() => _IpSetterAppState();
}

class _IpSetterAppState extends State<IpSetterApp> with WidgetsBindingObserver {
  StreamSubscription<void>? _dbSub;
  String _themeMode = AppTheme.isDark ? 'dark' : 'light';
  SuiteControlServer? _controlServer;

  SharedDeviceDatabase get _db =>
      widget.sharedDatabase ?? SharedDeviceDatabase.instance;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _syncTheme();
    _dbSub = _db.onDatabaseChanged.listen((_) {
      _syncTheme();
    });
    if (!Platform.environment.containsKey('FLUTTER_TEST')) {
      unawaited(_startControlServer());
    }
  }

  Future<void> _startControlServer() async {
    final vm = widget.viewModel;
    final server = SuiteControlServer(
      appId: 'ip-setter',
      version: ipSetterVersion,
      port: widget.controlPort ?? SuiteControlPorts.ipSetter,
      host: widget.controlHost,
      mode: 'gui',
      authToken: widget.controlToken,
      runtimeRegistry: SuiteRuntimeRegistry(),
      onStatus: () {
        final nic = vm?.selectedInterface;
        return {
          'appId': 'ip-setter',
          'isApplying': vm?.isApplying ?? false,
          'dryRunMode': vm?.dryRunMode ?? false,
          'isDemoMode': vm?.isDemoMode ?? false,
          'isElevated': vm?.isElevated ?? false,
          'profileCount': vm?.allProfiles.length ?? 0,
          'selectedInterface': nic != null ? interfaceToCliJson(nic) : null,
        };
      },
      onCapabilities: () => {
        'appId': 'ip-setter',
        'appName': 'IP Profile Switcher',
        'version': ipSetterVersion,
        'mode': 'gui',
        'defaultControlPort': SuiteControlPorts.ipSetter,
        'actions': const ['refresh', 'dry-run', 'suggest-subnet', 'demo'],
      },
      onResults: () {
        final profiles = vm?.allProfiles ?? const [];
        final interfaces = vm?.interfaces ?? const [];
        return {
          'interfaceCount': interfaces.length,
          'interfaces':
              interfaces.map(interfaceToCliJson).toList(growable: false),
          'profileCount': profiles.length,
          'profiles': profiles.map(profileToCliJson).toList(growable: false),
        };
      },
      onAction: (actionName, params) async {
        if (vm == null) {
          throw StateError('ViewModel is not attached to control server.');
        }
        switch (actionName) {
          case 'refresh':
            await vm.refreshInterfaces(checkGatewayPing: true);
            return {
              'interfaceCount': vm.interfaces.length,
              'selectedInterface': vm.selectedInterface != null
                  ? interfaceToCliJson(vm.selectedInterface!)
                  : null,
            };
          case 'dry-run':
            final enabled = params['enabled'] as bool? ?? !vm.dryRunMode;
            vm.toggleDryRunMode(enabled);
            return {'dryRunMode': vm.dryRunMode};
          case 'suggest-subnet':
            final suggestion = InboundSubnetSuggestion.fromJson(params);
            if (suggestion == null) {
              throw ArgumentError(
                'Invalid subnet payload; expected {"subnet": "<ipv4>/<cidr>"}.',
              );
            }
            vm.applyInboundSubnetSuggestion(suggestion);
            return {
              'networkCidr': suggestion.networkCidr,
              'suggestedHostIp': suggestion.suggestedHostIp,
              'vlanId': suggestion.vlanId,
              'openedDraftEditor': vm.pendingDraftProfile != null,
            };
          case 'demo':
            final start = params['start'] as bool? ?? !vm.isDemoMode;
            if (start) {
              vm.startDemoWalkthrough();
            } else {
              vm.endDemoWalkthrough();
            }
            return {'isDemoMode': vm.isDemoMode};
          default:
            throw ArgumentError('Unknown action: $actionName');
        }
      },
      onShutdown: () async {
        await _teardownRuntime();
        exit(0);
      },
    );

    try {
      await server.start();
      _controlServer = server;
    } catch (e) {
      debugPrint('SuiteControlServer startup warning: $e');
    }
  }

  Future<void> _teardownRuntime() async {
    try {
      await _controlServer?.stop();
      _controlServer = null;
    } catch (_) {}
    try {
      await widget.viewModel?.stopAllServices();
    } catch (_) {}
  }

  @override
  Future<AppExitResponse> didRequestAppExit() async {
    await _teardownRuntime();
    return AppExitResponse.exit;
  }

  Future<void> _syncTheme() async {
    try {
      final mode = await _db.getThemeMode();
      if (!mounted) return;
      if (mode != _themeMode || (mode == 'dark') != AppTheme.isDark) {
        setState(() {
          _themeMode = mode;
          AppTheme.isDark = (mode == 'dark');
        });
      }
    } catch (_) {
      // Ignore transient shared DB errors and retain current theme.
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _dbSub?.cancel();
    unawaited(_controlServer?.stop());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'IP Profile Switcher',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme(),
      darkTheme: AppTheme.darkTheme(),
      themeMode: AppTheme.isDark ? ThemeMode.dark : ThemeMode.light,
      home: KeyedSubtree(
        key: ValueKey(_themeMode),
        child: const MainScreen(),
      ),
    );
  }
}
