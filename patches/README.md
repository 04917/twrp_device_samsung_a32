# TWRP source patches for the Samsung Galaxy A32 (a32)

These patches apply to `bootable/recovery` and are kept here because that
project is managed by `repo sync`, which resets it. Apply them after every sync
and before building:

```bash
device/samsung/a32/patches/apply_patches.sh
# or, from another directory:
device/samsung/a32/patches/apply_patches.sh /path/to/twrp12
```

The script is idempotent: patches that are already applied are skipped.

## 0001 - partitionmanager: silence BLKROSET "Unable to unlock" errors

`TWPartitionManager::Unlock_Block_Partitions()` logs
`E:Unable to unlock /dev/block/...: (null)` for every block device that does not
support `BLKROSET` (for example `mmcblk0boot0` on MediaTek, which is read-only by
design). The failure is harmless and the message even had a missing `strerror`
argument, which is where the `(null)` came from. The error line is removed; the
loop keeps working exactly as before.

## 0002 - settings and custom themes persistence

Two problems are fixed:

* **Settings were only written when leaving recovery through TWRP's own
  Reboot/Poweroff menu** (`TWFunc::tw_reboot()` calls `DataManager::Flush()`).
  Any other exit (power button, `adb reboot`, `reboot` typed in the Terminal,
  a crash) silently discarded every change made in that session.
  `DataManager` now marks the settings as dirty when a persisted value changes
  and the GUI main loop saves them with a 5 second debounce
  (`DataManager::FlushIfNeeded()`), so they survive any exit path. The theme
  reload path also flushes before re-reading the settings file, so it no longer
  discards unsaved changes.

* **Custom themes were only searched in the new TWRP 12.1 location**
  (`/data/recovery/theme/ui.zip`). Themes installed the classic way in
  `/sdcard/TWRP/theme/ui.zip` were silently ignored. `TWFunc::Find_Custom_Theme()`
  now checks both locations and is used by the GUI start, the theme reload and
  the GUI resource reload.

Extras included:

* `DataManager::GetSettingsStoragePath()` falls back to `/data/recovery/` when
  `tw_settings_path` was never set, so the settings file can no longer end up
  written relative to the ramdisk root (and lost on reboot).
* `DataManager::SaveValues()` now logs an error when the settings file cannot be
  written instead of always claiming success.

## 0003 - theme: keep the status bar clock out of the camera notch

The Galaxy A32 (SM-A325F) has a centered camera cutout. From the stock
`framework-res` overlay of the device (`config_mainBuiltInDisplayCutout`):

```
M 0,0 H -27.42857142857143 V 30.47619047619048 H 27.42857142857143 V 0 H 0 Z @dp
```

So the notch is 54.9dp wide and 30.5dp tall, i.e. **144 x 80 px** at 420dpi
(x 468..612, y 0..80 on the 1080x2400 panel). The stock status bar is only
72 * 1.25 = 90px tall, so there is no room to put the text below the notch
without making the status bar much taller; instead the clock is moved to
`x = 320` (251..388), between the CPU temperature text and the notch. Only the
centered (default) clock placement is changed; the `TW_CUSTOM_CLOCK_POS`
variants are untouched.

## 0005 - installer console: ANSI colours in `ui_print` lines

The console page (where the zip installer output appears) only supported a colour
per line chosen by TWRP itself. `twrpinstall/twinstall.cpp` now parses ANSI SGR
sequences (`ESC[..m`) in the `ui_print` text, strips them (so `recovery.log`/ORS
stay clean) and prints the line with the requested colour.

* Palette: the `ansi_*` and `ansi_bright_*` variables in
  `gui/theme/portrait_hdpi/ui.xml`; `ConvertStrToColor()` already resolves theme
  variables, so they can be tweaked there.
* Supported: `0` reset, `1`/`22` bold (bright variant), `30-37`, `39`, `90-97`.
  Background codes (`40-47`, `49`, `100-107`) and `38;5;N` / `38;2;r;g;b` are
  ignored: the console colours whole lines.
* One colour per line (the last foreground colour applied to visible text wins;
  trailing resets such as `\x1b[0m` at the end of a line do not clear it).

`twrp.cpp` sets `twrp.console_ansi=1` at boot so update scripts can detect the
feature and stay compatible with TWRP builds that do not have this patch:

```edify
ui_print(concat(ifelse(getprop("twrp.console_ansi") == "1", "\x1b[94m", ""), "text"));
```

