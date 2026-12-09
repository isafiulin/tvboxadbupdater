/// Real hardware of a box, read over ADB without root (two shell calls).
///
/// Chinese boxes often show fake RAM/storage in Settings; these values come from the kernel
/// (/proc/meminfo, /sys/block) and are what the box really has.
library;

/// Shell script that dumps raw sections; parsed by [Hardware.parse]. Uses only commands that
/// exist on Android 6 toolbox as well as on newer toybox.
const hardwareScript = r'''
echo @mem; grep MemTotal /proc/meminfo
echo @cpu; grep -i -E "^(Hardware|model name|processor)" /proc/cpuinfo
echo @freq; cat /sys/devices/system/cpu/cpu*/cpufreq/cpuinfo_max_freq 2>/dev/null
echo @blk; for b in /sys/block/mmcblk[0-9] /sys/block/sd[a-z]; do [ -e $b/size ] && echo "$b $(cat $b/size) $(cat $b/device/type 2>/dev/null)"; done
echo @df; df /data
echo @wm; wm size 2>/dev/null
echo @net; for i in eth0 wlan0; do [ -e /sys/class/net/$i ] && echo "$i $(cat /sys/class/net/$i/address) $(cat /sys/class/net/$i/operstate)"; done
echo @gpu; dumpsys SurfaceFlinger 2>/dev/null | grep GLES
echo @end
''';

class NetIf {
  final String name, mac;
  final bool up;
  NetIf(this.name, this.mac, this.up);
}

class Hardware {
  String model = '', brand = '', soc = '', abi = '', android = '', build = '', serial = '';
  int sdk = 0, cores = 0, maxMhz = 0;
  int ramKb = 0;
  int flashBytes = 0;
  String flashType = '';
  int dataTotalKb = 0, dataFreeKb = 0;
  String screen = '', gpu = '';
  final List<NetIf> net = [];

