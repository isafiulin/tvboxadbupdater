import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'catalog.dart';
import 'hardware.dart';

export 'catalog.dart';
export 'hardware.dart';

/// Stock firmware of the old single-image layout (apply.sh in the firmware root, A95X only).
const stockFingerprint =
    'Android/A95X_R1_RTL/A95X_R1_RTL:6.0.1/MXC89L/xfwu02222034:userdebug/test-keys';

const remoteDir = '/data/local/tmp/golden';

/// Quotes [s] for the box's /system/bin/sh.
String shq(String s) => "'${s.replaceAll("'", "'\\''")}'";

/// What a box is, as seen by a quick scan.
class Probe {
  final String model;
  final String status;
  final bool flashable;
  final String? detail;
  Probe(this.model, this.status, this.flashable, [this.detail]);
}

enum BoxState { idle, running, done, failed }

/// Finds adb and the firmware folder next to the executable.
class Env {
  final String adb;
  final String firmware;
  Env(this.adb, this.firmware);

  static String get exeDir {
    final exe = File(Platform.resolvedExecutable);
    var dir = exe.parent;
    // macOS: .../BoxFlasher.app/Contents/MacOS/box_flasher -> folder holding the .app
    if (Platform.isMacOS) {
      dir = dir.parent.parent.parent;
    }
    return dir.path;
  }

  static Env? detect() {
    final base = exeDir;
    final sep = Platform.pathSeparator;
    final candidatesAdb = <String>[
      if (Platform.isWindows) '$base${sep}adb${sep}adb.exe',
      if (!Platform.isWindows) '$base${sep}adb${sep}adb',
      if (Platform.isMacOS)
        '${Platform.environment['HOME']}/Library/Android/sdk/platform-tools/adb',
    ];
    final adb = candidatesAdb.firstWhere((p) => File(p).existsSync(),
        orElse: () => Platform.isWindows ? 'adb.exe' : 'adb');
    final candidatesFw = <String>[
      '$base${sep}firmware',
      if (Platform.environment['BOX_FIRMWARE'] != null)
        Platform.environment['BOX_FIRMWARE']!,
    ];
    final fw = candidatesFw.firstWhere(
        (p) =>
            File('$p${sep}apply.sh').existsSync() ||
            Directory('$p${sep}systems').existsSync() ||
            Directory('$p${sep}profiles').existsSync(),
        orElse: () => '');
    if (fw.isEmpty) return null;
    return Env(adb, fw);
  }
}

class CmdResult {
  final int code;
  final String out;
  CmdResult(this.code, this.out);
  bool get ok => code == 0;
}

/// Flashes one box at [ip] with the golden firmware.
class Flasher {
  final Env env;
  final String ip;
  final void Function(String) log;
  Flasher(this.env, this.ip, this.log);

  String get serial => ip.contains(':') ? ip : '$ip:5555';

  Future<CmdResult> adb(List<String> args,
      {Duration timeout = const Duration(minutes: 2)}) async {
    try {
      final p = await Process.start(env.adb, args, runInShell: false);
      final out = StringBuffer();
      final f1 = p.stdout.transform(utf8.decoder).forEach(out.write);
      final f2 = p.stderr.transform(utf8.decoder).forEach(out.write);
      final code = await p.exitCode.timeout(timeout, onTimeout: () {
        p.kill();
        return -1;
      });
      await Future.wait([f1, f2]).timeout(const Duration(seconds: 5),
          onTimeout: () => <void>[]);
      return CmdResult(code, out.toString().replaceAll('\r', '').trim());
    } catch (e) {
      return CmdResult(-2, '$e');
    }
  }

  Future<CmdResult> sh(String cmd, {Duration timeout = const Duration(minutes: 2)}) =>
      adb(['-s', serial, 'shell', cmd], timeout: timeout);

  Future<String> prop(String name) async => (await sh('getprop $name')).out.trim();

  Future<int> sdk() async => int.tryParse(await prop('ro.build.version.sdk')) ?? 0;

  Future<List<String>> abis() async =>
      (await prop('ro.product.cpu.abilist')).split(',').map((e) => e.trim()).toList();

