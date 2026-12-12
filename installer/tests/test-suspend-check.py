"""Offline DC-1 RTC wake tests. All paths, clocks and suspend requests are fake."""
from contextlib import ExitStack, nullcontext, redirect_stderr
import importlib.util
import io
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

path = Path(__file__).resolve().parents[2] / "tools/power/suspend-check.py"
spec = importlib.util.spec_from_file_location("suspend_check", path)
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)


class WifiTraceTests(unittest.TestCase):
    begin = "device_pm_callback_start: mt7921s mmc1:0001:1, parent: mmc1:0001, bus [resume]"
    end = "device_pm_callback_end: mt7921s mmc1:0001:1, err=-5"

    @staticmethod
    def access(arg, cmd=0, data=0, response=0x1000, size=4):
        return [
            f"mmc_request_start: mmc1: start struct mmc_request[abcd]: cmd_opcode=53 cmd_arg={arg:#x} cmd_flags=0x1b5",
            f"mmc_request_done: mmc1: end struct mmc_request[abcd]: cmd_opcode=53 cmd_err={cmd} "
            f"cmd_resp={response:#x} 0x0 0x0 0x0 bytes_xfered={size} data_err={data} tag=-1",
        ]

    def test_separates_ownership_polls_and_excludes_reset(self):
        write = self.access(0x94000804)
        pcr = self.access(0x14000804)
        mailbox = self.access(0x1402e804)
        for first, second in ((412, 0), (1, 419)):
            trace = ([self.begin.replace("[resume]", "[suspend]")] + mailbox + [self.end, self.begin]
                     + write + pcr * first + mailbox * second + [self.end] + write + pcr * 400)
            result = check.wifi_summary(trace)
            self.assertEqual(result, {"status": "complete", "callback_errno": -5, "whlpcr_write": 1,
                                      "whlpcr_read": first, "d2hrm3r_read": second, "transfer_errors": 0,
                                      "first_error": None})

    def test_transfer_failure_details(self):
        for fault in (dict(cmd=-110), dict(data=-84), dict(response=0x1800), dict(size=0)):
            result = check.wifi_summary([self.begin] + self.access(0x94000804, **fault)
                                        + self.access(0x14000804, data=-5) + [self.end])
            self.assertEqual(result["transfer_errors"], 2)
            self.assertEqual(result["first_error"]["access"], "whlpcr_write")
            self.assertNotIn("abcd", str(result))

    def test_incomplete_or_ambiguous_trace(self):
        start, done = self.access(0x14000804)
        for trace in ([], [self.begin], [self.begin, start, self.end],
                      [self.begin, start, done.replace("abcd", "1234"), self.end],
                      [self.begin, self.end] * 2):
            self.assertEqual(check.wifi_summary(trace), {"status": "incomplete"})

    def test_retained_ownership_needs_a_complete_successful_callback(self):
        # HIF messages still run. A completion without a selected register
        # request must not count as an ownership exchange.
        unrelated = self.access(0x14004004)[1]
        result = check.wifi_summary([self.begin, unrelated, self.end.replace("-5", "0")])
        self.assertEqual(result, {"status": "complete", "callback_errno": 0,
                                  "whlpcr_write": 0, "whlpcr_read": 0, "d2hrm3r_read": 0,
                                  "transfer_errors": 0, "first_error": None})
        self.assertEqual(check.wifi_summary([unrelated]), {"status": "incomplete"})


