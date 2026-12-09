import 'package:box_flasher/flasher.dart';
import 'package:box_flasher/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('stock fingerprint is set', () {
    expect(stockFingerprint, contains('A95X_R1_RTL'));
  });

  testWidgets('hardware card shows every row', (t) async {
    final hw = Hardware.parse('[ro.product.model]: [X96Q]\n[ro.build.version.release]: [10]\n',
        '@mem\nMemTotal:        2024368 kB\n@blk\n/sys/block/mmcblk0 30777344 MMC\n@end\n');
    await t.pumpWidget(MaterialApp(home: Scaffold(body: HardwareCard(hw))));
    expect(find.text('ОЗУ'), findsOneWidget);
    expect(find.text('2 ГБ (видно системе 1,93 ГБ)'), findsOneWidget);
    expect(find.text('16 ГБ eMMC (15,76 ГБ)'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
