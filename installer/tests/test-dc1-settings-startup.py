"""Drive the GTK startup workers and callbacks without a display, bus or device."""
from pathlib import Path
import sys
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
        glib = Mock()
        glib.idle_add.side_effect = lambda callback, *args: self.callbacks.append((callback, args))
        gi = SimpleNamespace(require_version=lambda *_args: None)
        repo = SimpleNamespace(Adw=adw, GLib=glib, Gio=Mock(), Gtk=Mock())
        path = DESKTOP / name
        ns = {"__name__": "settings_test", "__file__": str(path)}
        with patch.dict(sys.modules, {"gi": gi, "gi.repository": repo}):
            exec(compile(path.read_text(), str(path), "exec"), ns)

        def thread(*, target, **_kw):
            return SimpleNamespace(start=lambda: self.workers.append(target))

        ns["threading"] = SimpleNamespace(Thread=thread)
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
        win._refresh.assert_not_called()
        return win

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


if __name__ == "__main__":
    unittest.main()