  /// [getprop]: full `getprop` output; [raw]: output of [hardwareScript].
  static Hardware parse(String getprop, String raw) {
    final h = Hardware();
    final props = <String, String>{};
    for (final m in RegExp(r'^\[([^\]]+)\]: \[(.*)\]\s*$', multiLine: true).allMatches(getprop)) {
      props[m.group(1)!] = m.group(2)!;
    }
    String p(String k) => props[k] ?? '';
    h.model = p('ro.product.model');
    h.brand = p('ro.product.manufacturer');
    h.android = p('ro.build.version.release');
    h.sdk = int.tryParse(p('ro.build.version.sdk')) ?? 0;
    h.build = p('ro.build.display.id');
    h.serial = p('ro.serialno').isNotEmpty ? p('ro.serialno') : p('ro.boot.serialno');
    h.abi = p('ro.product.cpu.abilist').isNotEmpty ? p('ro.product.cpu.abilist') : p('ro.product.cpu.abi');

    final sec = <String, List<String>>{};
    String? cur;
    for (final l in raw.replaceAll('\r', '').split('\n')) {
      if (l.startsWith('@')) {
        cur = l.substring(1).trim();
        sec[cur] = [];
      } else if (cur != null && l.trim().isNotEmpty) {
        sec[cur]!.add(l.trim());
      }
    }

    for (final l in sec['mem'] ?? const <String>[]) {
      final m = RegExp(r'MemTotal:\s+(\d+)').firstMatch(l);
      if (m != null) h.ramKb = int.parse(m.group(1)!);
    }

    var cpuHw = '';
    for (final l in sec['cpu'] ?? const <String>[]) {
      final kv = l.split(':');
      if (kv.length < 2) continue;
      final k = kv[0].trim().toLowerCase();
      if (k == 'processor' && int.tryParse(kv[1].trim()) != null) h.cores++;
      if (k == 'hardware') cpuHw = kv.sublist(1).join(':').trim();
    }
    for (final l in sec['freq'] ?? const <String>[]) {
      final f = int.tryParse(l) ?? 0;
      if (f ~/ 1000 > h.maxMhz) h.maxMhz = f ~/ 1000;
    }
    h.soc = socName(p('ro.soc.manufacturer'), p('ro.soc.model'), p('ro.hardware'),
        p('ro.board.platform'), cpuHw);

    for (final l in sec['blk'] ?? const <String>[]) {
      final f = l.split(RegExp(r'\s+'));
      if (f.length < 2) continue;
      final bytes = (int.tryParse(f[1]) ?? 0) * 512;
      if (bytes > h.flashBytes) {
        h.flashBytes = bytes;
        h.flashType = f.length > 2 && f[2] == 'MMC' ? 'eMMC' : (f[0].contains('/sd') ? 'UFS/SATA' : '');
      }
    }

    final df = sec['df'] ?? const <String>[];
    if (df.length >= 2) {
      final head = df.first.toLowerCase();
      final f = df.last.split(RegExp(r'\s+'));
      if (head.contains('1k-blocks') && f.length >= 4) {
        // toybox: Filesystem 1K-blocks Used Available Use% Mounted on
        h.dataTotalKb = int.tryParse(f[1]) ?? 0;
        h.dataFreeKb = int.tryParse(f[3]) ?? 0;
      } else if (f.length >= 4) {
        // Android 6 toolbox: Filesystem Size Used Free Blksize
        h.dataTotalKb = _humanKb(f[1]);
        h.dataFreeKb = _humanKb(f[3]);
      }
    }

    for (final l in sec['wm'] ?? const <String>[]) {
      final m = RegExp(r'(Physical|Override) size:\s*(\d+x\d+)').firstMatch(l);
      if (m != null && (h.screen.isEmpty || m.group(1) == 'Override')) h.screen = m.group(2)!;
    }
    for (final l in sec['net'] ?? const <String>[]) {
      final f = l.split(RegExp(r'\s+'));
      if (f.length >= 2) h.net.add(NetIf(f[0], f[1], f.length > 2 && f[2] == 'up'));
    }
    final g = (sec['gpu'] ?? const <String>[]).firstOrNull;
    if (g != null) {
      // GLES: ARM, Mali-G31, OpenGL ES 3.2 v1.r20p0-...
      final parts = g.replaceFirst(RegExp(r'^GLES:\s*'), '').split(',').map((s) => s.trim()).toList();
      h.gpu = parts.length >= 3
          ? '${parts[1]}, ${RegExp(r'OpenGL ES [\d.]+').firstMatch(parts[2])?.group(0) ?? parts[2]}'
          : parts.join(', ');
    }
    return h;
  }

  static int _humanKb(String s) {
    final m = RegExp(r'^([\d.]+)([KMGT]?)$', caseSensitive: false).firstMatch(s);
    if (m == null) return 0;
    final v = double.parse(m.group(1)!);
    final mul = switch (m.group(2)!.toUpperCase()) {
      'T' => 1024 * 1024 * 1024,
      'G' => 1024 * 1024,
      'M' => 1024,
      'K' => 1,
      _ => 1 / 1024,
    };
    return (v * mul).round();
  }

  /// Human SoC name from the usual props; raw ids are kept in brackets.
  static String socName(String socMan, String socModel, String hw, String platform, String cpuHw) {
    if (socModel.isNotEmpty) {
      return [socMan, socModel].where((s) => s.isNotEmpty).join(' ');
    }
    const known = {
      'sun50iw9p1': 'Allwinner H313/H616',
      'sun50iw10p1': 'Allwinner A133',
      'sun50iw6p1': 'Allwinner H6',
      'rk3528': 'Rockchip RK3528',
      'rk3566': 'Rockchip RK3566',
      'rk3568': 'Rockchip RK3568',
      'rk3318': 'Rockchip RK3318',
      'rk3328': 'Rockchip RK3328',
      'rk322x': 'Rockchip RK3229',
      'rk3229': 'Rockchip RK3229',
      'rk3288': 'Rockchip RK3288',
      'rk3399': 'Rockchip RK3399',
    };
    for (final id in [hw, platform]) {
      final k = id.toLowerCase();
      if (known.containsKey(k)) return '${known[k]} ($id)';
    }
    final ids = {hw, platform, cpuHw}.where((s) => s.isNotEmpty).join(', ');
    final l = ids.toLowerCase();
    if (l.contains('amlogic') || l.contains('meson') || platform.startsWith('s9')) {
      return 'Amlogic ($ids)';
    }
    return ids;
  }

