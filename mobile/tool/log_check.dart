// Runs the log reader and analyzer on .bin files and prints the report, to compare with
// the desktop:  python -m flightdeck.analyzer LOG.bin
//   dart run tool/log_check.dart LOG.bin
import 'dart:io';

import 'package:flightdeck_mobile/core/analyzer.dart';
import 'package:flightdeck_mobile/core/dataflash.dart';

void main(List<String> args) {
  for (final p in args) {
    final sw = Stopwatch()..start();
    final d = parseDataflash(File(p).readAsBytesSync());
    final parseMs = sw.elapsedMilliseconds;
    final r = analyze(d);
    stdout.writeln(r.toMarkdown(p));
    stdout.writeln('(${d.msgs.length} message types, parse $parseMs ms, analyse ${sw.elapsedMilliseconds - parseMs} ms)');
  }
}
