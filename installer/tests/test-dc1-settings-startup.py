"""Drive the GTK startup workers and callbacks without a display, bus or device."""
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, call, patch

DESKTOP = Path(__file__).resolve().parents[2] / "aports/dc1-desktop"
STATUS = ("available_frequencies=700000000 812000000 1100000000\n"
          "cur_freq=812000000\nmin_freq=812000000\nmax_freq=1100000000\n")


class Window:
    def __init__(self, **_kwargs):
        self.set_default_size = Mock()
        self.get_display = Mock()
        self.set_content = Mock()
        self.connect = Mock()


class SettingsTests(unittest.TestCase):
    def load(self, name):
        self.workers = []
        self.callbacks = []
        adw = Mock(Application=object, ApplicationWindow=Window, PreferencesRow=object)
        adw.PreferencesGroup.side_effect = lambda **_kw: Mock()
        adw.ActionRow.side_effect = lambda **_kw: Mock()
        glib = Mock(Error=RuntimeError)
        glib.idle_add.side_effect = lambda callback, *args: self.callbacks.append((callback, args))
        gi = SimpleNamespace(require_version=lambda *_args: None)
        repo = SimpleNamespace(Adw=adw, GLib=glib, Gio=Mock(), Gtk=Mock())
        path = DESKTOP / name
        ns = {"__name__": "settings_test", "__file__": str(path)}
        with patch.dict(sys.modules, {"gi": gi, "gi.repository": repo}):
            exec(compile(path.read_text(), str(path), "exec"), ns)

        def thread(*, target, **_kw):
            return SimpleNamespace(start=lambda: self.workers.append(target))

        ns["threading"] = SimpleNamespace(Thread=thread, Condition=threading.Condition)
        ns["install_style"] = Mock()
        return ns

    def deliver(self):
        callback, args = self.callbacks.pop(0)
        self.assertFalse(callback(*args))

    def gpu(self):
        ns = self.load("dc1-gpu-settings")
        self.helper = ns["run_helper"] = Mock(return_value=(0, STATUS, ""))
        win = ns["GpuSettingsWindow"](None)
        self.helper.assert_not_called()
        for group in win._controls:
            group.set_sensitive.assert_called_once_with(False)
        win._tick()
        self.assertEqual(len(self.workers), 1)
        self.workers.pop()()
        self.helper.assert_called_once_with(["status"])
        self.assertIsNone(win._status)
        return win

    def test_gpu_readback_stays_off_ui_thread_and_preserves_write_failure(self):
        win = self.gpu()
        self.deliver()
        self.assertEqual(win._status["cur_freq"], 812000000)
        for group in win._controls:
            group.set_sensitive.assert_called_with(True)
        self.helper.side_effect = [(1, "", "denied"), (1, "", "cancelled"), (0, STATUS, "")]
        win._queue_write(700000000, 1100000000)
        win._flush_write()
        self.workers.pop()()
        self.assertEqual(self.helper.call_args, call(["status"]))
        self.deliver()
        win._error_row.set_title.assert_called_with("cancelled")
        self.assertFalse(win._busy)

    def test_gpu_ignores_stale_readback(self):
        win = self.gpu()
        self.deliver()
        win._queue_write(700000000, 1100000000)
        win._flush_write()
        self.workers.pop()()
        win._queue_write(812000000, 1100000000)
        previous = win._status
        self.deliver()
        self.assertIs(win._status, previous)
        self.assertFalse(win._busy)

    def test_gpu_close_discards_initial_read(self):
        win = self.gpu()
        win._on_close(None)
        self.deliver()
        self.assertIsNone(win._status)

    def charging(self):
        ns = self.load("dc1-charging-settings")
        self.check = ns["check_packages"] = Mock(return_value="All 12 packages match build 518.")
        self.helper = ns["run_helper"] = Mock(return_value=(0, "charging_mode=on", ""))
        self.sample = ns["read_status"] = Mock(return_value={"capacity": 99})
        win = ns["ChargingSettingsWindow"](None)
        win._refresh = Mock()
        win._refresh_controls = Mock()
        win._set_error = Mock()
        win._tick()
        self.sample.assert_not_called()
        self.helper.assert_not_called()
        self.assertEqual(len(self.workers), 1)
        self.workers.pop()()
        self.helper.assert_called_once_with(["status"])
        self.check.assert_not_called()
        win._refresh.assert_not_called()
        return win

    def test_check_is_explicit_and_independent_of_owner_refresh(self):
        win = self.charging()
        self.deliver()
        win._check_release(None)
        win._check_release(None)
        win._check_button.set_sensitive.assert_called_once_with(False)
        self.check.assert_not_called()
        win._tick()
        self.assertEqual(len(self.workers), 2)
        self.workers.pop(0)()
        self.check.assert_called_once_with()
        self.deliver()
        win._versions.set_subtitle.assert_called_with(self.check.return_value)
        win._check_button.set_sensitive.assert_called_with(True)
        self.workers.pop()()
        self.deliver()
        self.assertFalse(win._checking)
        win._check_release(None)
        self.workers.pop()()
        win._on_close(None)
        win._versions.reset_mock()
        self.deliver()
        win._versions.set_subtitle.assert_not_called()

    def test_check_uses_read_only_helper_and_rejects_incomplete_reports(self):
        ns = self.load("dc1-charging-settings")
        header = ("release_tag=alpine-build-518\nrelease_commit=" + "a" * 40
                  + "\nbuild_number=518\nparity_behind=0\nparity_newer=0\nparity_unknown=0\n")
        header += "".join(f"pkg-{i}: 1-r0 (in sync)\n" for i in range(12))
        diff = header.replace("behind=0", "behind=2").replace("newer=0", "newer=1")
        diff = diff.replace("(in sync)", "-> 2-r0", 2).replace("(in sync)", "(newer than release)", 1)
        with patch.object(subprocess, "run") as run:
            run.return_value = SimpleNamespace(returncode=0, stdout=header)
            self.assertEqual(ns["check_packages"](), "All 12 packages match build 518.")
            self.assertEqual(run.call_args.args, (["/usr/libexec/dc1-update", "--check"],))
            self.assertGreater(run.call_args.kwargs["timeout"], 0)
            run.return_value = SimpleNamespace(returncode=1, stdout=diff)
            self.assertEqual(ns["check_packages"](),
                             "Build 518 · 2 behind or missing · 1 newer\npkg-0, pkg-1, pkg-2")
            for rc, output in ((1, ""), (0, diff), (1, header), (3, header),
                               (0, header.split("pkg-11")[0]), (1, diff.replace("behind=2", "behind=1")),
                               (0, header.replace("number=518", "number=517")),
                               (0, header.replace("unknown=0", "unknown=1")),
                               (1, diff.replace("behind=2", "behind=12"))):
                run.return_value = SimpleNamespace(returncode=rc, stdout=output)
                self.assertIn("Could not verify", ns["check_packages"]())
            run.side_effect = subprocess.TimeoutExpired("check", 45)
            self.assertIn("Could not verify", ns["check_packages"]())

    def test_session_requires_a_complete_bounded_summary(self):
        ns = self.load("dc1-charging-settings")
        read = ns["read_last_session"]
        data = (b"format=1\nexit_request=unplug\nduration_s=3690\nstart_pct=0\nend_pct=100\n"
                b"display=disabled\npeak_charge_ua=2810000\n")
        with tempfile.TemporaryDirectory() as work:
            path = Path(work) / "last"
            self.assertIsNone(read(path))
            path.write_bytes(data)
            self.assertIsNone(read(path))  # Same boot, no polling the disk.
            read.cache_clear()
            self.assertEqual(read(path), ("0% → 100% · 1 h 1 min · 2.81 A peak",
                                          "Unplugging requested poweroff"))
            path.write_bytes(data.replace(b"unplug", b"power-key").replace(b"disabled", b"failed")
                             .replace(b"2810000", b"unknown").replace(b"3690", b"unknown"))
            read.cache_clear()
            sample, exit_request = read(path)
            self.assertIn("Duration unavailable", sample)
            self.assertIn("No charge sample", sample)
            self.assertIn("Power key", exit_request)
            self.assertIn("unconfirmed", exit_request)
            for bad in [data[:-1], data + b"display=failed\n", data.replace(b"100", b"101"),
                        data.replace(b"2810000", b"-1"), data.replace(b"3690", b"08"),
                        data.replace(b"unplug", b"other"), b"\xff", b"0" * 512]:
                path.write_bytes(bad)
                read.cache_clear()
                self.assertIsNone(read(path))

    def test_charge_zero_and_discharge_are_distinct_from_missing_data(self):
        ns = self.load("dc1-charging-settings")
        ns["read_last_session"] = Mock(return_value=None)
        ns["read_text"] = Mock(return_value="")
        ns["glob"] = Mock(glob=Mock(return_value=[]))
        win = ns["ChargingSettingsWindow"](None)
        status = ns["read_status"]()
        win._refresh(status)
        win._history.set_visible.assert_called_with(False)
        win._rate.set_subtitle.assert_called_with("Unavailable")
        status.update(battery_ua=0, capacity=0, last_session=("0% → 60%", "Power key"))
        win._refresh(status)
        win._history.set_visible.assert_called_with(True)
        win._last_charge.set_subtitle.assert_called_with("0% → 60%")
        win._rate.set_subtitle.assert_called_with("0.00 A")
        self.assertTrue(win._battery.set_subtitle.call_args.args[0].startswith("0%"))
        status.update(battery_ua=-250000, charger_online=True, battery_uv=4000000)
        win._refresh(status)
        win._rate.set_title.assert_called_with("From the battery")
        win._rate.set_subtitle.assert_called_with("0.25 A · 1.0 W measured")
        self.assertIn("discharging", win._rate_reason.set_subtitle.call_args.args[0])

    def test_charging_worker_discards_old_read_and_reports_write_error(self):
        win = self.charging()
        self.deliver()
        win._refresh_controls.assert_called_once_with(0, "charging_mode=on", "")
        win._tick()
        self.workers.pop()()
        self.helper.side_effect = [(1, "", "denied"), (0, "charging_mode=on", "")]
        win._write(["charging-mode", "off"])
        self.deliver()
        self.assertTrue(win._busy)
        self.assertEqual(win._refresh.call_count, 1)
        self.workers.pop()()
        self.deliver()
        self.assertFalse(win._busy)
        self.assertEqual(win._refresh.call_count, 2)
        win._set_error.assert_called_with("denied")
        self.assertEqual(self.helper.call_args_list[-2:], [
            call(["charging-mode", "off"], privileged=True), call(["status"])])

    def test_charging_does_not_poll_after_close(self):
        win = self.charging()
        win._on_close(None)
        self.deliver()
        win._refresh.assert_not_called()
        self.assertFalse(win._tick())
        self.assertEqual(self.workers, [])

    def frontlight(self):
        ns = self.load("dc1-frontlight-settings")
        ns["SliderRow"] = lambda *_args: Mock()
        ns["read_int"] = lambda _path, default: default
        ns["WARMTH_FILE"] = Mock()
        self.warmth = ns["WARMTH_FILE"]
        self.brightness = Mock(maximum=255)
        self.brightness.get.return_value = 0
        backend = ns["Brightness"] = Mock(return_value=self.brightness)
        win = ns["FrontlightWindow"](None)
        backend.assert_not_called()
        win.br_scale.set_sensitive.assert_called_once_with(False)
        self.workers.pop()()
        backend.assert_called_once_with()
        win.br_scale.set_value.assert_not_called()
        return win

    def test_brightness_discovery_never_writes_the_initial_value(self):
        win = self.frontlight()
        self.deliver()
        win.br_scale.assert_has_calls([
            call.set_range(0, 255), call.set_value(0),
            call.connect("value-changed", win._on_brightness), call.set_sensitive(True)])
        self.assertEqual(win._brightness_label(0), "0%")
        self.brightness.set.assert_not_called()
        self.warmth.write_text.assert_not_called()
        self.assertEqual(self.workers, [])

    def test_drag_coalesces_per_slider_and_close_drains_final_values(self):
        win = self.frontlight()
        self.deliver()
        win.max_warmth = 255
        for value in range(51):
            win.br_scale.get_value.return_value = 50 - value
            win._on_brightness(win.br_scale)
            win.warmth_scale.get_value.return_value = value
            win._on_warmth(win.warmth_scale)
        self.assertEqual(len(self.workers), 2)
        win._on_close(None)
        self.brightness.set.assert_not_called()
        self.warmth.write_text.assert_not_called()
        for worker in self.workers:
            worker()
        self.brightness.set.assert_called_once_with(0)
        self.warmth.write_text.assert_called_once_with("128\n", encoding="utf-8")
        self.assertEqual(self.callbacks, [])

    def test_drag_while_backend_blocked_finishes_last_request_after_close(self):
        ns = self.load("dc1-frontlight-settings")
        ns["threading"] = threading
        entered, resume, finished = threading.Event(), threading.Event(), threading.Event()
        writes = []

        def write(value):
            writes.append(value)
            if value == 1:
                entered.set()
                resume.wait(5)
            else:
                finished.set()

        writer = ns["SliderWriter"](write, Mock())
        writer.request(1)
        try:
            self.assertTrue(entered.wait(5))
            for value in range(2, 101):
                writer.request(value)
            writer.close()
            self.assertEqual(writes, [1])
        finally:
            resume.set()
        self.assertTrue(finished.wait(5))
        self.assertEqual(writes, [1, 100])

    def test_failed_drag_reports_error_and_can_retry_same_value(self):
        win = self.frontlight()
        self.deliver()
        self.brightness.set.side_effect = [OSError("device busy"), None]
        win.br_scale.get_value.return_value = 88
        with patch.object(sys, "stderr"):
            win._on_brightness(win.br_scale)
            self.workers.pop()()
        win._br_row.report.assert_not_called()
        self.deliver()
        win._br_row.report.assert_called_once_with("device busy")
        win._on_brightness(win.br_scale)
        self.workers.pop()()
        self.deliver()
        win._br_row.report.assert_called_with("")
        self.assertEqual(self.brightness.set.call_args_list, [call(88), call(88)])

    def test_frontlight_close_discards_discovery(self):
        win = self.frontlight()
        win._on_close(None)
        self.deliver()
        win.br_scale.set_value.assert_not_called()

    def test_display_disappearing_during_discovery_falls_back_to_logind(self):
        ns = self.load("dc1-frontlight-settings")
        ns["read_int"] = lambda _path, default: default
        display, logind = Mock(), Mock()
        display.get_cached_property.return_value = None
        ns["Brightness"]._kde_display = Mock(return_value=display)
        ns["Gio"].DBusProxy.new_for_bus_sync.return_value = logind
        backend = ns["Brightness"]()
        self.assertIsNone(backend._kde)
        self.assertIs(backend._logind, logind)
        self.assertEqual(backend.maximum, 255)

    def test_powerdevil_uses_synchronous_reply_then_falls_back_in_raw_units(self):
        ns = self.load("dc1-frontlight-settings")
        ns["read_int"] = lambda *_args: 255
        ns["write_int"] = Mock()
        ns["GLib"].Variant.side_effect = lambda _signature, args: args
        display, logind = Mock(), Mock()
        display.get_cached_property.return_value.unpack.return_value = 100
        ns["Brightness"]._kde_display = Mock(return_value=display)
        ns["Gio"].DBusProxy.new_for_bus_sync.return_value = logind
        backend = ns["Brightness"]()
        display.get_cached_property.return_value = None
        ns["read_int"] = lambda *_args: 128
        self.assertEqual(backend.get(), 50)
        backend.set(50)
        self.assertEqual(display.call_sync.call_args.args[:2], ("SetBrightness", (50, 1)))
        logind.call_sync.assert_not_called()
        display.call_sync.side_effect = RuntimeError("PowerDevil stopped")
        backend.set(50)
        self.assertEqual(logind.call_sync.call_args.args[:2],
                         ("SetBrightness", ("backlight", "lcd-backlight", 128)))
        ns["write_int"].assert_not_called()
        logind.call_sync.side_effect = RuntimeError("logind stopped")
        backend.set(100)
        ns["write_int"].assert_called_once_with(ns["BRIGHTNESS_FILE"], 255)


if __name__ == "__main__":
    unittest.main()
