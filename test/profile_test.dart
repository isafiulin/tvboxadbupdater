import 'dart:io';

import 'package:box_flasher/flasher.dart';
import 'package:flutter_test/flutter_test.dart';

/// Runs against the real APK library in ../../stb-base (catalog.tsv + devices/*/profile.txt).
const base = '../../stb-base';

void main() {
  late Directory fw;
  setUpAll(() {
    fw = Directory.systemTemp.createTempSync('fw');
    Directory('${fw.path}/profiles').createSync();
    for (final d in Directory('$base/devices').listSync().whereType<Directory>()) {
      final f = File('${d.path}/profile.txt');
      if (f.existsSync()) f.copySync('${fw.path}/profiles/${d.uri.pathSegments[d.uri.pathSegments.length - 2]}.txt');
    }
    Link('${fw.path}/apks').createSync(Directory('$base/apks').absolute.path);
  });
  tearDownAll(() => fw.deleteSync(recursive: true));

  test('profile pick: model first, then generic', () {
    expect(Profile.pick(fw.path, 'X96Q', 29)!.id, 'x96q');
    expect(Profile.pick(fw.path, 'X96Q', 30)!.id, 'generic');
    expect(Profile.pick(fw.path, 'A95X_R1', 23)!.id, 'a95x_r1');
    expect(Profile.pick(fw.path, 'Other', 25)!.id, 'generic');
    expect(Profile.pick(fw.path, 'Other', 21), isNull);
    final g = Profile.pick(fw.path, 'Other', 30)!;
    expect(g.apps, contains('com.box.launcher'));
    expect(g.optional, {'com.google.android.webview'});
  });

  test('catalog pick per Android version and ABI', () {
    final c = Catalog.load(fw.path);
    const v7 = ['armeabi-v7a', 'armeabi'];
    const a64 = ['arm64-v8a', 'armeabi-v7a', 'armeabi'];
    String? wv(int sdk, List<String> abis) => c.pick('com.google.android.webview', sdk, abis)?.path;
    expect(wv(23, v7), contains('106.'));
    expect(wv(25, v7), '${'com.google.android.webview'}/119.0.6045.194_armeabi-v7a_max28');
    expect(wv(28, v7), contains('138.0.7204.181_armeabi-v7a'));
    expect(wv(28, a64), contains('138.0.7204.181_arm64-v8a+armeabi-v7a'));
    expect(wv(29, v7), contains('159.0.8154.33_armeabi-v7a'));
    expect(wv(34, a64), contains('159.0.8154.58_arm64-v8a+armeabi-v7a'));
    expect(c.pick('com.phlox.tvwebbrowser', 23, v7)!.name, '1.8.6');
    expect(c.pick('com.phlox.tvwebbrowser', 24, v7)!.name, '3.1.1');
    expect(c.pick('org.smarttube.stable', 30, a64)!.path, contains('arm64-v8a'));
    expect(c.pick('org.smarttube.stable', 30, v7)!.path, contains('armeabi-v7a'));
    expect(c.pick('com.ionitech.airscreen', 23, v7)!.name, '2.15.1');
    expect(c.pick('com.ionitech.airscreen', 29, a64)!.path, contains('2.18.1_arm64-v8a'));
    expect(c.pick('com.ionitech.airscreen', 30, ['x86']), isNull);
  });

  test('shell quoting', () {
    expect(shq("a|b;c d"), "'a|b;c d'");
    expect(shq("it's"), "'it'\\''s'");
  });
}
