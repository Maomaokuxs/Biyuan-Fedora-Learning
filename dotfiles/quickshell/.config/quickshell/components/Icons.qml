pragma Singleton

import QtQuick

// 全局图标源：码点全部取自 waybar 原配置/脚本实测值（见 docs 注释），
// 新增图标先过 fc-list ":charset=XXXX" 再登记，禁止手打字形。
QtObject {
    readonly property string launcher: "\u{F08DB}"
    readonly property string power: "\u23FB"
    readonly property string musicPlaying: "\u{F0386}"
    readonly property string musicPaused: "\u{F03E4}"
    readonly property string prev: "\u{F04AB}"
    readonly property string play: "\u{F040A}"
    readonly property string pause: "\u{F03E4}"
    readonly property string next: "\u{F04AC}"
    readonly property string shuffle: "\u{F049D}"
    readonly property string loopOff: "\u{F0457}"
    readonly property string loopAll: "\u{F0456}"
    readonly property string loopOne: "\u{F0458}"
    readonly property string wallpaper: "\u{F02E9}"
    readonly property string bell: "\u{F009A}"
    readonly property string sliders: "\u{F062E}"
    readonly property string coverFallback: "\u{F075A}"
    readonly property string volMute: "\u{F075F}"
    readonly property string vol0: "\u{F0581}"
    readonly property string volLow: "\u{F057F}"
    readonly property string volHigh: "\u{F057E}"
    readonly property string briLow: "\u{F00DE}"
    readonly property string briMid: "\u{F00DF}"
    readonly property string briHigh: "\u{F00E0}"
    readonly property string cpu: "\u{F035B}"
    readonly property string mem: "\u{F035B}"
    readonly property string net: "\u{F0928}"
    readonly property string btOn: "\u{F00AF}"
    readonly property string btOff: "\u{F00B2}"
    readonly property string bat0: "\u{F008E}"
    readonly property string bat1: "\u{F007B}"
    readonly property string bat2: "\u{F007E}"
    readonly property string bat3: "\u{F0080}"
    readonly property string bat4: "\u{F0079}"
    readonly property string batCharging: "\u{F140B}"
    // 托盘统一字形（2026-11-05 新增，fc-list ":charset=" 已验 JetBrainsMono Nerd Font 均有）：
    readonly property string download: "\u{F01DA}"
    readonly property string clipboard: "\u{F0147}"
    readonly property string keyboard: "\u{F030C}"
    readonly property string video: "\u{F0567}"
}