On an unpatched TWRP the escapes are never sent and the line is printed as
before; otherwise the `ESC` byte would be drawn as a missing glyph followed by a
literal `[94m`.

## BoardConfig: panel brightness and real screen off

* `TW_MAX_BRIGHTNESS := 486`: the panel reports `max_brightness=486`; with the
  old `306` the settings slider only reached ~63% of the real range.
  `TW_DEFAULT_BRIGHTNESS := 316` keeps the same perceived default (65%).
* `TW_NO_SCREEN_BLANK` removed: with it defined, `blanktimer` skipped
  `gr_fb_blank()` and "screen off" was emulated by writing 0 to the brightness
  file, which this panel clamps to a minimum, so the image stayed visible when
  pressing the power button. Without the flag, `fbdev_blank()` performs
  `ioctl(FBIOBLANK, FB_BLANK_POWERDOWN/UNBLANK)` and the display really turns
  off (same path as `/sys/class/graphics/fb0/blank=4`, verified on the device).
  A touch or another press of the power button restores it.

## 0006 - Android.mk: install `libresetprop.recovery` into the recovery ramdisk

`TW_INCLUDE_LIBRESETPROP := true` links `recovery` dynamically against
`libresetprop.so` (compiled for `arm64` from `external/magisk-prebuilt/resetprop`),
but `bootable/recovery/Android.mk` added `libresetprop` (the system variant) to
`TWRP_REQUIRED_MODULES` instead of `libresetprop.recovery`, and
`prebuilt/Android.mk` never copied `libresetprop.so` into the recovery ramdisk.
As a result, `recovery` failed at boot with `CANNOT LINK EXECUTABLE ...
libresetprop.so not found`.

Switching `TWRP_REQUIRED_MODULES` to `libresetprop.recovery` (and also listing
`libresetprop.recovery` in `device.mk`) installs the natively built `arm64`
`libresetprop.so` directly to `recovery/root/system/lib64/libresetprop.so`.
Do **not** link `libresetprop` statically into `recovery`: static linking puts
Magisk's `__system_property_area__` in the main executable ahead of `libc.so`,
causing `SIGSEGV (SEGV_ACCERR)` after `Update_System_Details()`.

## 0007 - data: disable "Install TWRP App?" prompt by default

Sets `tw_app_prompt` and `tw_app_install_system` defaults to `0` so TWRP does
not show the TWRP App installation prompt on reboot after formatting `/data`.

## 0008 - theme: status bar rounded-corner margins

Adds `status_indent_left` (`52`) and `status_indent_right` (`1028`) in
`gui/theme/portrait_hdpi/ui.xml` and shifts `status_clock_x` to `335` so the
CPU temperature and battery indicators stay clear of the Galaxy A32's rounded
top display corners while maintaining balanced spacing around the camera notch.

## 0009 - theme: keep only English language resources

Patches `gui/libguitwrp_defaults.go` to clean `twres/languages/` and copy only
`gui/theme/common/languages/en.xml` (skipping all other languages and
`extra-languages/`), keeping TWRP English-only and saving ramdisk space.

## 0010 - theme: Material Design 3 Dark theme (`portrait_hdpi`)

Updates `gui/theme/portrait_hdpi/ui.xml`, `splash.xml`, and the `portrait_hdpi`
UI PNG assets to a Material Design 3 Dark tonal theme:

* Tonal surfaces: `surface` (`#111318`), `surfaceContainerLow` (`#191C20`),
  `surfaceContainer` (`#1D2024` for top bar, tabs, navbar),
  `surfaceContainerHigh` (`#282A2F` for buttons/cards),
  `surfaceContainerHighest` (`#33353A`), `outlineVariant` (`#44474E`).
* Accessible M3 accents & foregrounds: `primary` (`#AAC7FF`), `onPrimary`
  (`#0A305F`), `primaryContainer` (`#284777`), `onPrimaryContainer` (`#D6E3FF`),
  `onSurface` (`#E2E2E9`), `onSurfaceVariant` (`#C4C6D0`), `error` (`#FFB4AB`).
* 4x supersampled M3 rounded tiles (`56px` radius), full-pill buttons/chips,
  rounded checkboxes, radios, slider handle, swipe-to-confirm pill with nested
  optical radius, sleek pill linear progress bar + 12-frame indeterminate
  animation, tonal squircle FAB, and recolored WCAG-accessible icons/logos.
