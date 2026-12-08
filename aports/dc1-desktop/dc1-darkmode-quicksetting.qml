// SPDX-License-Identifier: MIT
// Plasma Mobile dark-mode quick setting for the Vellum colour schemes.
// The stock tile hard-codes BreezeLight/BreezeDark; this one switches
// between Vellum (paper) and Vellum Ink. The state is read once at load and
// again each time the action drawer opens.

import QtQuick
import org.kde.plasma.private.mobileshell.quicksettingsplugin as QS
import org.kde.plasma.private.mobileshell.state as MobileShellState
import org.kde.plasma.plasma5support as P5Support

QS.QuickSetting {
    id: root

    property string scheme: ""
    readonly property bool dark: scheme === "VellumInk"

    text: i18nc("@action:button", "Dark Mode")
    status: dark ? i18nc("@info:status", "On") : i18nc("@info:status", "Off")
    icon: "lighttable"
    enabled: dark

    function toggle() {
        const next = dark ? "Vellum" : "VellumInk";
        root.scheme = next;
        runner.run("plasma-apply-colorscheme " + next);
    }

    function refresh() {
        runner.run("kreadconfig6 --file kdeglobals --group General --key ColorScheme");
    }

    P5Support.DataSource {
        id: runner
        engine: "executable"
        connectedSources: []

        function run(cmd) {
            connectSource(cmd);
        }

        onNewData: (sourceName, data) => {
            if (sourceName.startsWith("kreadconfig6") && data["exit code"] === 0) {
                root.scheme = String(data["stdout"]).trim();
            }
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
