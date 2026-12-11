# USB gadget, docking and configfs — measurement record

Deep-dive for the status-table rows *USB gadget* and *configfs teardown*
in [README.md](../../README.md#hardware-support-at-a-glance). The exposure/ownership consequences of
these channels are documented in [../security.md](../security.md).

## USB gadget

Serial console works (`/dev/ttyGS0`, `ttyGS1`); USB ethernet and SSH over
USB did **not** at first, and an earlier "Works" here was wrong.
`dc1-usb-gadget` reused the gadget the initramfs leaves behind on the
assumption that it is "identical" to the one it builds. It is not: on a
plain (non-installer) boot the handed-off `g1` carried `acm.0` and
`acm.1` and no `ecm.0` at all (observed 2026-08-17), so rebinding the UDC
produced the two ACM ttys and never a `usb0`. The service still reported
success, because the wait for `usb0` ran in a background subshell that
`exit 0`-ed when the interface was missing. Both are fixed in device
pkgrel=34: the existing tree is completed in place (`ensure_ecm`) before
the bind, and the `usb0` wait is in the foreground and fatal.

It must be the **only** UDC owner: `usb-signaller` (from
`postmarketos-usb-moded`) starts afterwards, cannot classify our
functions, tries to switch the UDC to its own gadget, and wedges in
configfs; the device package masks it and its three mode units.

**2026-08-22 evening: the fix confirmed itself on a real boot** — the
handed-off tree was completed in place to `acm.0`+`acm.1`+`ecm.0`, all
linked into `c.1`; the UDC bound cleanly at t=7.26 s after the initramfs
unbind; `usb0` came up UP at 172.16.42.1/24 with the pinned MAC pair;
`usb-signaller` and its three mode units all masked; configfs healthy
(shallow single-level listings only — the D-state wedge is avoided, never
provoked).

**Re-measured 2026-08-26 (running r76/r37 boot):** `usb0` exists and is
administered (NO-CARRIER with no host attached — expected on battery
without a USB peer), and the interface set survived the boot intact.

What remains for ✅ is plugging a USB host into the port and proving SSH
over ECM end-to-end — tracked in [../roadmap.md](../roadmap.md).

## USB host / Type-C hub

The installed system is packaged to use the same port as a data host for a
charging Type-C hub. The port is power-role dual but tries sink first: the
MT6375 TCPM path can request its conservative 5 V/500 mA OTG source when a
power-role swap requires it, and switches MUSB to host after a DR_SWAP. If a
discovered partner reports `type=hub` but the active role is still `[device]`,
the packaged `90-device-daylight-jagar.rules` udev rule requests `host` through
`/sys/class/typec/port0/data_role`; an ordinary PC host never matches it.

The `dc1-usb-gadget` service still binds `g1` on every installed boot, and
the installer continues to bind its ACM+ECM gadget. Host mode disconnects
D+ in the kernel without unbinding the gadget driver, then reconnects it
when the port returns to device mode. This preserves the installer and
recovery gadget path and avoids the measured configfs teardown wedge below.

The sink-host electrical path was verified live on 2026-08-28. The first
role-switch build reached data host / power sink, but MUSB raised
`VBUS_ERROR in a_wait_vrise (81, <SessEnd>)`: MT6375 TCPM saw powered VBUS
and negotiated PD while the USB PHY's independent UTMI VBUS input stayed
at session end. Forcing the PHY's VBUSVALID/AVALID session inputs and
restarting the role session made the attached Lenovo/Fresco Logic five-port
hub enumerate immediately at 480 Mbit/s; charger `online` remained `1`,
input current remained 1.5 A, and the Type-C power role remained `[sink]`.
The T-PHY override is opt-in (`mediatek,force-vbus-valid`) and enabled only
for jagar. The pinned kernel applies it in device mode too: VBUSVALID,
AVALID and BVALID are asserted and SESSEND is cleared so MUSB can enumerate
the bound gadget while TCPM validates VBUS. OTG mode clears the forced
session inputs. Because device mode keeps a forced B session live, leaving
device mode for host must end the session the way a detach does: return the
PHY to OTG mode and power-cycle it, which asserts SESSEND and drops the
forced valid inputs. MUSB resamples ID only after it sees session end;
clearing `DEVCTL.SESSION` alone (r5, `2a6a97e3`) still left DEVCTL at `0x99`
(B-device) until `musb_set_host()` timed out (`could not set host: 99`), so
a Lenovo dock's DR_SWAP failed and the dock dropped CC. On r8 a direct
device -> host role switch failed every time while device -> none -> host
succeeded 5/5; r9 (`b4cead6c`) power-cycles the PHY on that transition.
On r5 the dock's first attach still made the tablet host (12 V/3 A sink,
hub, MCU and Billboard enumerated, no further PD events), so that attach
did not depend on a device -> host switch. Note its placement: the property lives on the `usb-phy@0` child of the `t-phy@11f40000` node, not
on the T-PHY parent — grepping only the parent looks like the property is
missing.

