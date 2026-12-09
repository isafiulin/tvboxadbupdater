// Prints what BoxFlasher shows for a box (status + real hardware), changes nothing.
// Usage: dart run bin/box_info.dart <firmware_dir> <adb> <ip>
import 'dart:io';

import 'package:box_flasher/flasher.dart';

Future<void> main(List<String> args) async {
  if (args.length < 3) {
    stderr.writeln('usage: box_info <firmware_dir> <adb> <ip>');
    exit(2);
  }
  final f = Flasher(Env(args[1], args[0]), args[2], stdout.writeln);
  if (!await f.connect(tries: 2)) {
    stderr.writeln('no adb to ${f.serial}');
    exit(1);
  }
  final pr = await f.probe();
  stdout.writeln('${pr.model}: ${pr.status}${pr.detail == null ? '' : ' (${pr.detail})'}');
  final hw = await f.hardware();
  stdout.writeln(hw.short);
  for (final (k, v) in hw.rows) {
    stdout.writeln('  $k: $v');
  }
}
