import 'package:box_flasher/hardware.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('X96Q (Android 10, toybox df)', () {
    const gp = '''[ro.product.model]: [X96Q]
[ro.product.manufacturer]: [Google]
[ro.build.version.release]: [10]
[ro.build.version.sdk]: [29]
[ro.build.display.id]: [X96Q_20230722-1158]
[ro.product.cpu.abilist]: [armeabi-v7a,armeabi]
[ro.hardware]: [sun50iw9p1]
[ro.board.platform]: [cupid]
[ro.serialno]: [1c00107174424882011]
''';
    const raw = '''@mem
MemTotal:        2024368 kB
@cpu
processor	: 0
model name	: ARMv8 Processor rev 4 (v8l)
processor	: 1
processor	: 2
processor	: 3
model name	: ARMv8 Processor rev 4 (v8l)
@freq
1344000
1344000
1344000
1344000
@blk
/sys/block/mmcblk0 30777344 MMC
@df
Filesystem            1K-blocks   Used Available Use% Mounted on
/dev/block/mmcblk0p17  12335084 779020  11556064   7% /data
@wm
Physical size: 1280x720
@net
eth0 90:0e:b3:88:7a:b5 down
wlan0 3c:ea:d1:64:d0:27 up
@gpu
GLES: ARM, Mali-G31, OpenGL ES 3.2 v1.r20p0-01rel0.728e2cb4202f34e012aadc8904c51392
@end
''';
    final h = Hardware.parse(gp, raw);
    expect(h.ramNominal, 2);
    expect(h.flashNominal, 16);
    expect(h.flashType, 'eMMC');
    expect(h.cores, 4);
    expect(h.maxMhz, 1344);
    expect(h.soc, 'Allwinner H313/H616 (sun50iw9p1)');
    expect(h.gpu, 'Mali-G31, OpenGL ES 3.2');
    expect(h.dataFreeKb, 11556064);
    expect(h.screen, '1280x720');
    expect(h.net.where((n) => n.up).single.name, 'wlan0');
    expect(h.short, '2 ГБ / 16 ГБ · Allwinner H313/H616 · Android 10');
    final rows = Map.fromEntries(h.rows.map((r) => MapEntry(r.$1, r.$2)));
    expect(rows['ОЗУ'], '2 ГБ (видно системе 1,93 ГБ)');
    expect(rows['Память'], '16 ГБ eMMC (15,76 ГБ)');
    expect(rows['Процессор'], 'Allwinner H313/H616 (sun50iw9p1), 4 ядра, до 1,34 ГГц');
    expect(rows['Wi-Fi'], '3c:ea:d1:64:d0:27 · подключён');
  });

  test('Android 6 toolbox df and missing sections', () {
    const gp = '[ro.product.model]: [A95X_R1]\n[ro.build.version.release]: [6.0.1]\n'
        '[ro.build.version.sdk]: [23]\n[ro.board.platform]: [rk322x]\n';
    const raw = '''@mem
MemTotal:         999424 kB
@df
Filesystem               Size     Used     Free   Blksize
/data                    5.2G     1.1G     4.1G   4096
@end
''';
    final h = Hardware.parse(gp, raw);
    expect(h.ramNominal, 1);
    expect(h.soc, 'Rockchip RK3229 (rk322x)');
    expect(h.dataFreeKb, (4.1 * 1024 * 1024).round());
    expect(h.flashBytes, 0);
    expect(h.short, '1 ГБ / ? · Rockchip RK3229 · Android 6.0.1');
  });
}
