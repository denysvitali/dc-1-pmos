# Plasma Mobile session (experimental)

Install Plasma Mobile alongside GNOME and switch sessions with `dc1-session`.
GNOME remains the default. Plasma installation is optional and separate from
the rootfs build.

## Why Plasma Mobile

At 1.5× scaling, the DC-1's 1200×1600 panel is 800×1067 logical pixels,
above GNOME Mobile's `_checkIsPhone()` thresholds (500/1000). GNOME therefore
uses its desktop layout with mobile keyboard and rotation patches.

Plasma Mobile provides touch navigation, maximized apps, a card-based task
switcher, Plasma Keyboard and Waydroid controls in quick settings.

![Plasma Mobile first-run screen on the DC-1, landscape, 2026-10-25](images/plasma-mobile/welcome.jpg)

![Google Play (Waydroid) as a Plasma Mobile task with the navigation bar below, 2026-10-25](images/plasma-mobile/waydroid-play-store.png)

![Plasma Mobile Settings on the DC-1, 2026-10-25](images/plasma-mobile/settings.png)

Screenshots: `spectacle -b` inside the session, 1200×1600 panel at 1.5× in
landscape, scaled to 900 px wide.

## Install (on the tablet)

```sh
pkexec /bin/sh "$(pwd)/scripts/plasma-mobile-install.sh"   # apk add postmarketos-ui-plasma-mobile plasma-keyboard
dc1-session --now plasma-mobile            # ends the current desktop session
```

`dc1-session` writes the AccountsService `Session` key because gdm autologin
never shows its chooser. `dc1-session --now gnome` returns; `--list` shows
the installed sessions. `scripts/plasma-mobile-remove.sh` uninstalls.

If Plasma's lock screen asks for a **PIN**, enter your **Linux account password**
—the one created during installation. It does not use a separate numeric PIN.
Tap the keyboard icon to switch from the number pad to the full keyboard.

## Device and installer changes

- `dc1-orientation` exits under KWin, which handles sensor rotation itself.
  It checks both the desktop environment and the `org.kde.KWin` bus name:
  the service can start before Plasma imports its environment. Exit status 3
  prevents systemd from restarting the bridge.
- The installer disables the unused fingerprint PAM service with `pam_deny.so`.
  The DC-1 has no fingerprint reader. Password authentication is unchanged;
  removal restores the saved profile. This does not establish a fix for the
  separate password-authenticator hang.
- `/usr/bin/dc1-session` selects the next login session and can switch immediately.
- Unless a user already has `~/.config/kscreenlockerrc`, the installer creates
  it with locking disabled at login, after idle time and on resume. This
  matches the current GNOME setup. Enable locking in **Settings → Screen Locking**.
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

The GNOME-only pieces — `dc1-safe-area`, the `dc1-warmth@denv.it`
extension, the Mutter `kms-modifiers` setting and the gschema overrides —
do not apply under KWin. Bezel insets and the OSK-on-greeter override have
no Plasma counterpart yet. The frontlight, GPU and charging settings apps are
libadwaita apps listed in the Plasma app drawer.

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

Record results in this section as they are taken on hardware.

| Check | Result |
| --- | --- |
| Session starts from gdm autologin after `dc1-session --now plasma-mobile` | 2026-10-25: yes; kwin_wayland + plasmashell on seat0, first login landed on the lock screen (fixed above) |
| Touch, pen and auto-rotation (KWin via iio-sensor-proxy) | 2026-10-25: rotation applied by KWin (`Rotation: 2`, landscape geometry); owner reports the session works well; no per-input measurement yet |
| Scale (KWin auto-scale vs. the 1.5× GNOME default) | 2026-10-25: KWin picked 1.25× and the 120 Hz mode (`kscreen-doctor -o`); the port prefers 60 Hz. 2026-12-08: still 120 Hz on KWin 6.8.4 (`1:1200x1600@60.00!  2:1200x1600@120.00*`); `dc1-desktop` now ships `/etc/xdg/kwinoutputconfig.json` pinning the 60 Hz modeline and 1.5×, which applies only without a per-user `~/.config/kwinoutputconfig.json`. Not yet confirmed on a fresh login |
| Clients render on the GPU, not llvmpipe | 2026-12-08: **failed** on KWin 6.8.4 + Mesa 26.3.1: KWin's dmabuf v6 default feedback listed the display-only `mediatek-drm` card (226:1) first, Mesa found no render node on it and every client (plasmashell, Settings, apps) used llvmpipe, which made the whole shell lag. Fixed by `dc1-desktop` `/etc/profile.d/dc1-kwin-gpu.sh` setting `KWIN_DRM_DEVICES=/dev/dri/renderD128:/dev/dri/card1`; after a session restart the feedback lists 226:128 first and `eglinfo -B -p wayland` reports Mali-G57 (Panfrost). `CONFIG_UDMABUF` would also avoid KWin's KMS fallback device |
| Plasma Keyboard appears for text fields; lock screen unlock by touch | 2026-10-25: keyboard works. Unlock **failed** with the correct password until `/etc/tcb` was made traversable (device package shipped it 0700; musl `getspnam()` then fails with EACCES for non-root callers and `unix_chkpwd` logs `check pass; user unknown`). Fixed in 1-r117; after the fix `unix_chkpwd` returns 0/7 for correct/wrong. The same bug would hit swaylock under the Sway session |
| Wi-Fi, Bluetooth, audio from quick settings | pending |
| Vellum applied after one session restart on an upgraded install (scheme, theme, Inter, wallpaper, Folio grid); readable with the frontlight off | pending |
| Waydroid container toggle and app cards in the task switcher | 2026-10-25: cards work (Play Store, launcher). Waydroid sizes its display once at container start and does not follow later KWin rotation or scale/mode changes; the owner saw a portrait Android inside a landscape session until the container was stopped and started again. Try `waydroid prop set persist.waydroid.multi_windows true` before treating this as a port bug |
| `dc1-orientation` stopped (exit 3), no restart loop in `journalctl --user` | 2026-10-25: yes via the `org.kde.KWin` bus check; `ActiveState=inactive`, `NRestarts=0` |
| Return with `dc1-session --now gnome`; GNOME extensions and rotation recover | pending |
