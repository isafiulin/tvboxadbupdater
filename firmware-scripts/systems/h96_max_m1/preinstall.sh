#!/system/bin/sh
# Box image first-boot setup. Replaces the vendor /vendor/bin/preinstall.sh, which init starts
# as root on every sys.boot_completed=1 (service preinstall in init.rk3528.rc).
# Apps in /system/preinstall are installed into /data once per factory reset, so they stay
# normal updatable apps and come back after every reset.

MARK=/data/local/symbol_thirdpart_apks_installed
PKGS=/system/preinstall

setprop persist.sys.poweroff 0
svc bluetooth enable

if [ ! -e $MARK ]; then
    settings put global adb_enabled 1
    setprop persist.internet_adb_enable 1
    wm density 240
    settings put secure user_setup_complete 1
    settings put secure tv_user_setup_complete 1
    settings put global device_provisioned 1
    settings put global wifi_scan_always_enabled 1
    settings put secure show_ime_with_hard_keyboard 1
    settings put global package_verifier_enable 0
    settings put global package_verifier_user_consent -1
    settings put global upload_apk_enable 0
    settings put secure assist_structure_enabled 0
    settings put secure accessibility_shortcut_enabled 0
    settings put secure assist_screenshot_enabled 0
    settings put global auto_time 1
    settings put global window_animation_scale 0.5
    settings put global transition_animation_scale 0.5
    settings put global animator_duration_scale 0.5

    sleep 5
    # One file = one app; a folder = one app split into several APKs.
    for a in $PKGS/*; do
        if [ -d "$a" ]; then
            pm install -r -g "$a"/*.apk
        else
            case "$a" in *.apk) pm install -r -g "$a" ;; esac
        fi
    done

    cmd package set-home-activity com.box.launcher/.HomeActivity
    settings put global box_profile h96_max_m1
    setprop persist.sys.installfinish 1
    touch $MARK
    log -t box_preinstall "apps installed"
    am start -a android.intent.action.MAIN -c android.intent.category.HOME >/dev/null 2>&1
fi

am broadcast -a com.android.PreInstall -e apk_install true
