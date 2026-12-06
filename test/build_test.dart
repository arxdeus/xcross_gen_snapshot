import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross_gen_snapshot/src/build.dart';

void main() {
  late Directory kits;
  setUp(() => kits = Directory.systemTemp.createTempSync('kits'));
  tearDown(() => kits.deleteSync(recursive: true));

  void sdk(String version, {bool lib = true}) {
    Directory(
      p.join(kits.path, 'Include', version, 'um'),
    ).createSync(recursive: true);
    if (lib) {
      Directory(
        p.join(kits.path, 'Lib', version, 'um'),
      ).createSync(recursive: true);
    }
  }

  test('picks the newest complete Windows SDK numerically', () {
    sdk('10.0.9600.0');
    sdk('10.0.22621.0');
    sdk('10.0.26100.0');
    sdk('10.0.28000.0', lib: false);
    Directory(p.join(kits.path, 'Include', 'wdf')).createSync();
    expect(newestWindowsSdkVersion(kits.path), '10.0.26100.0');
  });

  test('returns null without SDKs', () {
    expect(newestWindowsSdkVersion(kits.path), isNull);
  });
}
