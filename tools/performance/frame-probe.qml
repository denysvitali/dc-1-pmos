// Continuously animated Wayland client for frame-pacing.py.
// Arguments after `--`: mode=small|full layers=N warmup_ms=N run_ms=N title=S
// Prints "DC1PROBE mapped" at the first swap and "DC1PROBE result ..." with
// client-side swap intervals (Date.now(), 1 ms resolution) after warm-up.
import QtQuick
import QtQuick.Window

Window {
    id: w
    function arg(key, fallback) {
        var a = Qt.application.arguments;
        for (var i = 0; i < a.length; ++i)
            if (a[i].indexOf(key + "=") === 0) return a[i].substring(key.length + 1);
        return fallback;
    }
    property string mode: arg("mode", "small")
    property int layers: parseInt(arg("layers", "1"))
    property int warmupMs: parseInt(arg("warmup_ms", "1500"))
    property int runMs: parseInt(arg("run_ms", "15000"))
    property double t0: 0
    property var stamps: []

    visible: true
    visibility: mode === "full" ? Window.FullScreen : Window.Windowed
    width: 400; height: 400
    color: "#eae8e3"
    title: arg("title", "dc1-frame-probe")

    onFrameSwapped: {
        var n = Date.now();
        if (t0 === 0) { t0 = n; console.log("DC1PROBE mapped"); done.start(); }
        else if (n - t0 >= warmupMs) stamps.push(n);
    }
    Repeater {
        model: w.layers
        Rectangle {
            width: w.width * 0.9; height: w.height * 0.9
            x: (index * 7) % 40; y: (index * 5) % 40
            color: Qt.rgba(index / 12, index / 12, index / 12, w.layers > 1 ? 0.5 : 1)
        }
    }
    Rectangle {
        width: 80; height: 80; color: "#141312"; y: w.height / 2
        NumberAnimation on x { from: 0; to: w.width - 80; duration: 1000; loops: Animation.Infinite }
    }
    Timer {
        id: done
        interval: w.warmupMs + w.runMs
        onTriggered: {
            var s = w.stamps, d = [];
            for (var i = 1; i < s.length; ++i) d.push(s[i] - s[i - 1]);
            d.sort(function (a, b) { return a - b; });
            var q = function (p) { return d.length ? d[Math.min(d.length - 1, Math.floor(d.length * p))] : -1; };
            var span = s.length > 1 ? (s[s.length - 1] - s[0]) / 1000 : 0;
            console.log("DC1PROBE result mode=" + w.mode + " layers=" + w.layers +
                " size=" + w.width + "x" + w.height + " swaps=" + s.length +
                " swaps_per_s=" + (span ? (d.length / span).toFixed(2) : 0) +
                " p50=" + q(0.5) + " p95=" + q(0.95) + " p99=" + q(0.99) + " max=" + q(1) +
                " gt25=" + d.filter(function (x) { return x > 25; }).length);
            Qt.quit();
        }
    }
}
