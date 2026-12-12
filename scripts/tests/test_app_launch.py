"""Feed synthetic WAYLAND_DEBUG messages to the launch benchmark."""

import importlib.util
from pathlib import Path
import unittest

path = Path(__file__).resolve().parents[2] / "tools/performance/app-launch.py"
spec = importlib.util.spec_from_file_location("app_launch", path)
app = importlib.util.module_from_spec(spec)
spec.loader.exec_module(app)


class AppLaunchTests(unittest.TestCase):
    def setUp(self):
        self.trace = app.LaunchTrace()
        self.separator = "#"

    def send(self, line, when=1):
        self.trace.feed((" [42] {queue} -> " + line.replace("#", self.separator)).encode(), when)

    def create_window(self):
        self.send("wl_display#1.get_registry(new id wl_registry#2)")
        self.send("xdg_wm_base#4.get_xdg_surface(new id xdg_surface#52, wl_surface#32)")
        self.send("xdg_surface#52.get_toplevel(new id xdg_toplevel#53)", 2)
        self.send("wl_surface#32.commit()", 3)

    def test_ignore_unrelated_buffers(self):
        self.create_window()
        self.send("wl_surface#8.attach(wl_buffer#10, 0, 0)")
        self.send("wl_surface#8.commit()")
        self.send("wl_surface#32.commit()")
        self.assertEqual(self.trace.marks, {"registry": 1, "toplevel": 2})
        self.send("wl_surface#32.attach(wl_buffer#60, 0, 0)")
        self.send("wl_surface#8.commit()")
        self.send("wl_surface#32.commit()", 4)
        self.assertEqual(self.trace.marks["first_commit"], 4)

    def test_legacy_trace_and_cancelled_attach(self):
        self.separator = "@"
        self.create_window()
        self.send("wl_surface#32.attach(wl_buffer#60, 0, 0)")
        self.send("wl_surface#32.attach(nil, 0, 0)")
        self.send("wl_surface#32.commit()")
        self.assertNotIn("first_commit", self.trace.marks)
        self.send("wl_surface#32.attach(wl_buffer#60, 0, 0)")
        self.send("wl_surface#32.commit()", 5)
        self.assertEqual(self.trace.marks["first_commit"], 5)

    def test_surface_number_reused(self):
        self.create_window()
        self.send("wl_surface#32.attach(wl_buffer#60, 0, 0)")
        self.send("xdg_toplevel#53.destroy()")
        self.send("xdg_surface#52.destroy()")
        self.send("wl_surface#32.destroy()")
        self.send("wl_surface#32.attach(wl_buffer#61, 0, 0)")
        self.send("wl_surface#32.commit()")
        self.assertNotIn("first_commit", self.trace.marks)


if __name__ == "__main__":
    unittest.main()
