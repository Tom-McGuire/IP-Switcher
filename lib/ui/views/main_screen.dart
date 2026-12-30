import 'dart:ui';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import '../../domain/models/ip_profile_model.dart';
import '../../theme/app_theme.dart';
import '../view_models/ip_setter_view_model.dart';
import '../widgets/bottom_detail_inspector.dart';
import '../widgets/filter_triage_toolbar.dart';
import '../widgets/guided_tour_overlay.dart';
import '../widgets/import_export_dialog.dart';
import '../widgets/profile_data_table.dart';
import '../widgets/profile_editor_dialog.dart';
import '../widgets/status_alert_banner.dart';
import '../widgets/top_control_bar.dart';

class MainScreen extends StatefulWidget {
  const MainScreen({super.key});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> with WidgetsBindingObserver {
  final GlobalKey _zone2InterfaceKey = GlobalKey();
  final GlobalKey _zone3ActionsKey = GlobalKey();
  final GlobalKey _filterToolbarKey = GlobalKey();
  final GlobalKey _profileTableKey = GlobalKey();
  final GlobalKey _bottomInspectorKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Future<AppExitResponse> didRequestAppExit() async {
    final vm = Provider.of<IpSetterViewModel>(context, listen: false);
    await vm.stopAllServices();
    return AppExitResponse.exit;
  }

  List<GuidedTourStep> _buildTourSteps(IpSetterViewModel vm) {
    return [
      GuidedTourStep(
        targetKey: _zone2InterfaceKey,
        title: 'Zone 2: Network Interface Selector & Live Telemetry',
        description:
            'Select the target Ethernet or Wi-Fi adapter you want to configure, copy its active IPv4 address with one click, or refresh live link state, MAC, subnet mask, gateway, and DNS telemetry.',
      ),
      GuidedTourStep(
        targetKey: _zone3ActionsKey,
        title: 'Zone 3: New Preset, Quick DHCP & Dry-Run Mode',
        description:
            'Create custom static or DHCP presets, trigger instant Quick DHCP recovery, or toggle Dry-Run Mode to safely simulate switches and inspect generated OS commands without modifying host adapters.',
      ),
      GuidedTourStep(
        targetKey: _filterToolbarKey,
        title: 'Category Filters & Search Triage Toolbar',
        description:
            'Monitor live NIC telemetry, snapshot your active adapter into a preset, search across names/IPs/notes, and filter with mode chips and custom color-coded category pills.',
      ),
      GuidedTourStep(
        targetKey: _profileTableKey,
        title: 'Saved IP Presets Data Table & One-Click Apply',
        description:
            'Sort and resize columns, pin favorites, and click Apply to switch your adapter in one click. Presets matching your live NIC configuration are automatically highlighted.',
      ),
      GuidedTourStep(
        targetKey: _bottomInspectorKey,
        title: 'Bottom Detail Inspector (Live Diff, CLI Preview & Audit)',
        description:
            'Review side-by-side Live NIC vs. Target Preset diffs, preview cross-platform CLI commands (Windows netsh, macOS networksetup, Linux nmcli), and inspect execution and gateway ping logs.',
        onStepEnter: () {
          if (vm.filteredProfiles.isNotEmpty) {
            final target = vm.selectedProfile ?? vm.filteredProfiles.first;
            vm.selectProfile(target);
            vm.setInspectorTab(0);
          }
        },
      ),
    ];
  }

  Future<void> _openProfileEditor(
    BuildContext context, {
    IpProfileModel? initialProfile,
  }) async {
    final vm = context.read<IpSetterViewModel>();
    final saved = await showDialog<IpProfileModel>(
      context: context,
      builder: (_) => ProfileEditorDialog(
        initialProfile: initialProfile,
        onSnapshotActiveNic: vm.createTemplateFromActiveNic,
      ),
    );
    if (saved != null) {
      await vm.saveProfile(saved);
    }
  }

  Future<void> _openSnapshotDialog(BuildContext context) async {
    final vm = context.read<IpSetterViewModel>();
    final template = vm.createTemplateFromActiveNic();
    await _openProfileEditor(context, initialProfile: template);
  }

  Future<void> _openImportExportDialog(BuildContext context) async {
    final vm = context.read<IpSetterViewModel>();
    await showDialog<void>(
      context: context,
      builder: (_) => ImportExportDialog(
        exportedJson: vm.exportPresetsJson(),
        onImportJson: vm.importPresetsJson,
        onResetDefaults: vm.resetToDefaultPresets,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isLoading =
        context.select<IpSetterViewModel, bool>((vm) => vm.isLoading);
    final isDemoMode =
        context.select<IpSetterViewModel, bool>((vm) => vm.isDemoMode);
    final hasPendingDraft = context.select<IpSetterViewModel, bool>(
      (vm) => vm.pendingDraftProfile != null,
    );
    final vm = context.read<IpSetterViewModel>();

    if (hasPendingDraft) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final draft = vm.consumePendingDraftProfile();
        if (draft != null) {
          _openProfileEditor(context, initialProfile: draft);
        }
      });
    }

    return Scaffold(
      backgroundColor: AppTheme.windowBackground,
      body: GuidedTourOverlay(
        isActive: isDemoMode,
        onFinish: vm.endDemoWalkthrough,
        steps: _buildTourSteps(vm),
        child: Column(
          children: [
            // 1. TOP CONTROL BAR
            TopControlBar(
              onNewProfile: () => _openProfileEditor(context),
              onImportExport: () => _openImportExportDialog(context),
              zone2Key: _zone2InterfaceKey,
              zone3Key: _zone3ActionsKey,
            ),

            // 2. GLOBAL ALERT / STATUS BANNER (Conditional)
            const StatusAlertBanner(),

            // 3. FILTER & TRIAGE TOOLBAR (+ Live NIC Telemetry Strip)
            KeyedSubtree(
              key: _filterToolbarKey,
              child: FilterTriageToolbar(
                onSnapshotActiveNic: () => _openSnapshotDialog(context),
              ),
            ),

            // 4. PRIMARY DATA WORKSPACE (Expanded Virtualized Data Table)
            Expanded(
              child: KeyedSubtree(
                key: _profileTableKey,
                child: isLoading
                    ? Center(
                        child: CircularProgressIndicator(
                          color: AppTheme.primaryAccent,
                        ),
                      )
                    : ProfileDataTable(
                        onEditProfile: (profile) => _openProfileEditor(
                          context,
                          initialProfile: profile,
                        ),
                        onNewProfile: () => _openProfileEditor(context),
                        onSnapshotActiveNic: () => _openSnapshotDialog(context),
                      ),
              ),
            ),

            // 5. COLLAPSIBLE DETAIL INSPECTOR & PERSISTENT STATUS BAR
            KeyedSubtree(
              key: _bottomInspectorKey,
              child: const BottomDetailInspector(),
            ),
          ],
        ),
      ),
    );
  }
}
