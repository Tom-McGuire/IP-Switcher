# IP Profile Switcher (IP Setter) — Quickly Switch Static IP & DHCP on Windows, macOS, and Linux

<p align="center">
  <img src="assets/app_icon.png" width="128" height="128" alt="IP Profile Switcher Icon" />
</p>

Plugging your laptop into a managed switch (`192.168.1.x`), an entertainment lighting console (`2.x.x.x/8` Art-Net or `10.101.x.x/16` sACN), a Dante ProAV rack (`192.168.10.x`), or an industrial PLC (`10.0.0.x`)—and then needing to **quickly switch static IP and DHCP on Windows**, macOS, or Linux when you walk back to the office—should never mean digging through buried OS adapter dialogs or forgetting your previous settings. **IP Profile Switcher (`ip-setter`)** lets you save one-click adapter profiles (including ready-to-use **Art-Net 2.x.x.x adapter preset** and ProAV/PLC packs), inspect live NIC telemetry and side-by-side diffs before applying, and **rollback network adapter settings** in a single click if something isn't reachable.

📖 **[Read the Full User Manual (`USER_MANUAL.pdf`)](USER_MANUAL.pdf)** · 🚀 **[Download via Scout Launcher](https://github.com/Tom-McGuire/Net-App-Launcher/releases)** · 📦 **[Direct IP-Switcher Releases](https://github.com/Tom-McGuire/IP-Switcher/releases)**

<p align="center">
  <img src="docs/images/ip-setter-presets.png" alt="IP Profile Switcher — Color-Coded Category Presets, Live NIC Telemetry Strip, and Side-by-Side Current Live NIC vs Target Preset Diff Inspector" width="100%" />
</p>

---

## ⬇️ Download & Scout Launcher

IP Profile Switcher is part of the **Network Suite** family of desktop network engineering tools:

- **Recommended — [Scout Launcher](https://github.com/Tom-McGuire/Net-App-Launcher):** Install, launch, auto-update, and synchronize Dark/Light Mode across all Network Suite apps from one place → **[Download Scout Launcher](https://github.com/Tom-McGuire/Net-App-Launcher/releases)**.
- **Standalone Downloads:** Grab the latest Windows (`.zip`), Linux (`.tar.gz`), or macOS (`.zip`) release bundle directly from **[IP-Switcher Releases](https://github.com/Tom-McGuire/IP-Switcher/releases)** (each release bundle also includes the headless `ip_setter_cli` worker).
- **Documentation:** See **[`USER_MANUAL.pdf`](USER_MANUAL.pdf)** for a complete illustrated walkthrough, or click the **`?`** button in the app's Top Control Bar at any time.

---

## 🚀 Key Features

- **One-Click Static IPv4, DHCP, & Art-Net / ProAV Presets**:
  - Save, pin, search, and categorize Static IPv4 or Automatic DHCP profiles with primary IPv4/CIDR, Subnet Mask, Default Gateway, Primary & Secondary DNS, secondary alias IPs (multi-homing), VLAN tags, and custom MTU.
  - Includes a built-in **Entertainment Lighting & ProAV Demo Pack** (`Art-Net Primary 2.0.0.100/8`, `Art-Net Secondary 10.0.0.100/8`, `sACN / ETC Lighting 10.101.1.100/16`, `Dante Primary AV 192.168.10.100/24`) alongside IT/PLC/Router Rescue presets via the **Interactive Demo Spotlight Walkthrough** (`Load Demo` with auto-clear).
  - **Quick DHCP** emergency button in the Top Control Bar immediately restores any selected adapter to pure automatic DHCP + DNS.

- **Pre-Switch Snapshots & Rollback Network Adapter Settings**:
  - Automatically snapshots the live adapter's exact IPv4, mask, gateway, and DNS before every switch so you can **rollback network adapter settings** with one click (`Undo Switch`), and automatically reverts if a live apply command fails.
  - Runs an ICMP gateway ping check after switching and displays live latency (`ms`) right in the telemetry strip.

- **Custom Color-Coded Category Filters**:
  - Multi-select `FilterChip` pills displaying each category's color badge, name, and live preset count (`LAB`, `FIELD`, `OFFICE`, `VLAN`, `STAGE`, `AV`, `CUSTOM`, plus unlimited custom user categories).
  - Rename, recolor, show/hide, or create categories on the fly without leaving the workspace.

- **Real-Time NIC Telemetry, Live Diffs, & Safe Dry-Run Mode**:
  - Live telemetry strip showing link state (`LINK UP` / `LINK DOWN`), mode (`DHCP` / `STATIC`), MAC, IPv4/CIDR, Subnet Mask, Gateway + ping badge, DNS, and one-click **Snapshot NIC**.
  - **Summary & NIC Diff Inspector**: Compares *Current Live NIC* vs. *Target Preset State* side-by-side, highlighting fields that will change in amber.
  - **CLI Command Preview & Dry-Run Mode**: Inspect and copy exact generated OS commands (`netsh`, `networksetup`, `nmcli`) for Windows, macOS, or Linux, and test switches safely in **Dry-Run Mode** without modifying host adapters.

- **Synchronized Dark & Light Mode + Socket Scout Integration**:
  - Live Dark & Light Mode sync via `network_suite_shared` (`SharedDeviceDatabase`) when toggled in Scout Launcher.
  - Accepts inbound CLI flags (`--suggest-subnet 10.101.50.1/24 --vlan 50 --switch-name "Core-SW1"`) and loopback IPC (`SuiteControlServer` on port `44112`) from **Socket Scout** to highlight matching presets or open a pre-filled draft preset.

- **Headless `ip_setter_cli` Worker (with Safety Guardrails)**:
  - Pure-Dart CLI (`ip_setter_cli`) for scripting, MCP automation, and `scout ip ...` workflows (`interfaces`, `profiles list|export|import`, `apply`, `set-static`, `set-dhcp`, `ping-gateway`, `gui status|results|shutdown`).
  - Mutating commands (`apply`, `set-static`, `set-dhcp`) support `--dry-run`, **require `--yes` + elevation** (exiting with code `4` if omitted or non-elevated), and support `--rollback-sec <N>` auto-revert on gateway ping failure.

---

## 🔒 Dependencies, Elevation & Security Notes

- **No External Packages Required at Runtime:** IP Profile Switcher uses native OS networking utilities directly — `netsh` / PowerShell on **Windows**, `networksetup` / `ifconfig` on **macOS**, and `nmcli` / `ip` on **Linux**.
- **Elevation & Dry-Run Mode:**
  - Viewing live NIC telemetry, managing/exporting presets, inspecting diffs/CLI previews, and running **Dry-Run Mode** work safely **without** administrator/root privileges.
  - Administrator / `pkexec` elevation is only needed when committing live network adapter changes.
- **Windows / macOS Code Signing Prompts:**
  - These tools are free, open-source community utilities and are not signed with commercial developer certificates:
  - **Windows:** If Microsoft Defender SmartScreen shows *"Windows protected your PC"*, click **"More info"** → **"Run anyway"**.
  - **macOS:** Right-click the `.app` bundle in Finder, select **Open**, and confirm (or run `xattr -cr /path/to/ip_setter.app` in Terminal).

---

## 🛠️ Building & Testing from Source

### Prerequisites
- [Flutter SDK](https://flutter.dev/docs/get-started/install) (3.47+ / Dart 3.13+)
- Desktop C++ toolchains:
  - **Windows:** Visual Studio 2022 (*Desktop development with C++*)
  - **macOS:** Xcode & Command Line Tools
  - **Linux:** `clang`, `cmake`, `ninja-build`, `pkg-config`, `libgtk-3-dev`, `liblzma-dev`, `libsqlite3-dev`

### Run, Analyze, Test & Build
```bash
git clone https://github.com/Tom-McGuire/IP-Switcher.git
cd IP-Switcher
flutter pub get

# Run desktop GUI
flutter run

# Static analysis & full unit/widget/CLI test suite
flutter analyze
flutter test

# Build pure-Dart headless CLI worker
dart build cli --target=bin/ip_setter_cli.dart -o build/cli

# Build release GUI binaries
flutter build windows --release   # Windows (x64)
flutter build linux --release     # Linux (x64)
flutter build macos --release     # macOS (Universal)
```

---

## 📄 License

MIT License. Copyright (c) 2026 Tom McGuire. See [LICENSE](LICENSE) for details.