  /// Real RAM, storage, SoC etc. (no root). Partial output still parses.
  Future<Hardware> hardware() async {
    final gp = await sh('getprop', timeout: const Duration(seconds: 30));
    final script = hardwareScript.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty).join(' ; ');
    final raw = await sh(script, timeout: const Duration(seconds: 30));
    return Hardware.parse(gp.out, raw.out);
  }

  /// Profile id this box was set up with by [runProfile], or ''.
  Future<String> installedProfile() async {
    final v = (await sh('settings get global box_profile')).out.trim();
    return v == 'null' ? '' : v;
  }

  /// Classifies an already connected box for the scan list.
  Future<Probe> probe() async {
    final model = await prop('ro.product.model');
    final fp = await prop('ro.build.fingerprint');
    final sys = await matchSystem();
    if (sys != null) {
      if (await prop('ro.box.golden') == '1') return Probe(model, 'Уже прошита', false);
      return Probe(model, 'Можно прошивать', true, 'Образ ${sys.name}');
    }
    final sdk = await this.sdk();
    final p = Profile.pick(env.firmware, model, sdk);
    if (p == null) {
      return Probe(model, 'Другая прошивка', false, 'Сборка: $fp (SDK $sdk), профиля нет');
    }
    if (await installedProfile() == p.id) return Probe(model, 'Уже прошита', false);
    return Probe(model, 'Можно: ${p.name}', true, 'Профиль ${p.id} (SDK $sdk)');
  }

  Future<bool> connect({int tries = 5, bool verbose = false}) async {
    for (var i = 0; i < tries; i++) {
      if (i == 0 && verbose) {
        // First call on a PC starts the adb server; give it time and show what happened.
        final v = await adb(['start-server'], timeout: const Duration(seconds: 30));
        log('adb start-server: ${v.code == 0 ? 'ok' : 'код ${v.code}'} ${v.out}');
      }
      await adb(['disconnect', serial], timeout: const Duration(seconds: 10));
      final r = await adb(['connect', serial], timeout: const Duration(seconds: 20));
      if (verbose) log('adb connect (попытка ${i + 1}/$tries): ${r.code == -1 ? 'таймаут' : r.out}');
      if (r.out.contains('connected to')) {
        final st = await adb(['-s', serial, 'get-state'],
            timeout: const Duration(seconds: 10));
        final s = st.out.trim();
        if (verbose) log('состояние: ${s.isEmpty ? 'нет ответа (${st.code})' : s}');
        if (s == 'device') return true;
        if (s.contains('unauthorized')) {
          log('Приставка просит подтвердить отладку на экране — нажмите «ОК» пультом');
        }
      }
      await Future.delayed(const Duration(seconds: 3));
    }
    return false;
  }

  Future<bool> waitBoot(Duration limit) async {
    final end = DateTime.now().add(limit);
    while (DateTime.now().isBefore(end)) {
      if (await connect(tries: 1)) {
        if (await prop('sys.boot_completed') == '1') return true;
      }
      await Future.delayed(const Duration(seconds: 5));
    }
    return false;
  }

  /// The system image in firmware/systems/ whose match.txt fits this box (every
  /// `prop=value` line equal to getprop), or the old root apply.sh for the A95X build.
  Future<({String name, String dir})?> matchSystem() async {
    final sep = Platform.pathSeparator;
    final root = Directory('${env.firmware}${sep}systems');
    if (root.existsSync()) {
      final dirs = root.listSync().whereType<Directory>().toList()
        ..sort((a, b) => a.path.compareTo(b.path));
      for (final d in dirs) {
        final m = File('${d.path}${sep}match.txt');
        if (!m.existsSync() || !File('${d.path}${sep}apply.sh').existsSync()) continue;
        var ok = true, any = false;
        for (var l in m.readAsLinesSync()) {
          l = l.trim();
          if (l.isEmpty || l.startsWith('#') || !l.contains('=')) continue;
          final i = l.indexOf('=');
          any = true;
          if (await prop(l.substring(0, i).trim()) != l.substring(i + 1).trim()) {
            ok = false;
            break;
          }
        }
        if (ok && any) return (name: d.uri.pathSegments.where((s) => s.isNotEmpty).last, dir: d.path);
      }
    }
    if (File('${env.firmware}${sep}apply.sh').existsSync() &&
        await prop('ro.build.fingerprint') == stockFingerprint) {
      return (name: 'a95x_r1', dir: env.firmware);
    }
    return null;
  }

  String _su = '';

  /// Runs [cmd] as root. SuperSU-style su takes -c; AOSP userdebug su takes a uid.
  Future<CmdResult> rootSh(String cmd, {Duration timeout = const Duration(minutes: 2)}) async {
    if (_su.isEmpty) {
      _su = (await sh('su -c id')).out.contains('uid=0') ? 'su -c' : 'su 0 sh -c';
    }
    return sh('$_su ${shq(cmd)}', timeout: timeout);
  }

  Future<CmdResult> runApply() async {
    final r = await rootSh('sh $remoteDir/apply.sh', timeout: const Duration(minutes: 20));
    for (final l in r.out.split('\n')) {
      if (l.trim().isNotEmpty) log('  $l');
    }
    return r;
  }

  /// Returns null on success, or an error message.
  Future<String?> run({bool force = false}) async {
    log('Подключение к $serial…');
    log('ADB: ${env.adb}');
    if (!await connect(verbose: true)) {
      return 'Нет связи по ADB (порт 5555). Если состояние «offline» — отключите ADB '
          'на других компьютерах и перезагрузите приставку.';
    }

    final model = await prop('ro.product.model');
    final fp = await prop('ro.build.fingerprint');
    log('Модель: $model');
    final hw = await hardware();
    for (final (k, v) in hw.rows) {
      log('  $k: $v');
    }
    final sys = await matchSystem();
    if (sys == null) {
      final sdk = await this.sdk();
      final abis = await this.abis();
      final p = Profile.pick(env.firmware, model, sdk);
      if (p == null) {
        return 'Другая прошивка и нет профиля для $model, Android SDK $sdk, '
            'не трогаю:\n$fp';
      }
      return runProfile(p, sdk, abis, force: force);
    }
    log('Образ системы: ${sys.name}');
    if (await prop('ro.box.golden') == '1' && !force) {
      return 'Уже прошита (ro.box.golden=1). Включите «Перепрошить», если нужно заново.';
    }
    final su = await rootSh('id');
    if (!su.out.contains('uid=0')) return 'Нет root (su): ${su.out}';

    log('Копирование прошивки на приставку…');
    await sh('rm -rf $remoteDir; mkdir -p $remoteDir');
    // Only the /system image parts; apks/ and profiles/ are for other boxes (adb install mode).
    for (final e in Directory(sys.dir).listSync()) {
      final name = e.uri.pathSegments.where((s) => s.isNotEmpty).last;
      if (name == 'apks' || name == 'profiles' || name == 'systems' || name.startsWith('.')) {
        continue;
      }
      final push = await adb(['-s', serial, 'push', e.path, '$remoteDir/$name'],
          timeout: const Duration(minutes: 30));
      if (!push.ok) return 'Ошибка копирования $name: ${push.out}';
      log('  $name: ${push.out.split('\n').last}');
    }

    log('Запись системы…');
    var apply = await runApply();
    if (!apply.out.contains('DONE') && apply.out.contains('no space')) {
      // Files of running apps stay allocated after deletion; a reboot frees them.
      log('Не хватило места на /system — перезагружаю приставку и повторяю…');
      await sh('reboot', timeout: const Duration(seconds: 20));
      await adb(['disconnect', serial], timeout: const Duration(seconds: 10));
      await Future.delayed(const Duration(seconds: 40));
      if (!await waitBoot(const Duration(minutes: 8))) {
        return 'Приставка не вернулась после перезагрузки';
      }
      await Future.delayed(const Duration(seconds: 10));
      apply = await runApply();
    }
    if (!apply.out.contains('DONE')) return 'Скрипт apply.sh не завершился';

    log('Сброс до заводских и перезагрузка…');
    await rootSh('mkdir -p /cache/recovery; '
        'echo --wipe_data > /cache/recovery/command; '
        'echo --locale=ru_RU >> /cache/recovery/command; sync; reboot recovery',
        timeout: const Duration(seconds: 30));
    await adb(['disconnect', serial], timeout: const Duration(seconds: 10));
    await Future.delayed(const Duration(seconds: 60));

    log('Ожидание загрузки (до 20 минут)…');
    log('Сброс стирает Wi-Fi: если приставка подключена по Wi-Fi, после загрузки '
        'подключите её к той же сети пультом (Настройки → Сеть). По кабелю ничего делать не нужно.');
    if (!await waitBoot(const Duration(minutes: 20))) {
      return 'Приставка не появилась в сети за 20 минут. Система уже записана и сброс сделан; '
          'если приставка на Wi-Fi — подключите её к сети пультом. IP мог смениться — '
          'найдите приставки заново: прошитая будет в статусе «Уже прошита».';
    }
    await Future.delayed(const Duration(seconds: 15));

    log('Проверка…');
    if (await prop('ro.box.golden') != '1') return 'После загрузки нет отметки прошивки';
    // First boot after the wipe still installs apps (H96: vendor preinstall.sh), so wait.
    var focus = CmdResult(0, '');
    final until = DateTime.now().add(const Duration(minutes: 5));
    while (DateTime.now().isBefore(until)) {
      // Someone may have Settings open (reconnecting Wi-Fi); HOME shows what the box boots to.
      await sh('input keyevent KEYCODE_HOME');
      await Future.delayed(const Duration(seconds: 3));
      focus = await sh('dumpsys window 2>/dev/null | grep -m1 mCurrentFocus');
      if (focus.out.contains('com.box.launcher')) break;
      await Future.delayed(const Duration(seconds: 10));
    }
    final crashes = await sh('logcat -d | grep -c "FATAL EXCEPTION"');
    log('Экран: ${focus.out.contains('com.box.launcher') ? 'BoxLauncher' : focus.out}');
    log('Падений после загрузки: ${crashes.out}');
    if (!focus.out.contains('com.box.launcher')) {
      return 'Загрузилась, но на экране не BoxLauncher';
    }
    return null;
  }
}

