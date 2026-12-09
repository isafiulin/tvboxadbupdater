#!/system/bin/sh
# Turns a stock H96 Max M1 (RK3528, Android 13, RZX.V01.20231108.1720) into the box image.
# Run as root from the pushed staging dir:  su 0 sh /data/local/tmp/golden/apply.sh
# Edits system/product/vendor in place (no dm-verity on this build), so the result survives a
# factory reset. Idempotent. Full stock backup: h96maxm1/stock_backup on the Mac.

SRC=/data/local/tmp/golden
IMAGE=h96_max_m1-1

ro_all() { sync; for m in /vendor /product /; do mount -o ro,remount $m 2>/dev/null; done; }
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
[ -f $SRC/preinstall.sh ] && [ -d $SRC/system/preinstall ] || fail "staging dir missing"

make_rw /
make_rw /product
make_rw /vendor

echo "== remove bloat"
for p in com.abupdate.fota_demo_iot com.hcy.hcylauncher com.hkw.simplelauncher com.rockchip.devicetest \
         com.charon.rocketfly com.android.inputmethod.pinyin com.hcy.wallpaper com.android.calculator2 \
         com.rockchip.wfd com.rockchip.mediacenter com.rockchips.mediacenter com.cghs.stresstest \
         com.www.intallapp com.google.android.tts com.google.android.as com.google.android.as.oss \
         com.google.android.apps.restore com.google.android.gms.location.history \
         com.google.android.gms.supervision; do
    am force-stop $p >/dev/null 2>&1
done
for d in \
    /system/app/Abupdate /system/app/HcyLauncher /system/app/SimpleAllApp /system/app/RKHcyDeviceTest \
    /system/app/RocketFly /system/app/PinyinIME /system/app/wallpickerh616 /system/app/ExactCalculator \
    /system/app/WifiDisplay /system/priv-app/DLNA /system/priv-app/MediaCenter \
    /system/priv-app/StressTest /system/priv-app/installApp \
    /product/app/SpeechServicesByGoogle /product/app/GoogleLocationHistory /product/app/TrichromeLibrary \
    /product/priv-app/AndroidSystemIntelligence_Features /product/priv-app/PrivateComputeServices \
    /product/priv-app/GoogleRestore /product/priv-app/FamilyLinkParentalControls; do
    [ -e $d ] && rm -rf $d && echo "  removed $d"
done
# Vendor APK pack installed on first boot: keep only YouTube TV (and our own entries).
for f in /system/preinstall/*; do
    n=$(basename $f)
    [ "$n" = youtube.apk ] || [ -e $SRC/system/preinstall/$n ] && continue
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
put product/app/WebViewGoogle
for a in $SRC/system/preinstall/*; do put system/preinstall/$(basename $a); done

echo "== first-boot script"
# /vendor has ~440K free, less than ext4's reserve for delayed allocation (2%), so every
# write fails with ENOSPC unless the reserve is dropped while we write.
vres=/sys/fs/ext4/$(basename $(readlink -f $(dev_of /vendor)))/reserved_clusters
old=$(cat $vres)
echo 0 > $vres
if ! busybox cmp -s $SRC/preinstall.sh /vendor/bin/preinstall.sh; then
    cat $SRC/preinstall.sh > /vendor/bin/preinstall.sh && sync         && busybox cmp -s $SRC/preinstall.sh /vendor/bin/preinstall.sh || { echo $old > $vres; fail "write /vendor/bin/preinstall.sh"; }
fi
chmod 755 /vendor/bin/preinstall.sh
echo $old > $vres
echo "  /vendor/bin/preinstall.sh ok"

echo "== defaults"
setp() {
    if grep -q "^$1=" /system/build.prop; then sed -i "s|^$1=.*|$1=$2|" /system/build.prop
    else echo "$1=$2" >> /system/build.prop; fi
}
setp ro.product.locale ru-RU
setp persist.sys.timezone Asia/Bishkek
# Network ADB (TvSettings switch; vendor init.rk3528.rc sets port 5555 and restarts adbd
# when it is 1). A default here keeps ADB open after a factory reset, so BoxFlasher can reach the box.
setp persist.internet_adb_enable 1
setp ro.box.golden 1
setp ro.box.image $IMAGE

ro_all
echo "== free: system $(free_kb /)K, product $(free_kb /product)K, vendor $(free_kb /vendor)K"
echo "DONE"
