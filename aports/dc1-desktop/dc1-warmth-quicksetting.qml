// SPDX-License-Identifier: MIT
// Plasma Mobile quick setting for the DC-1 amber frontlight.
// Tap toggles between cool white and the last warmth (dc1-warmth toggle);
// long-press opens the Frontlight & Warmth slider app. The status is read
// once at load and again each time the action drawer opens, so changes made
// elsewhere show up without polling while the drawer is closed.

import QtQuick
import org.kde.plasma.private.mobileshell.quicksettingsplugin as QS
import org.kde.plasma.private.mobileshell.state as MobileShellState
import org.kde.plasma.plasma5support as P5Support

QS.QuickSetting {
    id: root

    // Percent from dc1-warmth, or -1 when the paired driver is missing.
    property int warmth: -1

    text: i18n("Warm Light")
    icon: "temperature-warm"
    status: warmth < 0 ? i18n("Unavailable")
          : warmth > 0 ? i18n("%1% amber", warmth)
          : i18n("Off")
    enabled: warmth > 0
    settingsCommand: "dc1-frontlight-settings"

    function toggle() {
        runner.run("dc1-warmth toggle");
    }

    function refresh() {
        runner.run("dc1-warmth");
    }

    P5Support.DataSource {
        id: runner
        engine: "executable"
        connectedSources: []

        function run(cmd) {
            connectSource(cmd);
        }

        onNewData: (sourceName, data) => {
            const value = parseInt(String(data["stdout"]).trim(), 10);
            root.warmth = (data["exit code"] === 0 && !isNaN(value)) ? value : -1;
            disconnectSource(sourceName);
        }
    }

    Connections {
        target: MobileShellState.ShellDBusClient

        function onIsActionDrawerOpenChanged() {
            if (MobileShellState.ShellDBusClient.isActionDrawerOpen) {
                root.refresh();
            }
        }
    }

    Component.onCompleted: refresh()
}