extension ProfileInstall on Flasher {
  /// versionCode of [pkg] on the box, or -1 when it is not installed for user 0.
  Future<int> installedVersion(String pkg) async {
    final r = await sh('dumpsys package $pkg | grep -m1 versionCode');
    final m = RegExp(r'versionCode=(\d+)').firstMatch(r.out);
    if (m == null) return -1;
    final users = await sh('pm list packages $pkg');
    return users.out.split('\n').any((l) => l.trim() == 'package:$pkg') ? int.parse(m.group(1)!) : -1;
  }

  /// Installs [p]'s apps (builds picked from the catalog for this SDK/ABI) and sets BoxLauncher
  /// as home. No root, no /system changes, no reset.
  Future<String?> runProfile(Profile p, int sdk, List<String> abis, {bool force = false}) async {
    final sep = Platform.pathSeparator;
    log('Профиль: ${p.name} (${p.id}), Android SDK $sdk, ${abis.join(',')}');
    if (await installedProfile() == p.id && !force) {
      return 'Уже прошита (профиль ${p.id}). Включите «Перепрошить», если нужно заново.';
    }
    final cat = Catalog.load(env.firmware);
    final grant = sdk >= 23 ? ['-g'] : <String>[];
    for (final pkg in p.apps) {
      final opt = p.optional.contains(pkg);
      final e = cat.pick(pkg, sdk, abis);
      if (e == null) {
        if (opt) {
          log('$pkg: нет сборки для SDK $sdk, пропускаю');
          continue;
        }
        return 'Нет сборки $pkg для Android SDK $sdk (${abis.join(',')})';
      }
      final have = await installedVersion(pkg);
      if (have >= e.code) {
        log('$pkg: уже стоит ${have == e.code ? e.name : 'новее ($have)'}');
        continue;
      }
      final dir = Directory('${env.firmware}${sep}apks$sep${e.path.replaceAll('/', sep)}');
      final parts = dir.existsSync()
          ? (dir.listSync().whereType<File>().map((f) => f.path).where((f) => f.endsWith('.apk')).toList()
            ..sort())
          : <String>[];
      if (parts.isEmpty) return 'Нет файлов firmware/apks/${e.path}';
      final args = parts.length == 1
          ? ['-s', serial, 'install', '-r', ...grant, parts.first]
          : ['-s', serial, 'install-multiple', '-r', ...grant, ...parts];
      log('Установка $pkg ${e.name} (${e.path})…');
      var r = await adb(args, timeout: const Duration(minutes: 15));
      if (!r.out.contains('Success')) {
        // Wi-Fi/Ethernet hiccups drop the box to "offline" mid-push: reconnect and retry once.
        log('  не вышло (${_oneLine(r.out)}), повтор…');
        if (!await connect(tries: 5)) return 'Связь с приставкой пропала';
        r = await adb(args, timeout: const Duration(minutes: 15));
      }
      if (!r.out.contains('Success')) {
        if (opt) {
          log('  $pkg не установился (${_oneLine(r.out)}), пропускаю');
          continue;
        }
        return 'Не установилось $pkg ${e.name}: ${_oneLine(r.out)}';
      }
    }

    if (p.tiles.isNotEmpty) {
      await sh('settings put global box_launcher_tiles ${shq(p.tiles.join(';'))}');
    }
    if (p.webview.isNotEmpty && sdk >= 24) {
      final w = await sh('cmd webviewupdate set-webview-implementation ${p.webview}');
      log('WebView: ${w.out.isEmpty ? p.webview : w.out}');
    }

    if (p.timezone.isNotEmpty) {
      await sh('settings put global auto_time_zone 0; '
          'cmd time_zone_detector set_auto_detection_enabled false 2>/dev/null');
      var t = await sh('cmd alarm set-timezone ${shq(p.timezone)}');
      if (t.out.isNotEmpty && !t.out.contains('Success')) {
        t = await sh('service call alarm 3 s16 ${shq(p.timezone)}');
      }
      log('Часовой пояс: ${(await prop('persist.sys.timezone'))}');
    }

    const home = 'com.box.launcher/.HomeActivity';
    var h = await sh('cmd package set-home-activity $home');
    if (!h.out.contains('Success')) h = await sh('pm set-home-activity $home');
    log('Домашний экран: ${h.out.isEmpty ? 'ok' : h.out}');

    log('Проверка…');
    await sh('input keyevent KEYCODE_HOME');
    await Future.delayed(const Duration(seconds: 4));
    final focus = await sh('dumpsys window 2>/dev/null | grep -m1 mCurrentFocus');
    log('Экран: ${focus.out}');
    if (!focus.out.contains('com.box.launcher')) {
      return 'Приложения установлены, но HOME ведёт не на BoxLauncher: ${focus.out}';
    }
    await sh('settings put global box_profile ${p.id}');
    return null;
  }
}

String _oneLine(String s) => s.split('\n').where((l) => l.trim().isNotEmpty).join(' / ');

/// Scans the local /24 networks for hosts with ADB port 5555 open.
Future<List<String>> scanNetwork(void Function(String) log) async {
  final prefixes = <String>{};
  for (final ni in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
    for (final a in ni.addresses) {
      if (a.isLoopback) continue;
      final p = a.address.split('.');
      if (p.length == 4 && !a.address.startsWith('169.254')) {
        prefixes.add('${p[0]}.${p[1]}.${p[2]}');
      }
    }
  }
  final found = <String>[];
  for (final pre in prefixes) {
    log('Поиск в сети $pre.0/24…');
    final futures = <Future>[];
    for (var i = 1; i < 255; i++) {
      final ip = '$pre.$i';
      futures.add(Socket.connect(ip, 5555, timeout: const Duration(milliseconds: 800))
          .then((s) {
        s.destroy();
        found.add(ip);
      }).catchError((_) {}));
    }
    await Future.wait(futures);
  }
  found.sort((a, b) => int.parse(a.split('.').last).compareTo(int.parse(b.split('.').last)));
  return found;
}