The source-power path is intentionally not a fast-charge or Thunderbolt
implementation: it advertises only 5 V/500 mA and leaves the RT9471 secondary
charger disabled. Functional source-role operation was verified live on
2026-09-18 after the pkgrel 60 boot: `/sys/class/typec/port0` reported
`power_role=[source]`, `data_role=[host]`, and `port_type=[dual]`, while the
attached hub chain enumerated two hubs, a Logitech receiver, a CoreChips
USB 10/100 adapter, and a Keychron Q1 Max. An external VBUS/current meter was
not present, so source-current margin and thermal behavior remain pending.
USB data remains MUSB USB 2.0; this role change cannot make the port USB 3.x,
DisplayPort Alt Mode, or Thunderbolt.

The packaged linux r50 boot reproduced that host/sink state without a manual
register write. It did **not** prove downstream peripherals: this partner is
a Lenovo 40B0 Thunderbolt 4 dock, not a plain USB 2.0 charging hub. Its
Fresco Logic V1003 hub enumerated, along with the dock's internal MCU and USB
Billboard interfaces, but raw hub GET_STATUS reported ports 3--5 as powered
with neither the connection nor enable bit set. Per-port power cycling and a
full USB hub reset produced the same state. Thus Linux never received an
electrical attach indication for the keyboard or mouse; there was no device
descriptor, authorization failure, or driver bind to fix on the DC-1.

A second attach in the same packaged-kernel session logged
`hub 1-1:1.0: activate --> -11`. Source tracing found a separate MUSB bug:
jagar is PIO-only, but MUSB advertised `HCD_DMA`, so usbcore tried to DMA-map
the hub's interrupt/status buffer. This machine has 8 GiB of RAM, a 32-bit
MUSB child mask, and `swiotlb=noforce`; an unnecessary mapping can therefore
fail as `-EAGAIN`. Kernel `05abbc2ae75c` omits `HCD_DMA` only for
`CONFIG_MUSB_PIO_ONLY` builds (the gate is the `.flags` expression of
`musb_hc_driver` in `drivers/usb/musb/musb_host.c`). That restores the
status URB needed for later
port-change notifications without changing DMA-capable MUSB builds. Linux r52
with that commit booted successfully on 2026-08-28 and registered the MUSB
host/root hub; no external hub was present in that boot, so the repeated
physical reconnect remains pending. The high-address mapping failure is
inferred from the call path rather than traced live. It does not
explain the 40B0 result: the first attachment had a healthy status URB and
the dock still never asserted downstream connection.

