# Firmware scripts

Text part of the `firmware/` folder that BoxFlasher pushes to a box.
The full `firmware/` folder (APKs, extracted native libs, root certificates) is distributed
separately because it is large and contains third-party APKs.

Layout of `firmware/` (built by `stb-base/tools/make_firmware.py`, see `stb-base/MODELS.md`):

```
systems/<device>/match.txt    # getprop values of the stock build this image is for (all must match)
systems/<device>/apply.sh     # run as root on the box: writes the custom system; idempotent
systems/<device>/...          # files apply.sh copies (apps, scripts, certificates)
profiles/<device>.txt         # what to install on a box: package list + tiles (stb-base/devices/*/profile.txt)
apks/catalog.tsv              # every APK build: package, version, minSdk, maxSdk, ABIs, folder
apks/<pkg>/<build>/*.apk      # the builds (one APK, or base + splits)
```

This folder keeps the text parts of `systems/` (a95x_r1, h96_max_m1, x96q) for review.

## Two modes

- **System image** (`systems/<device>/match.txt` matches the box): that folder is pushed,
  `apply.sh` runs as root (`su -c`, or `su 0` on AOSP userdebug su), then factory reset via
  recovery and a check that BoxLauncher is home. Survives later resets; marker `ro.box.golden=1`.
- **Any other box**: BoxFlasher takes the profile whose `match_model` equals `ro.product.model`,
  otherwise `generic`. For each `app=` package it picks the build from `apks/catalog.tsv` that fits
  the box (`ro.build.version.sdk`, `ro.product.cpu.abilist`): newest major version, a build whose
  native ABIs all run on the box, primary ABI. Packages already installed at that version or newer
  are skipped. Install is `adb install -r -g` (`install-multiple` for split APKs); `app?=` packages
  may fail without stopping. Then tiles go into the global setting `box_launcher_tiles`, BoxLauncher
  becomes home, and `box_profile=<device>` marks the box as done. No root, no reset: a factory reset
  removes the apps.

BoxLauncher tiles take a fallback list: `YouTube|com.google.android.youtube.tv,org.smarttube.stable|#D32F2F`
shows native YouTube for TV where it is installed and enabled, and SmartTube otherwise.