  /// Nominal size the box is sold as: real RAM is a bit less than 1/2/4 GB (kernel reserve),
  /// eMMC is counted in 10^9 bytes.
  static double nominal(double gb, List<double> steps) =>
      steps.firstWhere((s) => gb <= s * 1.02, orElse: () => gb);

  double get ramGb => ramKb / 1024 / 1024;
  double get ramNominal => nominal(ramGb, const [0.5, 1, 1.5, 2, 3, 4, 6, 8, 12, 16]);
  double get flashGb => flashBytes / 1e9;
  double get flashNominal => nominal(flashGb, const [4, 8, 16, 32, 64, 128, 256, 512]);

  static String gb(double v) {
    final s = v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(v < 10 ? 1 : 0);
    return '${s.replaceAll('.', ',')} ГБ';
  }

  static String gb2(double v) => '${v.toStringAsFixed(2).replaceAll('.', ',')} ГБ';

  /// One line for the box list, e.g. "2 ГБ / 16 ГБ · Allwinner H313/H616 · Android 10".
  String get short => [
        if (ramKb > 0) '${gb(ramNominal)} / ${flashBytes > 0 ? gb(flashNominal) : '?'}',
        if (soc.isNotEmpty) soc.replaceAll(RegExp(r'\s*\(.*\)$'), ''),
        if (android.isNotEmpty) 'Android $android',
      ].join(' · ');

  /// Label/value rows for the details panel.
  List<(String, String)> get rows => [
        // Manufacturer is skipped: cheap boxes report a fake one (X96Q says "Google").
        ('Модель', model),
        (
          'Процессор',
          [
            soc,
            if (cores > 0) '$cores ${_cores(cores)}',
            if (maxMhz > 0) 'до ${(maxMhz / 1000).toStringAsFixed(2).replaceAll('.', ',')} ГГц',
          ].where((s) => s.isNotEmpty).join(', ')
        ),
        if (gpu.isNotEmpty) ('Графика', gpu),
        if (abi.isNotEmpty) ('ABI', abi),
        if (ramKb > 0) ('ОЗУ', '${gb(ramNominal)} (видно системе ${gb2(ramGb)})'),
        if (flashBytes > 0)
          ('Память', '${gb(flashNominal)}${flashType.isEmpty ? '' : ' $flashType'} (${gb2(flashGb)})'),
        if (dataTotalKb > 0)
          ('Свободно /data', '${gb2(dataFreeKb / 1024 / 1024)} из ${gb2(dataTotalKb / 1024 / 1024)}'),
        if (android.isNotEmpty) ('Android', '$android (SDK $sdk)'),
        if (build.isNotEmpty) ('Сборка', build),
        if (screen.isNotEmpty) ('Экран', screen),
        for (final n in net)
          (n.name == 'eth0' ? 'Ethernet' : n.name == 'wlan0' ? 'Wi-Fi' : n.name,
              '${n.mac}${n.up ? ' · подключён' : ''}'),
        if (serial.isNotEmpty) ('Серийный №', serial),
      ];

  static String _cores(int n) {
    if (n % 10 == 1 && n % 100 != 11) return 'ядро';
    if (n % 10 >= 2 && n % 10 <= 4 && (n % 100 < 12 || n % 100 > 14)) return 'ядра';
    return 'ядер';
  }
}