class SuspendTests(unittest.TestCase):
    def put(self, path, text):
        path = self.root / path
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(str(text))
        return path

    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        self.root = Path(stack.enter_context(tempfile.TemporaryDirectory()))
        self.boot = self.mono = 0
        self.wall = 1797086702
        self.rtc = self.root / "sys/class/rtc/rtc7"
        self.fg = self.root / "sys/class/power_supply/mt6358-fg"
        self.put("sys/firmware/devicetree/base/model", "Daylight Computer DC-1\0")
        self.put("sys/power/mem_sleep", "[s2idle]")
        self.put("sys/power/state", "freeze mem")
        self.put("sys/power/pm_test", "[none] devices")
        self.put("sys/power/pm_wakeup_irq", "151")
        self.put("sys/class/rtc/rtc0/name", "rtc-s35390a 8-0030")
        self.put("sys/class/rtc/rtc0/wakealarm", "untouched")
        self.put(self.rtc / "name", check.PMIC)
        self.put(self.rtc / "range", "[-2208988800,1830297599]")
        self.put(self.rtc / "device/power/wakeup", "enabled")
        self.put(self.rtc / "since_epoch", self.wall)
        self.alarm = self.put(self.rtc / "wakealarm", "")
        # sysfs consumes "0" as a request to clear an alarm.
        original = Path.write_text

        def write(path, data, **kwargs):
            if path == self.alarm and data == "0\n":
                data = ""
            return original(path, data, **kwargs)

        stack.enter_context(patch.object(Path, "write_text", write))
        self.put("sys/class/power_supply/mt6375-charger/online", 0)
        self.put(self.fg / "status", "Discharging")
        self.put(self.fg / "capacity", 70)
        self.put(self.fg / "charge_counter", 5600000)
        self.put(self.fg / "charge_full_design", 8000000)
        self.put("sys/class/drm/card0-DSI-1/dpms", "Off")
        self.put("sys/class/backlight/lcd-backlight/bl_power", 4)
        self.put("sys/class/net/wlan0/carrier", 1)
        self.put("usr/bin/loginctl", "").chmod(0o755)
        for key in check.STATS:
            self.put(f"sys/power/suspend_stats/{key}", 0)
        for pid, name in enumerate(check.SERVICES, 1):
            self.put(f"proc/{pid}/comm", name)
        self.irq(0)
        (self.root / "run").mkdir()
        stack.enter_context(patch.object(check, "ROOT", self.root))
        stack.enter_context(patch.object(check.os, "geteuid", return_value=0))
        stack.enter_context(patch.object(check, "boottime", lambda: self.boot))
        stack.enter_context(patch.object(check.time, "monotonic", lambda: self.mono))
        stack.enter_context(patch.object(check.time, "time", lambda: self.wall + self.boot))
        stack.enter_context(patch.object(check.time, "sleep", self.sleep))
        self.report = stack.enter_context(patch.object(check, "report"))
        self.request = stack.enter_context(patch.object(
            check.subprocess, "run", return_value=subprocess.CompletedProcess([], 0)))
        self.resume = self.success

    def irq(self, count):
        self.put("proc/interrupts",
                 f" CPU0 CPU1\n151: 5 0 mt-eint 137 Level mt6358-irq\n"
                 f"176: {count} 0 mt6358-irq 64 Edge mt6397-rtc\n")

    def success(self):
        self.boot += 30
        self.mono += 3
        self.put("sys/power/suspend_stats/success", 1)
        self.irq(1)
        self.put(self.alarm, "")
        self.drain(1000)

    def drain(self, amount):
        path = self.fg / "charge_counter"
        self.put(path, int(path.read_text()) - amount)

    def sleep(self, seconds):
        self.boot += seconds
        self.mono += seconds
        if seconds == 5:
            self.drain(500)
        if seconds == 0.25 and self.resume:
            self.assertTrue(self.request.called)
            self.assertGreater(int(self.alarm.read_text()), self.wall)
            self.resume()
        self.put(self.rtc / "since_epoch", int(self.wall + self.boot))

    def cli(self, *args):
        with patch.object(check.sys, "argv", ["check", *args]), redirect_stderr(io.StringIO()):
            check.main()

    def test_preflight_only(self):
        with patch.object(check.os, "geteuid", return_value=1000):
            self.cli()
            with self.assertRaisesRegex(RuntimeError, "root"):
                self.cli("--suspend", "30")
            with self.assertRaisesRegex(RuntimeError, "root"):
                self.cli("--awake-alarm", "20")
        self.request.assert_not_called()
        self.assertEqual(self.alarm.read_text(), "")
        self.assertEqual(list((self.root / "run").iterdir()), [])

    def test_preconditions(self):
        for path, value in [
            (self.alarm, "12345"), (self.rtc / "name", "wrong"),
            (self.rtc / "device/power/wakeup", "disabled"),
            (self.rtc / "since_epoch", self.wall + 60),
            (self.rtc / "range", "[0,100]"), (self.fg / "capacity", 29),
            ("sys/power/pm_test", "none [devices]"), ("sys/power/mem_sleep", "s2idle [deep]"),
            ("run/dc1-boot-sync.pending", ""), ("var/lib/dc1/enable-auto-suspend", ""),
            ("var/lib/dc1/local-kernel/pending.json", "{}"), ("sys/class/rtc/rtc2/name", check.PMIC),
        ]:
            with self.subTest(path=path):
                path = self.root / path
                old = path.read_text() if path.exists() else None
                self.put(path, value)
                for mode in ("--suspend", "--awake-alarm"):
                    with self.assertRaises(RuntimeError):
                        self.cli(mode, "30")
                self.assertEqual(self.alarm.read_text(), value if path == self.alarm else "")
                if old is None:
                    path.unlink()
                else:
                    self.put(path, old)
        self.request.assert_not_called()

    def test_matching_clocks_outside_qualified_range(self):
        for stamp in (946684800, 1830297580):
            self.wall = stamp
            self.put(self.rtc / "since_epoch", stamp)
            with self.assertRaisesRegex(RuntimeError, "PMIC range"):
                self.cli("--suspend", "30")
        self.request.assert_not_called()
        self.assertEqual(self.alarm.read_text(), "")

    def test_rtc_lock_contention(self):
        with (self.root / "run/dc1-rtc.lock").open("a") as lock:
            check.fcntl.flock(lock, check.fcntl.LOCK_EX)
            with self.assertRaises(BlockingIOError):
                self.cli("--suspend", "30")
            with self.assertRaises(BlockingIOError):
                self.cli("--awake-alarm", "20")
        self.request.assert_not_called()
        self.assertFalse(self.alarm.read_text())

    def test_invalid_modes_never_arm(self):
        for args in (("9",), ("61",), ("20", "--baseline", "30"),
                     ("20", "--suspend", "30"), ("20", "--compare")):
            with self.subTest(args=args), self.assertRaises(SystemExit) as exc:
                self.cli("--awake-alarm", *args)
            self.assertEqual(exc.exception.code, 2)
        self.request.assert_not_called()
        self.assertEqual(list((self.root / "run").iterdir()), [])

    def test_trace_only_with_explicit_unpaired_suspend(self):
        for args in ((), ("--baseline", "30"), ("--awake-alarm", "20"), ("--suspend", "30", "--compare")):
            with self.assertRaises(SystemExit):
                self.cli("--trace-wifi", *args)
        with self.assertRaises(FileNotFoundError):
            self.cli("--trace-wifi", "--suspend", "30")
        self.request.assert_not_called()
        self.assertFalse(self.alarm.read_text())

    def test_trace_setup_failure_cleans_only_its_instance_before_alarm(self):
        card = self.root / "sys/bus/sdio/devices/mmc1:0001:1"
        self.put(card / "vendor", "0x037a")
        self.put(card / "device", "0x7902")
        (card / "driver").symlink_to("../../drivers/mt7921s")
        (self.root / "sys/class/net/wlan0/device").symlink_to(card)
        folder = self.root / "sys/kernel/tracing/instances"
        folder.mkdir(parents=True)
        original = Path.write_text

        def denied(path, data, **kwargs):
            if path.name == "tracing_on":
                raise PermissionError("tracefs")
            return original(path, data, **kwargs)

        with patch.object(Path, "write_text", denied):
            with self.assertRaisesRegex(PermissionError, "tracefs"):
                self.cli("--trace-wifi", "--suspend", "30")
        self.assertEqual(list(folder.iterdir()), [])
        existing = folder / f"dc1-wifi-{check.os.getpid()}"
        existing.mkdir()
        with self.assertRaises(FileExistsError):
            self.cli("--trace-wifi", "--suspend", "30")
        self.assertTrue(existing.is_dir())
        self.request.assert_not_called()
        self.assertFalse(self.alarm.read_text())

    def test_trace_loss_preserves_wake_report_and_fails_cycle(self):
        trace = self.root / "instance"
        self.put(trace / "per_cpu/cpu0/stats", "overrun: 0\ndropped events: 2\n")
        with patch.object(check, "wifi_trace", return_value=nullcontext(trace)):
            with self.assertRaisesRegex(RuntimeError, "resume checks"):
                self.cli("--trace-wifi", "--suspend", "30")
        result = self.report.call_args.kwargs
        self.assertTrue(result["rtc_wake_ok"])
        self.assertFalse(result["cycle_ok"])
        self.assertEqual(result["wifi_resume"], {"status": "overflow"})
        self.assertFalse(self.alarm.read_text())

    def test_completed_trace_in_cycle_report(self):
        trace = self.root / "instance"
        self.put(trace / "per_cpu/cpu0/stats", "overrun: 0\ndropped events: 0\n")
        self.put(trace / "trace", "\n".join([WifiTraceTests.begin] + WifiTraceTests.access(0x94000804)
                                           + WifiTraceTests.access(0x14000804)
                                           + WifiTraceTests.access(0x1402e804)
                                           + [WifiTraceTests.end.replace("-5", "0")]))
        with patch.object(check, "wifi_trace", return_value=nullcontext(trace)):
            self.cli("--trace-wifi", "--suspend", "30")
        result = self.report.call_args.kwargs
        self.assertTrue(result["cycle_ok"])
        self.assertEqual(result["wifi_resume"]["d2hrm3r_read"], 1)
        self.assertEqual((trace / "tracing_on").read_text(), "0\n")

    def run_awake(self, fault=None):
        self.resume = None
        start = self.boot
        initial = check.interrupts()[1]

        def tick(seconds):
            self.sleep(seconds)
            alarm = self.alarm.read_text()
            if seconds == 1 and fault == "duplicate":
                self.irq(initial + 2)
            if not alarm:
                return
            if fault == "replaced":
                self.put(self.alarm, "12345")
                return
            if fault == "disappeared":
                self.put(self.alarm, "")
                return
            if fault == "missing" or (fault != "early" and self.wall + self.boot < int(alarm)):
                return
            if fault == "intervening sleep":
                self.mono -= 1
            if fault == "suspend counter":
                self.put("sys/power/suspend_stats/fail", 1)
            self.irq(initial + 1)
            if fault != "stuck":
                self.put(self.alarm, "")

        with patch.object(check.time, "sleep", tick):
            try:
                self.cli("--awake-alarm", "20")
            finally:
                self.request.assert_not_called()
                self.assertLess(self.boot - start, 25)
                self.assertEqual(check.read("sys/class/rtc/rtc0/wakealarm"), "untouched")

    def test_one_awake_alarm(self):
        self.irq(42)
        self.run_awake()
        result = self.report.call_args.kwargs
        self.assertTrue(result["awake_alarm_ok"])
        self.assertEqual(result["rtc_irqs"], 1)
        self.assertEqual(result["irq_after_s"], 20)
        self.assertTrue(result["alarm_disarmed"])
        self.assertFalse(self.alarm.read_text())

    def test_ambiguous_awake_result_is_failure(self):
        for fault in ("missing", "early", "duplicate", "stuck", "intervening sleep", "suspend counter"):
            with self.subTest(fault=fault), self.assertRaisesRegex(RuntimeError, "awake alarm check"):
                self.run_awake(fault)
            self.assertFalse(self.report.call_args.kwargs["awake_alarm_ok"])
            self.assertFalse(self.alarm.read_text())

    def test_replaced_alarm_is_never_cleared(self):
        with self.assertRaisesRegex(RuntimeError, "alarm replaced"):
            self.run_awake("replaced")
        self.assertEqual(self.alarm.read_text(), "12345")

    def test_alarm_cancelled_before_deadline(self):
        with self.assertRaisesRegex(RuntimeError, "alarm disappeared"):
            self.run_awake("disappeared")

    def test_baseline_only_never_needs_an_alarm(self):
        self.put(self.alarm, "12345")
        with patch.object(check.os, "geteuid", return_value=1000):
            self.cli("--baseline", "30")
        self.assertEqual(self.report.call_args.kwargs["awake_ma"], 360)
        self.assertEqual(self.alarm.read_text(), "12345")
        self.request.assert_not_called()

    def test_baseline_requires_dark_panel_on_battery(self):
        self.put("sys/class/drm/card0-DSI-1/dpms", "On")
        with self.assertRaisesRegex(RuntimeError, "screen off"):
            self.cli("--suspend", "30", "--compare")
        self.put("sys/class/drm/card0-DSI-1/dpms", "Off")
        self.put("sys/class/power_supply/mt6375-charger/online", 1)
        with self.assertRaisesRegex(RuntimeError, "on battery"):
            self.cli("--suspend", "30", "--compare")
        self.request.assert_not_called()

    def test_async_resume_and_charge_delta(self):
        self.cli("--suspend", "30", "--compare")
        self.request.assert_called_once_with([check.LOGINCTL, "--no-ask-password", "suspend"], timeout=15)
        reports = [call.kwargs for call in self.report.call_args_list]
        self.assertEqual(reports[0]["awake_ma"], 360)
        self.assertEqual(reports[-2]["slept_s"], 27)
        self.assertTrue(reports[-2]["rtc_wake_ok"])
        self.assertTrue(reports[-2]["cycle_ok"])
        self.assertIsNone(reports[-2]["last_resume_error"])
        self.assertEqual(reports[-1]["awake_minus_cycle_ma"], 241)
        self.assertEqual(check.read("sys/class/rtc/rtc0/wakealarm"), "untouched")
        self.assertFalse(self.alarm.read_text())

    def test_swapped_alarm_before_readback(self):
        original = check.read
        def replace(path):
            if path == self.alarm and original(path):
                self.put(path, "123456")
            return original(path)
        with patch.object(check, "read", replace), self.assertRaisesRegex(RuntimeError, "readback"):
            self.cli("--suspend", "30")
        self.request.assert_not_called()
        self.assertEqual(self.alarm.read_text(), "123456")

    def test_rejected_request_clears_only_our_alarm(self):
        self.request.return_value.returncode = 1
        with self.assertRaisesRegex(RuntimeError, "loginctl"):
            self.cli("--suspend", "30")
        self.assertFalse(self.alarm.read_text())

    def test_no_completed_transition(self):
        self.resume = None
        original = self.sleep
        def expire(seconds):
            original(seconds)
            if self.alarm.read_text() and self.wall + self.boot >= int(self.alarm.read_text()):
                self.put(self.alarm, "")
        with patch.object(check.time, "sleep", expire), self.assertRaisesRegex(RuntimeError, "deadline"):
            self.cli("--suspend", "30")
        self.assertLess(self.boot, 50)

    def test_timeout_cannot_disarm_queued_request(self):
        self.request.side_effect = subprocess.TimeoutExpired([], 15)
        with self.assertRaises(subprocess.TimeoutExpired):
            self.cli("--suspend", "30")
        self.assertGreater(int(self.alarm.read_text()), self.wall)

    def test_resume_failure_is_not_success(self):
        def failed():
            self.success()
            self.put("sys/power/suspend_stats/failed_resume", 1)
        self.resume = failed
        with self.assertRaisesRegex(RuntimeError, "resume checks"):
            self.cli("--suspend", "30")
        self.assertFalse(self.report.call_args.kwargs["cycle_ok"])
        self.assertTrue(self.report.call_args.kwargs["rtc_wake_ok"])
        self.assertIsNone(self.report.call_args.kwargs["last_resume_error"])

    def test_wifi_resume_error_survives_reconnection(self):
        def failed():
            self.success()
            self.put("sys/power/suspend_stats/failed_resume", 1)
            self.put("sys/power/suspend_stats/last_failed_step", "resume")
            self.put("sys/power/suspend_stats/last_failed_dev", "mmc1:0001:1")
            dev = self.root / "sys/bus/sdio/devices/mmc1:0001:1"
            dev.mkdir(parents=True)
            (dev / "driver").symlink_to("../../drivers/mt7921s")
            self.put("sys/class/net/wlan0/carrier", 0)

        def reconnect(seconds):
            self.sleep(seconds)
            if seconds == 8:
                self.put("sys/class/net/wlan0/carrier", 1)

        self.resume = failed
        with patch.object(check.time, "sleep", reconnect), self.assertRaisesRegex(
                RuntimeError, "RTC wake confirmed, resume checks failed"):
            self.cli("--suspend", "30", "--compare")
        result = self.report.call_args.kwargs
        self.assertTrue(result["rtc_wake_ok"])
        self.assertFalse(result["cycle_ok"])
        self.assertEqual(result["wifi_carrier"], [True, True])
        self.assertFalse(result["wifi_carrier_at_resume"])
        self.assertEqual(result["last_resume_error"],
                         {"step": "resume", "sdio_device": "mmc1:0001:1", "driver": "mt7921s"})
        self.assertFalse(any("awake_minus_cycle_ma" in c.kwargs for c in self.report.call_args_list))

    def test_stale_failure_is_not_attributed_to_new_cycle(self):
        self.put("sys/power/suspend_stats/failed_resume", 1)
        self.put("sys/power/suspend_stats/last_failed_step", "resume")
        self.put("sys/power/suspend_stats/last_failed_dev", "mmc1:0001:1")
        self.cli("--suspend", "30")
        self.assertTrue(self.report.call_args.kwargs["cycle_ok"])
        self.assertIsNone(self.report.call_args.kwargs["last_resume_error"])

    def test_failure_details_are_optional_and_do_not_echo_arbitrary_device_names(self):
        delta = dict.fromkeys(check.STATS, 0)
        delta["failed_resume_early"] = 1
        self.put("sys/power/suspend_stats/last_failed_step", "resume")
        self.put("sys/power/suspend_stats/last_failed_dev", "mmc1:0001:1")
        self.assertIsNone(check.last_resume_error(delta))
        self.put("sys/power/suspend_stats/last_failed_step", "resume_early")
        self.assertEqual(check.last_resume_error(delta),
                         {"step": "resume_early", "sdio_device": "mmc1:0001:1"})
        self.put("sys/power/suspend_stats/last_failed_dev", "other-device-name")
        self.assertEqual(check.last_resume_error(delta), {"step": "resume_early"})

    def test_wake_path_and_session_continuity(self):
        def failed():
            self.success()
            self.put("sys/power/pm_wakeup_irq", "99")
            self.put("sys/class/net/wlan0/carrier", 0)
            self.put("proc/1/comm", "replaced")
        self.resume = failed
        with self.assertRaisesRegex(RuntimeError, "RTC wake checks"):
            self.cli("--suspend", "30", "--compare")
        result = self.report.call_args.kwargs
        self.assertEqual(result["changed_processes"], ["elogind"])
        self.assertEqual(result["wifi_carrier"], [True, False])
        self.assertNotEqual(result["pmic_irq"], result["wake_irq"])
        self.assertFalse(result["rtc_wake_ok"])
        self.assertFalse(result["cycle_ok"])


if __name__ == "__main__":
    unittest.main()
