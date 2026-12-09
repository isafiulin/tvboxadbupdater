#!/system/bin/sh
# Turns a stock X96Q (Allwinner H313, Android 10, X96Q_20230722-1158) into the box image.
# Run as root from the pushed staging dir:  su 0 sh /data/local/tmp/golden/apply.sh
# Edits / (system-as-root) and /product in place: dynamic partitions are plain dm-linear, no
# verity, so the result survives a factory reset. /vendor is not touched. Idempotent.
# Full stock backup: x96q/stock_backup on the Mac. Removal list: devices/x96q/stock/remove_plan.txt.

SRC=/data/local/tmp/golden
IMAGE=x96q-1

ro_all() { sync; for m in /product /; do mount -o ro,remount $m 2>/dev/null; done; }
fail() { echo "FAIL: $*"; ro_all; exit 1; }
dev_of() { grep " $1 ext4 " /proc/mounts | head -1 | cut -d' ' -f1; }
make_rw() {
    d=$(dev_of $1); [ -n "$d" ] || fail "no mount $1"
    blockdev --setrw $d && mount -o rw,remount $1 || fail "remount rw $1"
}
free_kb() { df -k $1 | tail -1 | busybox awk '{print $4}'; }

[ "$(id -u)" = "0" ] || fail "not root"
while read -r l; do
    case "$l" in ''|'#'*) continue ;; esac
    k=${l%%=*}; v=${l#*=}
    [ "$(getprop $k)" = "$v" ] || fail "unexpected $k: $(getprop $k)"
done < $SRC/match.txt
[ -f $SRC/preinstall.sh ] && [ -d $SRC/system/preinstall ] && [ -d $SRC/system/app/BoxLauncher ] \
    || fail "staging dir missing"

make_rw /
make_rw /product

echo "== remove bloat"
for p in com.abupdate.fota_demo_iot com.softwinner.update com.droidlogic.xlauncher \
         com.softwinner.provision com.softwinner.dragonbox com.softwinner.agingdragonbox \
         com.android.app.cus.aging com.example.a com.yxt.memoryclean com.android.chrome \
         com.softwinner.miracastReceiver com.softwinner.TvdVideo com.android.gallery3d \
         com.android.music com.android.camera2 com.android.tv com.softwinner.TvdFileManager \
         com.softwinner.awlogsettings com.google.android.googlequicksearchbox \
         com.google.android.keep com.google.android.tts com.google.android.apps.restore \
         com.google.android.feedback org.xbmc.kodi com.netflix.mediaclient com.netflix.ninja \
         com.amazon.avod.thirdpartyclient com.overseas.store.appstore; do
    am force-stop $p >/dev/null 2>&1
done
for d in \
    /system/app/Abupdate /system/app/Update /system/app/LauncherH313 /product/priv-app/AwTvProvision \
    /system/app/DragonBox /system/app/DragonAgingTV /system/app/Aging /system/app/ProductTest \
    /system/app/MemoryClean /system/app/Chrome \
    /system/app/MiracastReceiver /system/app/TvdVideo /system/app/GalleryTV /product/app/Gallery2 \
    /system/app/Music /product/app/Camera2 /system/priv-app/LiveTv /system/priv-app/TvdFileManager \
    /product/app/AwlogSettings /system/app/EasterEgg /system/app/Traceur /system/app/PrintSpooler \
    /system/app/BuiltInPrintService /system/app/PrintRecommendationService /system/app/NfcNci \
    /system/priv-app/GoogleFeedback \
    /system/app/Velvet /system/app/PrebuiltKeep /system/app/GoogleTTS /system/priv-app/GoogleRestore \
    /product/app/webview; do
    [ -e $d ] && rm -rf $d && echo "  removed $d"
done
# Vendor APK pack installed on first boot (Netflix, Prime, store, Kodi, old AirScreen):
# keep only our own entries.
for f in /system/preinstall/*; do
    [ -e "$f" ] || continue
    [ -e $SRC/system/preinstall/$(basename $f) ] && continue
    rm -rf $f && echo "  removed $f"
done
sync

echo "== install"
# Copies $SRC/<rel> to /<rel> unless it is already identical.
put() {
    rel=$1; dst=/$rel; src=$SRC/$rel
    if [ -e $dst ] && [ -z "$(busybox diff -r $src $dst 2>&1)" ]; then echo "  unchanged $rel"; return; fi
    rm -rf $dst; sync
    mp=/; case $rel in product/*) mp=/product ;; esac
    need=$(busybox du -sk $src | busybox awk '{print $1}')
    have=$(free_kb $mp)
    [ "$have" -gt "$((need + 1024))" ] || fail "no space for $rel: need ${need}K, free ${have}K"
    cp -r $src $dst || fail "copy $rel"
    chown -R 0:0 $dst
    busybox find $dst -type d -exec chmod 755 {} \;
    busybox find $dst -type f -exec chmod 644 {} \;
    restorecon -R $dst
    echo "  installed $rel"
}
put system/app/BoxLauncher
put system/app/WebViewGoogle
for a in $SRC/system/preinstall/*; do put system/preinstall/$(basename $a); done

echo "== first-boot script"
# Overwrite in place: keeps owner root:shell, mode 755 and label shell_exec of the vendor file.
if ! busybox cmp -s $SRC/preinstall.sh /system/bin/preinstall; then
    cat $SRC/preinstall.sh > /system/bin/preinstall && sync \
        && busybox cmp -s $SRC/preinstall.sh /system/bin/preinstall || fail "write /system/bin/preinstall"
fi
chown 0:2000 /system/bin/preinstall
chmod 755 /system/bin/preinstall
chcon u:object_r:shell_exec:s0 /system/bin/preinstall
echo "  /system/bin/preinstall ok"

echo "== defaults"
setp() {
    if grep -q "^$1=" /system/build.prop; then sed -i "s|^$1=.*|$1=$2|" /system/build.prop
    else echo "$1=$2" >> /system/build.prop; fi
}
setp ro.product.locale ru-RU
# Language: stock prop.default has the legacy persist.sys.language=en, which Android 10 reads
# before ro.product.locale, so a fresh box came up in English. Drop it and set the locale
# itself (a choice made later in Settings is a persistent property and still wins).
# ro.hdmi.set_menu_language=1 would let an HDMI-CEC TV switch the box to the TV's language.
PD=/system/etc/prop.default
sed -i -e '/^persist\.sys\.language=/d' -e '/^persist\.sys\.country=/d' \
    -e 's|^ro\.hdmi\.set_menu_language=.*|ro.hdmi.set_menu_language=0|' $PD
chown 0:0 $PD; chmod 600 $PD; restorecon $PD
setp persist.sys.locale ru-RU
setp persist.sys.timezone Asia/Bishkek
# Network ADB: /vendor/build.prop already has service.adb.tcp.port=5555, so adbd listens on
# 5555 after a factory reset too; nothing to add.
setp ro.box.golden 1
setp ro.box.image $IMAGE
chown 0:0 /system/build.prop
chmod 600 /system/build.prop
restorecon /system/build.prop

ro_all
echo "== free: system $(free_kb /)K, product $(free_kb /product)K"
echo "DONE"
