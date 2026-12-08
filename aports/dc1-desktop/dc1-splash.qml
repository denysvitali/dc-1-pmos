/*
    SPDX-FileCopyrightText: 2026 DC-1 Alpine
    SPDX-License-Identifier: MIT

    "Vellum" startup splash for Daylight DC-1: flat paper, a small wordmark
    and a 1 px ink hairline that advances with ksplash's stage counter.
    Colours are hard-coded so the splash does not depend on the colour
    scheme or Kirigami being loaded yet.
*/

import QtQuick
import QtQuick.Window

Rectangle {
    id: root

    // Written by ksplashqml: 1 for the first stage, up to `stages` once the
    // shell reports ready. ksplashqml quits on its own afterwards.
    property int stage
    readonly property int stages: 6
    readonly property real progress: Math.max(0, Math.min(1, stage / stages))

    readonly property real unit: Math.min(width, height) / 100
    readonly property real hairline: 1 / Math.max(1, Screen.devicePixelRatio)
    readonly property int wordSize: Math.round(unit * 3.2)
    readonly property real tracking: wordSize * 0.24

    color: "#EAE8E3"

    Item {
        id: content
        anchors.centerIn: parent
        width: Math.round(root.unit * 22)
        height: wordmark.height + root.unit * 3 + track.height
        opacity: root.stage > 0 ? 1 : 0

        Behavior on opacity {
            NumberAnimation { duration: 400; easing.type: Easing.OutQuad }
        }

        Text {
            id: wordmark
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.top
            text: "DC-1"
            textFormat: Text.PlainText
            color: "#141312"
            renderType: Text.NativeRendering
            font.family: "Inter"
            font.weight: Font.DemiBold
            font.pixelSize: root.wordSize
            font.letterSpacing: root.tracking
            // Letter spacing trails the last glyph; shift to keep it centred.
            anchors.horizontalCenterOffset: root.tracking / 2
            Accessible.role: Accessible.StaticText
            Accessible.name: text
        }

        Rectangle {
            id: track
            anchors.top: wordmark.bottom
            anchors.topMargin: Math.round(root.unit * 3)
            width: parent.width
            height: root.hairline
            color: "#C9C7C1"
            antialiasing: false

            Rectangle {
                height: parent.height
                width: parent.width * root.progress
                color: "#141312"
                antialiasing: false

                Behavior on width {
                    NumberAnimation { duration: 450; easing.type: Easing.OutCubic }
                }
            }
        }
    }
}
