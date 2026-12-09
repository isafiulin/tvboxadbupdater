import 'dart:convert';
import 'dart:io';

/// One installable build from `firmware/apks/catalog.tsv` (written by stb-base/tools/apklib.py).
class ApkEntry {
  final String pkg;
  final int code;
  final String name;
  final int minSdk;
  final int maxSdk;
  final List<String> abis; // ['any'] when the APK has no native code
  final String path; // folder inside firmware/apks
  ApkEntry(this.pkg, this.code, this.name, this.minSdk, this.maxSdk, this.abis, this.path);

  bool get anyAbi => abis.length == 1 && abis.first == 'any';

  List<int> get nums {
    final n = RegExp(r'\d+').allMatches(name).map((m) => int.parse(m.group(0)!)).toList();
    return n.isEmpty ? [0] : n;
  }
}

int _cmpList(List<int> a, List<int> b) {
  for (var i = 0; i < a.length && i < b.length; i++) {
    if (a[i] != b[i]) return a[i].compareTo(b[i]);
  }
  return a.length.compareTo(b.length);
}

/// All builds of all apps, for every Android version and ABI.
class Catalog {
  final List<ApkEntry> entries;
  Catalog(this.entries);

  static Catalog load(String firmware) {
    final f = File('$firmware${Platform.pathSeparator}apks${Platform.pathSeparator}catalog.tsv');
    if (!f.existsSync()) return Catalog([]);
    final out = <ApkEntry>[];
    for (final line in const LineSplitter().convert(f.readAsStringSync())) {
      if (line.startsWith('#') || line.trim().isEmpty) continue;
      final p = line.split('\t');
      if (p.length < 8) continue;
      out.add(ApkEntry(p[0], int.tryParse(p[1]) ?? 0, p[2], int.tryParse(p[3]) ?? 1,
          int.tryParse(p[4]) ?? 999, p[5].split(','), p[7]));
    }
    return Catalog(out);
  }

  /// Same rule as apklib.py `pick`: builds that fit the SDK and run on one of the box's ABIs,
  /// ranked by major version, then "every native ABI runs on the box" (a 32-bit box takes a
  /// v7a-only build over an arm64+v7a one of the same major), full version, versionCode,
  /// built for the primary ABI, fewer ABIs.
  ApkEntry? pick(String pkg, int sdk, List<String> boxAbis) {
    ApkEntry? best;
    List<Object>? bestRank;
    for (final e in entries) {
      if (e.pkg != pkg || sdk < e.minSdk || sdk > e.maxSdk) continue;
      if (!e.anyAbi && !e.abis.any(boxAbis.contains)) continue;
      final fits = e.anyAbi || e.abis.every(boxAbis.contains);
      final primary = e.anyAbi || (boxAbis.isNotEmpty && e.abis.contains(boxAbis.first));
      final rank = <Object>[e.nums.first, fits, e.nums, e.code, primary, -e.abis.length];
      if (best == null || _cmpRank(rank, bestRank!) > 0) {
        best = e;
        bestRank = rank;
      }
    }
    return best;
  }

  static int _cmpRank(List<Object> a, List<Object> b) {
    for (var i = 0; i < a.length; i++) {
      final x = a[i], y = b[i];
      final int c;
      if (x is bool) {
        c = (x ? 1 : 0).compareTo((y as bool) ? 1 : 0);
      } else if (x is List<int>) {
        c = _cmpList(x, y as List<int>);
      } else {
        c = (x as int).compareTo(y as int);
      }
      if (c != 0) return c;
    }
    return 0;
  }
}

/// What to put on a box: `firmware/profiles/<id>.txt`.
///
///   name=X96Q                  shown in the log
///   match_model=X96Q           optional: only for boxes with this ro.product.model
///   min_sdk=23                 optional ro.build.version.sdk range, inclusive
///   max_sdk=99
///   app=com.box.launcher       package to install; the build comes from apks/catalog.tsv
///   app?=com.google.android.webview   optional: a failed install is logged, not fatal
///   tile=YouTube|pkg1,pkg2|#D32F2F    BoxLauncher tiles (global setting box_launcher_tiles)
///   webview=com.google.android.webview   select this WebView implementation afterwards
///   timezone=Asia/Bishkek      set the time zone (and turn off automatic time zone)
class Profile {
  final String id;
  String name = '';
  String matchModel = '';
  int minSdk = 0;
  int maxSdk = 999;
  final List<String> apps = [];
  final Set<String> optional = {};
  final List<String> tiles = [];
  String webview = '';
  String timezone = '';
  Profile(this.id);

  static Profile parse(String id, String text) {
    final p = Profile(id);
    for (var line in const LineSplitter().convert(text)) {
      line = line.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final i = line.indexOf('=');
      if (i < 0) continue;
      final k = line.substring(0, i).trim();
      final v = line.substring(i + 1).trim();
      switch (k) {
        case 'name':
          p.name = v;
        case 'match_model':
          p.matchModel = v;
        case 'min_sdk':
          p.minSdk = int.tryParse(v) ?? p.minSdk;
        case 'max_sdk':
          p.maxSdk = int.tryParse(v) ?? p.maxSdk;
        case 'app':
          p.apps.add(v);
        case 'app?':
          p.apps.add(v);
          p.optional.add(v);
        case 'tile':
          p.tiles.add(v);
        case 'webview':
          p.webview = v;
        case 'timezone':
          p.timezone = v;
      }
    }
    if (p.name.isEmpty) p.name = id;
    return p;
  }

  static List<Profile> load(String firmware) {
    final dir = Directory('$firmware${Platform.pathSeparator}profiles');
    if (!dir.existsSync()) return [];
    final out = <Profile>[];
    for (final f in dir.listSync().whereType<File>()) {
      final name = f.uri.pathSegments.last;
      if (!name.endsWith('.txt')) continue;
      out.add(parse(name.substring(0, name.length - 4), f.readAsStringSync()));
    }
    out.sort((a, b) => a.id.compareTo(b.id));
    return out;
  }

  /// A profile made for this model wins; otherwise a generic one (no match_model).
  /// Among several, the one with the highest min_sdk.
  static Profile? pick(String firmware, String model, int sdk) {
    Profile? best;
    int score(Profile p) => (p.matchModel.isNotEmpty ? 1000 : 0) + p.minSdk;
    for (final p in load(firmware)) {
      if (sdk < p.minSdk || sdk > p.maxSdk) continue;
      if (p.matchModel.isNotEmpty && p.matchModel != model) continue;
      if (best == null || score(p) > score(best)) best = p;
    }
    return best;
  }
}
