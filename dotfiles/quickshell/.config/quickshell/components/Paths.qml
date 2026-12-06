pragma Singleton

import QtQuick
import Quickshell

// by-mgr 运行时路径（只此一处定义，改路径只改这里；.cache 的路径不在此列）
QtObject {
    id: root

    readonly property string byMgrDir: Quickshell.env("HOME") + "/.config/by-mgr"
    readonly property string configDir: byMgrDir + "/config"
    readonly property string stateDir: byMgrDir + "/state"
    readonly property string dataDir: byMgrDir + "/data"
    readonly property string templatesDir: byMgrDir + "/templates"
    readonly property string paletteModeFile: stateDir + "/palette-mode"
    readonly property string selectedVariantFile: stateDir + "/selected-variant"
    readonly property string defaultPaletteFile: stateDir + "/default-palette.json"
}
