import 'dart:io';

import 'package:ip_setter/cli/ip_setter_cli_runner.dart';

Future<void> main(List<String> args) async {
  final runner = IpSetterCliRunner();
  runner.installSignalHandlers();
  try {
    exitCode = await runner.run(args);
  } finally {
    await runner.disposeSignalHandlers();
  }
}
