# Plasma Mobile on Vanilla Alpine

The [system image](installation.md#step-5--first-boot) includes Plasma Mobile
6.8 and Plasma Keyboard. OpenRC starts SDDM, which logs the provisioned owner
into the Wayland session automatically on boot. The legacy postmarketOS
session scripts and `dc1-session` instructions do not apply to this image.

## Login and unlocking

The [screen lock defaults](../aports/dc1-desktop/kscreenlockerrc) enable
locking after five idle minutes and on resume. Your settings in
`~/.config/kscreenlockerrc` take precedence. Automatic suspend is a
[separate opt-in](hw/suspend.md).

If the lock screen asks for a **PIN**, enter the **Linux account password**
you chose during installation. Tap the keyboard icon to switch from the
number pad to the full keyboard.

If boot stops at the greeter, check that `User=` in
`/etc/sddm.conf.d/10-dc1.conf` matches the provisioned account and
that the file sets `Session=plasma-mobile`. See [autologin on upgrades](installation.md#staying-current).

## Device and installer changes

- `dc1-desktop` ships `/etc/xdg/plasmakeyboardrc` with
  `panelFillScreenWidth=false`, which selects the floating keyboard: a card
  at most 3.4 times as wide as it is tall and always narrower than the
  screen. Drag the strip along its top to move it, drag the diagonal grip at
  its top right to resize it, and double-tap the strip to put it back at the
  bottom; position and size are kept per user in `~/.config/plasmakeyboardrc`
  (`floatingPanelX`, `floatingPanelY`, `floatingPanelScale`). `/etc/xdg/kwinrc`
  sets `[Windows] OverlayVirtualKeyboardOnWindows=true`, so the keyboard
  floats over the focused window instead of shrinking it. To get the
  full-width panel back, set `panelFillScreenWidth=true` in
  `~/.config/plasmakeyboardrc` or in the keyboard KCM.
- `/etc/profile.d/dc1-autostart.sh` puts `/usr/share/dc1/xdg-config` first
  in `XDG_CONFIG_DIRS`. That directory holds only autostart overrides:
  `Hidden=true` for the Evolution alarm notifier (it starts six
  evolution-data-server and GNOME Online Accounts daemons, about 230 MB, while
  plasmashell loads) and the X11-only `xembedsniproxy` and
  `gmenudbusmenuproxy`, and `org.kde.plasmashell.desktop`, which differs from
  plasma-workspace's only in `Exec=/usr/libexec/dc1/plasmashell-boost` (see
  the start-up boost below; keep its other keys in sync with upstream). A
  user entry in `~/.config/autostart` still wins.
  Plasma's autostart loader keeps the first file of each name, and upstream
  `startplasmamobile` prepends `/etc/xdg`, which would shadow these overrides;
  our `plasma-mobile` patch `0003` keeps the inherited order instead.
- bluedevil depends on `obexd`, which Alpine satisfies with
  `obexd-enhanced`: it links the Evolution address book, and its `pbap`
  and `irmc` plugins open it at start-up, D-Bus-activating
  `evolution-source-registry`, `evolution-addressbook-factory`, `goa-daemon`
  and `goa-identity-service` (about 100 MB RSS and 1 s of CPU on 2026-12-10;
  nothing else here asks for them). `dc1-desktop` shadows the session
  activation file with
  `/usr/share/dc1/xdg-data/dbus-1/services/org.bluez.obex.service`, which
  starts `obexd --noplugin=pbap,irmc`. The session bus reads service files
  through `XDG_DATA_DIRS` and keeps the first file for a name, so this relies
  on `dc1-vellum.sh` having prepended that directory before the bus starts.
  Bluetooth file send and receive (OPP), FTP and MAP are unaffected; the
  tablet no longer offers its contacts over Bluetooth phonebook access.
  Check with `tr '\0' ' ' </proc/$(pgrep -x obexd)/cmdline`.
- `/etc/xdg/kded5rc` (kded6 still reads that name) stops four kded modules
  from autoloading: `oom_notifier` (watches systemd units), `baloosearchmodule`
  (baloo's indexer is not installed), `smbwatcher` and `remotenotifier`. That
  saves about 30 ms of kded start-up and 0.5 MB; a per-module choice in
  **Settings → Background Services** (`~/.config/kded5rc`) still wins.
- New images put the user `dbus` service in the OpenRC user `boot` runlevel
  and no longer enable the `xdg-desktop-portal` user service. `openrc-user`
  exports only the boot runlevel's `DBUS_SESSION_BUS_ADDRESS` into PAM, so
  SDDM's session then reuses `/run/user/$UID/bus` and
  `plasma-dbus-run-session-if-needed` does not start a second session bus with
  its own portals, and PipeWire and Plasma share one bus. On installed
  systems, upgrading `dc1-desktop` (`/usr/libexec/dc1-session-bus-migrate`)
  makes the same change once per home with uid 1000-59999, and in
  `/etc/skel`. It changes a home only if `dbus` is still linked to
  `/etc/user/init.d/dbus` in the user `default` runlevel and is absent from
  `boot`. It moves that link to `boot` and removes an `xdg-desktop-portal` link
  to `/etc/user/init.d`. The changes run with the owner's uid and gid. Homes in
  any other layout are left alone. A marker in `/var/lib/dc1/session-bus/<uid>`
  keeps a later choice. `openrc-user` exports the environment only when it
  starts, so the change applies after the next reboot. The bus is then up
  before login continues, and PipeWire and WirePlumber (`need`/`use dbus`)
  still start in `default`. To undo, run as the desktop user:

  ```sh
  rc-update --user del dbus boot
  rc-update --user add dbus default
  rc-update --user add xdg-desktop-portal default
  ```

  After a reboot, `pgrep -a dbus-daemon` should show the system bus, one
  `--session` bus on `/run/user/$UID/bus` and the at-spi bus, and
  `DBUS_SESSION_BUS_ADDRESS` in plasmashell's environment should be
  `unix:path=/run/user/$UID/bus`.
- The Wayland-only KWin shim starts KWin through `/usr/libexec/dc1-uclamp
  384`, a utilization floor that KWin's threads and the keyboard it spawns
  inherit. schedutil otherwise runs KWin's paint at the A55's lowest clocks:
  measured CPU per frame fell from 5.3 ms to 3.6 ms (p50) with KWin still on
  the A55s. The helper fails open: KWin starts unclamped if the kernel
  refuses the clamp. Check it with
  `grep uclamp.min /proc/$(pgrep -x kwin_wayland)/sched`. The lock screen
  greeter and its PAM workers are KWin children and keep the floor: it cut
  the wait between a correct PIN and the session reappearing from about 280
  to 190 ms.
- Login start-up boost: KWin and plasmashell start with uclamp.min 1024 for
  their first ten seconds (`dc1-uclamp -b 1024 -t 10 MIN`), so the login's
  critical path runs on the A76s at full clock instead of waiting for
  schedutil to learn a fresh process's load. A detached watcher then puts
  every fair-class task in each tree that still carries 1024, or that a
  launch boost's cleanup left below the floor, on the floor: 384 for KWin
  and its children, 0 for the shell. Orphans started since that still carry
  1024 go to 0. plasmashell is a `NoDisplay` entry, so `dc1-launch-boost`
  never boosts it a second time. In a nested session (virtual KWin, mobile
  shell, median of four runs) KWin answered its first client after 1.13 s
  instead of 1.25 s, and the shell reached its ksplash `desktop` stage
  2.98 s after exec instead of 3.73 s: 4.10 s instead of 5.01 s from KWin
  exec to a ready shell. Both shims fall back to the plain floor or plain
  exec without a helper that knows `-b`. Ten seconds after login,
  `grep uclamp.min /proc/$(pgrep -x plasmashell)/sched` shows 0.
- The same shim exports `QML_FORCE_DISK_CACHE=1`. `kscreenlocker_greet`
  disables the QML disk cache for itself, so without the override every lock
  compiled the lock screen QML from source. The cache lives in
  `~/.cache/kscreenlocker_greet/qmlcache`; deleting it is safe. The lock
  screen also builds its PIN keypad only after its first frame
  (`plasma-mobile` patch `0005`). Together these took lock request to the
  greeter's first frame from about 1030 to 850 ms (warm medians) in a
  nested KWin.
- Apps launched from the homescreen (`plasma-mobile` patch `0004`) inherit a
  uclamp.min 1024 boost from the shell's launching thread, so start-up runs
  on the A76s at full clock. Two seconds after the last launch the shell
  clears the boost from every task started since then. Warm first frame:
  qmlkonsole 1456 to 1140 ms, plasma-settings 2055 to 1521 ms. Only
  fair-class tasks are boosted or reset.
- Every other launch path (search results, notification "open with",
  `xdg-open` and KIO from apps, `gtk-launch`, terminals) is covered by
  `dc1-launch-boost` (dc1-base, OpenRC default runlevel). It listens to the
  kernel's process-event connector (`CONFIG_PROC_EVENTS`) for exec events
  and gives a user process whose binary is the `Exec=` program of a visible
  application in `/usr/share/applications` uclamp.min 1024 for two seconds,
  then resets every task of that user started since then that still carries
  the boost to the app's previous floor. It skips NoDisplay/Hidden entries,
  shells, interpreters and launchers (`sh`, `python3`, `flatpak`, `xdg-open`,
  `kcmshell6`, ...), script apps, real-time tasks, tasks the shell already
  boosted, repeats of one binary within 5 s and more than 12 boosts a
  minute. Without the connector or uclamp it logs one line and exits.
  `/usr/libexec/dc1-launch-boost -l` lists the matched binaries as
  device:inode; `-v` logs each boost. Warm first frame via `gtk-launch`,
  p50 of three: plasma-settings 2005 to 1600 ms, qmlkonsole 1510 to
  1298 ms, dolphin 822 to 743 ms; kcalc is unchanged.
- `/etc/profile.d/dc1-powerdevil.sh` sets `POWERDEVIL_NO_DDCUTIL=1`. The DSI
  panel has no DDC/CI, and PowerDevil's ddcutil threads otherwise wake about
  twelve times a second.

`dc1-desktop` ships the **Warm Light** quick setting
(`/usr/share/plasma/quicksettings/it.denv.dc1.quicksetting.warmth`). A tap
runs `dc1-warmth toggle`, switching between 0 and the last nonzero warmth
(50% by default, remembered in `~/.local/state/dc1/warmth`); a long press
opens the Frontlight & Warmth slider app. Plasma Mobile appends newly
installed tiles to an existing `enabledQuickSettings` list. The tile rereads
the warmth whenever the action drawer opens.

The app drawer includes Frontlight & Warmth, GPU Frequency and Charging Profile.
These apps show their windows while device settings load. Brightness becomes
available after display discovery. During a drag, brightness and warmth
each send the first value immediately, then the most recent value at most
once per 60 Hz frame. Closing the window lets the final write finish.
Each slider reports write failures on its own row.

GPU and charging controls wait for the current device settings. Charging
Profile reads the latest [headless session](installation.md#charging-mode)
locally. Only tapping **Check** starts a [release comparison](installation.md#staying-current).
See [power](power.md) for the charging and sleep switches and
[performance](hw/performance.md) for launch measurements.

## Vellum look

`dc1-desktop` styles Plasma Mobile for the greyscale reflective panel: hue
is invisible on it, Breeze's blue accent collapses to the same mid-grey as
inactive text, and translucent layers turn to mud. Vellum ("paper and ink")
builds hierarchy from luminance steps instead: opaque paper surfaces, ink
(near-black) selection and focus, Inter for UI text and JetBrains Mono for
code, greyscale font antialiasing, half-length animations and a contour-line
wallpaper.

| Piece | Installed as |
| --- | --- |
| Colour schemes Vellum (light) and Vellum Ink (dark) | `/usr/share/color-schemes/Vellum{,Ink}.colors` |
| Plasma theme `vellum`: Breeze SVGs (fallback to `default`), following the colour scheme; blur, contrast and adaptive transparency off | `/usr/share/plasma/desktoptheme/vellum/` |
| Look-and-feel defaults: colour scheme, Plasma theme, icons, cursor, splash | `/usr/share/dc1/xdg-data/plasma/look-and-feel/org.kde.breeze.mobile/` |
| Fonts, `AnimationDurationFactor=0.5`, KWin effects, Breeze style | `/etc/xdg/{kdeglobals,kwinrc,breezerc}` |
| Font aliases and greyscale rendering for every toolkit | `/etc/fonts/conf.d/56-dc1-vellum.conf`, `/etc/gtk-{3,4}.0/settings.ini` |
| Wallpaper (light/dark, landscape/portrait), lock screen and SDDM background | `/usr/share/wallpapers/Vellum/`, `/etc/xdg/kscreenlockerrc`, SDDM Breeze `theme.conf.user` |
| Folio grid (6×4 landscape, 64 px icons, labels), Vellum wallpaper, four-app dock seeded only when empty | shell update script `contents/updates/dc1-vellum.js` |
| Status-bar height and edge padding | `/usr/share/plasma-mobile-device-presets/daylight,jagar.conf` |
| Curated quick settings for new users; Vellum-aware **Dark Mode** tile | `/etc/xdg/plasmamobilerc`, `it.denv.dc1.quicksetting.darkmode` |

`plasma-mobile-envmanager` pins `LookAndFeelPackage=org.kde.breeze.mobile`
on every login, and startplasma copies that package's defaults into
`~/.config/kdedefaults`, which outranks `/etc/xdg`. `dc1-desktop` therefore
ships a package with the same id, and `/etc/profile.d/dc1-vellum.sh` puts its
data directory first in `XDG_DATA_DIRS`. The script also removes
`~/.config/kdedefaults/package` once per look revision (stamp in
`~/.local/state/dc1/look-revision`), so the next Plasma start rewrites the
defaults for existing users; restart the session once after upgrading.
Choices saved in `~/.config` (colour scheme, fonts, wallpaper, quick
settings, a Folio dock) still win. The stock Dark Mode tile switches only
between BreezeLight and BreezeDark, so it is disabled for new users in
favour of the Vellum tile.

The shell's own QML is compiled into its plugins and cannot be themed from
outside, so the repository carries patched Alpine recipes. `plasma-mobile`
draws the quick settings as a floating, rounded paper sheet of tiles that
are solid ink when on and a faint well when off, each icon on a round paper
seal, without shadows, translucency or scrolling labels; it also removes the
soft shadows under status-bar, navigation and homescreen text, and makes
Folio's labels and fills follow the colour scheme instead of assuming a dark
wallpaper. The lock screen clock, PIN pad and password bar are ink as well,
and opening the keypad fades to plain paper rather than a black veil. PIN
digits are wells that stamp to solid ink while pressed; Enter is a solid
ink key. The status bar shows a compact date ("Wed 9 Dec") one step dimmer
than the time, and the app drawer search field is an ink-on-paper pill.
While the battery charges, the status bar draws an ink bolt beside the
battery icon: Breeze's own charging mark is a PositiveText plug over the
Text fill, and with Vellum both are dark ink, so it is invisible on this
panel.
The task switcher lays paper over the wallpaper instead of a black veil;
captions and Close All are ink, previews carry a hairline edge, and side
tasks fade towards paper. `plasma-keyboard` makes the keyboard 25% of the
screen height, capped at the
screen width / 4.2 (about 205 logical px instead of 343 in portrait), and
draws the floating panel as an outlined, rounded card that can be moved and
resized. KWin places a virtual keyboard by the bounding box of its input
region (centred, bottom-aligned), so the patch adds one input pixel on the
bottom edge, mirrored from the card, to keep KWin from re-centring it.
Qt Virtual Keyboard loads the style from the installed `style.qml`, so a live
test must replace that file, not just `libbreezestyle.so`.

Regenerate the wallpaper sources with `python3 tools/vellum/make-wallpaper.py`;
the output is deterministic.


## Acceptance checks

Check a [published release](roadmap.md#published-release-acceptance) with
a recovery channel available before logging out. Earlier postmarketOS
screenshots and GDM login results appear separately below.

| Check | Result |
| --- | --- |
| SDDM autologin as the provisioned owner, logout and on-screen login | Pending on a fresh release |
| Touch, pen and auto-rotation via KWin and iio-sensor-proxy | Check alignment in all four poses |
| Scale and refresh rate | KWin 6.8.4 picked 120 Hz on 2026-12-08. Check `kscreen-doctor -o` for 60 Hz at 1.5× on a fresh login. The defaults in `/etc/xdg/kwinoutputconfig.json` apply only in the absence of `~/.config/kwinoutputconfig.json`. |
| Clients render on the GPU, not llvmpipe | 2026-12-08: **failed** on KWin 6.8.4 + Mesa 26.3.1: KWin's dmabuf v6 default feedback listed the display-only `mediatek-drm` card (226:1) first, Mesa found no render node on it and every client (plasmashell, Settings, apps) used llvmpipe, which made the whole shell lag. Fixed by `dc1-desktop` `/etc/profile.d/dc1-kwin-gpu.sh` setting `KWIN_DRM_DEVICES=/dev/dri/renderD128:/dev/dri/card1`; after a session restart the feedback lists 226:128 first and `eglinfo -B -p wayland` reports Mali-G57 (Panfrost). `CONFIG_UDMABUF` would also avoid KWin's KMS fallback device |
| Plasma Keyboard appears for text fields and unlocks by touch | Pending on a fresh release. Keep `/etc/tcb` at 0711 so `unix_chkpwd` can check passwords for non-root users. |
| Wi-Fi, Bluetooth, audio from quick settings | pending |
| Vellum applied after one session restart on an upgraded install (scheme, theme, Inter, wallpaper, Folio grid); readable with the frontlight off | pending |

## Legacy postmarketOS session

The 2026-10-25 tests used GDM autologin with Plasma Mobile installed
alongside [GNOME](gnome.md). That session started KWin and plasmashell,
rotated the display and showed [Waydroid](waydroid.md) apps in the task
switcher. These screenshots show the older session in landscape.

![Plasma Mobile first-run screen on the DC-1, landscape, 2026-10-25](images/plasma-mobile/welcome.jpg)

![Google Play (Waydroid) as a Plasma Mobile task with the navigation bar below, 2026-10-25](images/plasma-mobile/waydroid-play-store.png)

![Plasma Mobile Settings on the DC-1, 2026-10-25](images/plasma-mobile/settings.png)