This path remains 🚧 until an ordinary USB 2.0-capable charging hub proves a
keyboard or mouse and the return path is exercised: unplug the hub, attach a
PC, and prove the gadget reconnects without restarting `dc1-usb-gadget`.
The 40B0 session proves the DC-1 host controller and charging/sink coexistence,
but does not close downstream peripheral enumeration. This is a failed test,
not proof that the dock's mouse ports inherently require Thunderbolt or
DisplayPort. USB-only fallback remains unresolved; see the
[compatibility interpretation](../usb-docking.md#limits). The exact session
is tracked in [../roadmap.md](../roadmap.md).

The kernel config audit also found a real, narrower omission: host-side USB
network support was absent even though the USB core, hub, HID, and storage
drivers were built in. Kernel pkgrel 60 adds built-in `usbnet`, CDC Ethernet /
NCM, Realtek RTL8152/8153, ASIX AX8817x/AX88179, and SMSC95xx support. This
allows a USB 2.0 Ethernet adapter exposed by a dock to bind once its hub
reports the device; it does not create a missing downstream connection, USB 3
link, Thunderbolt transport, or DisplayPort Alt Mode.

## 2026-09-22 software audit (kernel r61 / device r103)

The [docking guide](../usb-docking.md) records the manufacturer accessory
specifications, driver matrix and end-to-end acceptance procedure. This audit
found missing USB audio/UVC and CoreChips Ethernet drivers, and an add-only
Type-C rule that missed later PD identity discovery. Optional peripheral
drivers now build as modules in the version-matched kernel `-modules` APK;
existing r60 host-networking drivers move there too. The controller and
ACM/ECM recovery path stay built in. The installer stages only its legacy
gadget module allowlist, so new peripheral modules do not inflate boot images.
Device r103 handles identity changes and confines internal touch calibration
to the Ilitek panel.

Configuration resolution with clang/LLD 20 and offline packaging/role tests
cover the software changes. There was no dock attached during this audit;
charging-hub peripheral traffic, repeated reconnect, USB audio/video and the
return to a PC gadget connection remain hardware acceptance work.

## 2026-09-22 Lenovo 40B0 attachment (running kernel r60 / device r102)

After the software audit, the owner attached the 40B0 with its power supply,
display and mouse connected. The tablet remained data host / power sink with
USB-PD active; the charger reported `online=1` and `status=Charging`.
The Fresco Logic V1003 hub (`17ef:30ba`) enumerated at 480 Mbit/s, with the
dock MCU (`17ef:30b4`) and Billboard (`17ef:30b5`) at 12 Mbit/s. The MCU's
HID interface bound to `usbhid`. No mouse USB device or input event node
appeared, and no dock network interface appeared.

The hub was runtime-active, with zero port over-current counts. Sysfs showed
ports 1--2 configured and ports 3--5 `not attached`; none was disabled.
The current attachment's kernel messages contained no descriptor errors,
`VBUS_ERROR`, or hub `activate --> -11` failure. Earlier-boot descriptor
timeouts were not attributed to this attachment. These observations establish
charging and internal-device enumeration, **not working mouse input**.

The owner then confirmed moving the mouse between dock USB-A ports. No new
USB device, input node, or MUSB interrupt appeared. A subsequent fresh
GET_STATUS using the [read-only hub reader](../../tools/usb/README.md)
reported ports 1--2 as `status=0x0103` (connected, enabled, powered) and
ports 3--5 as `status=0x0100` (powered only), with `change=0x0000` on all
five ports. The status requests completed and increased the MUSB interrupt
count, so control transfers were still working. In this snapshot there was
neither a downstream connection indication nor a pending connection-change
bit for Linux to process. This isolates the failure before mouse enumeration;
it does not establish whether dock firmware, topology, cabling, or the host's
interaction with the dock is responsible.

Reconnecting with the tablet-end Type-C plug rotated changed `orientation`
from `normal` to `reverse`. Linux logged a clean disconnect and fresh
enumeration of the same hub/MCU/Billboard, with no descriptor, VBUS or hub
activation errors. Host/sink roles and charging returned; the mouse remained
absent. A fresh GET_STATUS after this reconnect returned exactly the same
five port-status words and zero change bits. The failure therefore reproduced
in both connector orientations, including attachment with the mouse already
present. This is one verified reconnect, not the full repeated-hotplug test.

A bounded class GET_DESCRIPTOR(HUB) read returned five ports, individual
port-power switching, a 350 ms power-good delay, and a compound-device flag.
Ports 1, 2 and 4 advertise non-removable attachments; ports 3 and 5 advertise
removable attachments. Port 4 nevertheless reports no connection. Its exact
internal component and the mapping from these hub ports to the dock's sockets
are not established, so do not assume each empty hub port is a mouse socket.
The owner confirms that the same dock/cable/mouse works on other computers.
Their negotiated link modes were not measured; comparison through a known
USB 2.0-only host path remains open. Stock Android behavior is unknown.

The installed fwupd service identifies the dock firmware as `10.18`. Its MCU
component inventory includes a USB 2 hub, USB 3 hub and Thunderbolt controller;
these are firmware-management records, not additional enumerated USB devices
or proof of an active Thunderbolt link. No firmware update was attempted.

This session still runs r60/r102: it does not validate the new r61 modules
APK or r103 identity-change helper. The attached display has no supported
DP/HDMI output path in this port; see the resolution below for the
DisplayPort alternate mode that is now declared only to satisfy the dock. No dock reset, role forcing,
gadget unbind, package install or reboot was used for these observations.

### Lenovo return attachment: PD and Billboard checks

After the working unpowered-hub test below, the Lenovo was reattached. A fresh
TCPM capture recorded a successful 12 V/3 A contract, followed by a
dock-initiated DR_SWAP accepted by the DC-1. The tablet became host while
remaining power sink. Discover Identity, SVIDs and modes received ACKs before
and after the swap. The captured exchange contains no incoming dock request
for the tablet's identity, so it does not support the hypothesis that a missing
identity reply from the DC-1 caused this attachment's failure. Pending reset
timeouts in TCPM logs were canceled by successful responses; they are not
evidence that a hard reset actually occurred.

Fresh hub status again showed only the MCU and Billboard connected. The
Billboard BOS reports revision 1.21, `additional_failure=0x02`, and modes for
SVIDs `ff00`, `8087` and `ff01` all `not-attempted`. The
[bounded Billboard reader](../../tools/usb/README.md) reproduces this without
resetting the dock. Infineon's public reference implementation also sets the
`0x02` PD-failure flag for alternate-mode entry timeout; this is not evidence
that the measured charging contract failed, nor confirmation of Lenovo's
internal firmware path.

Neither `Enter_USB` nor a dock firmware update was needed; the dock was
waiting for a DisplayPort configuration with pin assignment C (see below).
The measured dock firmware is 10.18 and was not flashed.

### Lenovo resolution: DP alt mode with pin assignment C (r10)

Since r7 the MT6375 port declares a DisplayPort port alternate mode and the
kernel builds `typec_displayport`, so TCPM enters DP on the dock; the
Billboard then reports `ff01` as successful. The dock prefers
multi-function pin assignment D (two DP lanes plus SuperSpeed USB) and in D
routed its downstream hubs to the SuperSpeed pairs, which MUSB (USB 2.0
only) never trains: hub ports 3--5 stayed `0x0100`. Writing `C` to the
partner's `displayport/pin_assignment` on r9 made the dock connect its two
VIA USB 2.0 hubs (`17ef:30b7`, `17ef:30b9`), its USB audio (`17ef:30bb`) and
a Logitech receiver; the owner confirmed the pointer moves, and its event
node produced about 1600 events in 25 s. r10 (`fbde9e1a`) offers only pin
assignments C and E, so C is chosen without intervention.

MUSB then ran out of hardware interrupt endpoints: `int hwep alloc failed`
for the receiver's vendor HID interface, `hid-multitouch` and one dock audio
interface. The mouse interface was unaffected. The dock reports HPD through
the Type-C status message, but the monitor stays dark. This is not evidence
of an AUX transfer or link training.

On 7.4.0-rc6 r15 with the 40B0, the partner reported active mode `ff01`,
assignment C and HPD high. DRM and Plasma exposed only DSI-1. With
`CONFIG_DRM_DISPLAY_DP_AUX_CHARDEV=y`, the
[AUX diagnostic](../../tools/usb/README.md#displayport-status) found no
registered AUX channel, so DPCD communication remains untested. The dock
enumerated at 480 Mbit/s and none of its USB interfaces matched the installed
`udl` or `gud` drivers. [USB graphics](../usb-docking.md#experimental-usb-displays)
requires a separate device with this dock.

MediaTek's [MT8781 block diagram](https://www.mediatek.com/hubfs/Block-Diagram--MT-8781.png)
shows MIPI DSI and USB 2.0 OTG. It lists no DP transmitter and cannot establish
board wiring. The live device tree routes DSI0 to the internal panel and
identifies no DP controller or DSI-to-DP bridge. The pinned kernel's
`drivers/gpu/drm/mediatek/mtk_dp.c` matches MT8188 and MT8195, not MT6789.
It needs mapped registers, a PHY and a valid display route. Do not substitute
a different SoC's compatible or register addresses.

With the dock attached at boot, the dock swaps the port to host around 3 s,
before configfs binds `g1`. In OTG mode only the gadget bind reaches
`musb_start()` there (root-port power-on calls it only once a gadget
exists), and `musb_start()` is what enables the USB interrupts and
high-speed. With dock VBUS valid it also treated the port as a B-device and
cleared `DEVCTL.SESSION` (`0x98`, nothing enumerated). Skipping it while
host (r11) kept the session but left `INTRUSBE`/`INTRTXE`/`INTRRXE` at zero
and `POWER.HSENAB` clear: DEVCTL showed a connected device (`0x5d`) but no
CONNECT interrupt arrived. Enabling the interrupts by hand enumerated the
whole dock. r13 (`6a90685f`) makes `musb_start()` keep the session while
the host is active and drops r11's skip and r12's runtime-PM hold.

## 2026-09-22 replacement hub (running kernel r60 / device r102)

Replacing the Lenovo dock with a generic USB-C hub enumerated two four-port
USB 2.0 hubs (`1a40:0101`) at 480 Mbit/s. Type-C reported data host / power
source, with the plug in reverse orientation. The charger reported
`online=0` and `status=Discharging`: this is a source-host test, not a
charging-hub test.

The hub's `aaaa:8816` mass-storage function bound to `usb-storage`, exposing
a removable block device with zero capacity; no media contents were read.
Its `0fe6:9900` Ethernet function bound to `cdc_ether` and created `eth0`.
No Ethernet link or traffic was verified.

Plugging in a Logitech receiver (`046d:c548`) after hub enumeration created
a new full-speed USB device and bound its standard keyboard/mouse interfaces
to `usbhid`/`hid-generic`. Linux registered a mouse event node with relative
X/Y and button capabilities. This proves peripheral hotplug and HID binding
through this hub, unlike the missing receiver on the 40B0. The owner then
confirmed that the mouse works and the pointer moves on the DC-1. This closes
basic mouse operation through this hub in source-host mode. Two earlier,
bounded read-only event captures were quiet, so the functional result is
owner-confirmed rather than an automated event-count measurement. Powered
hub operation, repeated reconnect and return to the PC gadget remain open.

These observations used the existing r60/r102 packages, without a reset,
forced role change or gadget unbind. They do not validate the r61 modules APK.

## configfs teardown

The gadget teardown used to unbind the UDC, unlink the functions, then
`rmdir` bottom-up, on the theory that the uninterruptible hangs came from
removals arriving out of order. They do not. Measured on hardware
2026-08-17: with the UDC cleanly unbound, every function unlinked from
`c.1`, the configs already removed, and **no process holding
`/dev/ttyGS0` or `ttyGS1` open**, `rmdir functions/acm.0` still entered D
state and stayed there. It cannot be signalled (`SIGKILL` was ignored),
so the mount is wedged for the rest of the boot, and because it holds the
parent directory's lock every later configfs access blocks behind it — a
plain recursive `find` over `usb_gadget/` hung immediately. That is the
same wedge previously blamed on `usb-signaller`'s removal order, and it
is what failed the suspend freezer, since a D-state task can never be
frozen. So nothing removes gadget objects any more: `stop` unbinds the
UDC and leaves the tree standing, and `start` reuses and completes it.
Rebuilding the tree, if it is ever actually needed, means a reboot.

Operational rule derived from this: never walk the configfs gadget tree
recursively on this device; inspect only shallow single-level listings.
