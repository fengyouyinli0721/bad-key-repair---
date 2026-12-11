#Requires AutoHotkey v2.0
#SingleInstance Force
Persistent
InstallKeybdHook
KeyHistory(250)

#Include "%A_ScriptDir%\lib\KeyCatalog.ahk"
#Include "%A_ScriptDir%\lib\ConfigStore.ahk"
#Include "%A_ScriptDir%\lib\KeyboardDetector.ahk"
#Include "%A_ScriptDir%\lib\RemapEngine.ahk"

; ==============================================================================
; SmartKeyRemap.ahk — 笔记本多坏键转移 + 外接键盘插入自动失效工具
; ==============================================================================

global g_SettingsFile := A_ScriptDir . "\settings.conf"
global g_RulesFile    := A_ScriptDir . "\rules.conf"
global g_BaselineFile := A_ScriptDir . "\baseline.conf"

global g_Settings := LoadSettings(g_SettingsFile)
global g_Rules    := LoadRules(g_RulesFile)
global g_LastEval := Map("hasExternal", false, "hasBaseline", false, "externalList", [], "builtInList", [], "allDevices", [])
global g_LastStatusBanner := ""
global g_ActiveToggleHk := ""

; GUI 全局引用
global g_Gui := ""
global g_LblStatus := ""
global g_LblDevices := ""
global g_RadPickTarget := ""
global g_RadPickSource := ""
global g_DdlMode := ""
global g_EdtSource := ""
global g_EdtTarget := ""
global g_EdtNote := ""
global g_LvRules := ""
global g_ChkStartup := ""
global g_UpdatingListView := false

InitApp()

InitApp() {
    SetupTrayMenu()
    RegisterExemptHotkeys()
    ReloadAndApplyRules(false)

    ; 首次启动立刻检测外接键盘状态
    SyncKeyboardState(true)

    ; 监听 Windows 硬件插拔广播 WM_DEVICECHANGE (0x0219)
    OnMessage(0x0219, OnDeviceChange)

    ; 若没有任何已启用规则且带 --gui 参数启动，自动打开可视化面板引导配置
    for arg in A_Args {
        if (arg = "--gui" || arg = "/gui") {
            ShowConfigGui()
            break
        }
    }
}

JoinList(arr, sep := ", ") {
    out := ""
    for i, v in arr
        out .= (i > 1 ? sep : "") . v
    return out
}

OnDeviceChange(wParam, lParam, msg, hwnd) {
    ; DBT_DEVNODES_CHANGED = 0x0007, DBT_DEVICEARRIVAL = 0x8000, DBT_DEVICEREMOVALCOMPLETE = 0x8004
    if (wParam = 0x0007 || wParam = 0x8000 || wParam = 0x8004) {
        ; 两个独立函数引用：分别保证 USB 快速响应(400ms)与蓝牙/扩展坞慢枚举兜底(1500ms)互不覆盖
        SetTimer(SyncKeyboardStateFast, -400)
        SetTimer(SyncKeyboardStateSlow, -1500)
    }
}

SyncKeyboardStateFast() {
    SyncKeyboardState(false)
}

SyncKeyboardStateSlow() {
    SyncKeyboardState(false)
}

SyncKeyboardState(isInitial := false) {
    global g_Settings, g_BaselineFile, g_LastEval, g_LastStatusBanner

    g_LastEval := EvaluateExternalKeyboardState(g_BaselineFile)
    mode := StrLower(Trim(g_Settings["mode"]))

    shouldSuspend := false
    statusText := ""

    if (mode = "force_on") {
        shouldSuspend := false
        statusText := "🟢 强制启用模式 · 坏键转移【生效中】（忽略外接键盘检测）"
    } else if (mode = "force_off") {
        shouldSuspend := true
        statusText := "⚪ 强制停用模式 · 坏键转移【已关闭】"
    } else {
        ; auto 模式
        if g_LastEval["hasExternal"] {
            shouldSuspend := true
            extStr := JoinList(g_LastEval["externalList"], ", ")
            statusText := "🟠 检测到外接键盘 [" . extStr . "] → 脚本【已自动失效】"
        } else {
            shouldSuspend := false
            baseNote := g_LastEval["hasBaseline"] ? "已按基线白名单核验" : "启发式识别(建议点校准基线)"
            statusText := "🟢 未检测到外接键盘（" . baseNote . "）→ 坏键转移【生效中】"
        }
    }

    ; 挂起前先释放所有按下中的层目标键，彻底杜绝插拔瞬间卡键
    if shouldSuspend
        ReleaseAllHeldTargets()

    prevSuspended := A_IsSuspended
    Suspend(shouldSuspend)

    ; 更新托盘图标与悬停提示（Freeze=1 防止内置绿底 S 覆盖自定义状态图标）
    try {
        if shouldSuspend
            TraySetIcon("shell32.dll", 110, 1) ; 橙红禁止/旁路图标
        else
            TraySetIcon("shell32.dll", 145, 1) ; 绿色键盘/就绪图标
    }
    A_IconTip := "SmartKeyRemap`n" . statusText
    UpdateTrayChecks()
    RefreshGuiBanner()

    if (!isInitial && prevSuspended != shouldSuspend && g_Settings["show_toast"] = "1") {
        TrayTip(statusText, "SmartKeyRemap 状态自动切换", 1)
    }
    g_LastStatusBanner := statusText
}

RegisterExemptHotkeys() {
    global g_Settings, g_ActiveToggleHk
    HotIf
    if (g_ActiveToggleHk != "") {
        try Hotkey(g_ActiveToggleHk, "Off")
        g_ActiveToggleHk := ""
    }
    hk := Trim(g_Settings["toggle_hotkey"])
    if (hk != "") {
        try {
            ; "On S" 表示豁免 Suspend，即使外接键盘挂起状态下依然可按快捷键切换模式
            Hotkey(hk, CycleRunMode, "On S")
            g_ActiveToggleHk := hk
        }
    }
}

CycleRunMode(*) {
    global g_Settings, g_SettingsFile
    cur := StrLower(Trim(g_Settings["mode"]))
    nextMode := (cur = "auto") ? "force_on" : (cur = "force_on") ? "force_off" : "auto"
    SetRunMode(nextMode)
}

SetRunMode(newMode, *) {
    global g_Settings, g_SettingsFile
    g_Settings["mode"] := newMode
    SaveSettings(g_SettingsFile, g_Settings)
    SyncKeyboardState(false)
    if (g_Settings["show_toast"] = "1") {
        TrayTip("当前运行模式已切换为：" . newMode, "SmartKeyRemap", 1)
    }
}

ReloadAndApplyRules(showNotice := false) {
    global g_Rules, g_RulesFile, g_Settings, g_SettingsFile
    g_Settings := LoadSettings(g_SettingsFile)
    g_Rules := LoadRules(g_RulesFile)
    RegisterExemptHotkeys()
    errs := ApplyRemapRules(g_Rules, g_Settings)
    SyncKeyboardState(true)
    RefreshRulesListView()
    if (errs.Length > 0) {
        MsgBox("部分改键规则注册失败：`n`n" . JoinList(errs, "`n"), "SmartKeyRemap 规则提示", "Icon!")
    } else if showNotice {
        TrayTip("已成功加载并应用改键规则！", "SmartKeyRemap", 1)
    }
}

CalibrateBaselineAction(*) {
    global g_BaselineFile
    res := MsgBox(
        "请确认当前【已经拔掉/断开外接键盘】（无线鼠标接收器请保持插着，以便一并纳入白名单忽略）。`n`n"
        . "点击「确定」后，当前连接的所有键盘接口将被记录为【内置环境基线】；"
        . "今后只要插入任何新键盘，改键脚本就会立刻自动失效，拔掉后立即恢复！",
        "校准内置键盘环境基线",
        "OKCancel Iconi"
    )
    if (res != "OK")
        return

    devs := EnumConnectedKeyboards()
    sigs := []
    for d in devs
        sigs.Push(d["sig"])

    SaveBaselineSet(g_BaselineFile, sigs)
    SyncKeyboardState(false)
    MsgBox("基线校准完成！共记录 " . sigs.Length . " 个内置/白名单接口：`n`n" . JoinList(sigs, "`n"), "校准成功", "Iconi")
}

ShowDeviceInspector(*) {
    global g_BaselineFile
    eval := EvaluateExternalKeyboardState(g_BaselineFile)
    msg := "【当前系统 RawInput 物理键盘接口清单】`n"
    msg .= "基线文件状态：" . (eval["hasBaseline"] ? "已校准 (baseline.conf)" : "未校准（使用启发式识别）") . "`n`n"
    msg .= "✅ 视为内置 / 忽略白名单 (" . eval["builtInList"].Length . ")：`n"
    msg .= (eval["builtInList"].Length ? "  • " . JoinList(eval["builtInList"], "`n  • ") : "  (无)") . "`n`n"
    msg .= "🔌 视为外接键盘 (" . eval["externalList"].Length . ")：`n"
    msg .= (eval["externalList"].Length ? "  • " . JoinList(eval["externalList"], "`n  • ") : "  (当前未检测到外接键盘)")
    MsgBox(msg, "物理键盘硬件检测详情", "Iconi")
}

SetupTrayMenu() {
    tray := A_TrayMenu
    tray.Delete()
    tray.Add("🎹 打开可视化改键面板 (纯鼠标选坏键)...", ShowConfigGui)
    tray.Default := "🎹 打开可视化改键面板 (纯鼠标选坏键)..."
    tray.Add()
    tray.Add("🤖 模式：自动（插外接键盘即失效）", (*) => SetRunMode("auto"))
    tray.Add("🟢 模式：强制启用改键", (*) => SetRunMode("force_on"))
    tray.Add("⚪ 模式：强制停用改键", (*) => SetRunMode("force_off"))
    tray.Add()
    tray.Add("🎯 校准基线（拔掉外接键盘后点此）...", CalibrateBaselineAction)
    tray.Add("🔍 查看当前识别到的物理键盘设备...", ShowDeviceInspector)
    tray.Add("🔄 重新加载配置文件", (*) => ReloadAndApplyRules(true))
    if !A_IsAdmin
        tray.Add("🛡 以管理员身份重启（兼容比特课堂等提权窗口）", RestartAsAdminAction)
    tray.Add()
    tray.Add("❌ 退出 SmartKeyRemap", (*) => ExitApp())
    UpdateTrayChecks()
}

RestartAsAdminAction(*) {
    try {
        if A_IsCompiled
            Run '*RunAs "' . A_ScriptFullPath . '"'
        else
            Run '*RunAs "' . A_AhkPath . '" "' . A_ScriptFullPath . '"'
        ExitApp()
    } catch {
        MsgBox("已取消管理员授权，将继续以普通权限运行。", "提示", "Iconi")
    }
}

UpdateTrayChecks() {
    global g_Settings
    tray := A_TrayMenu
    mode := StrLower(Trim(g_Settings["mode"]))
    try {
        tray.Uncheck("🤖 模式：自动（插外接键盘即失效）")
        tray.Uncheck("🟢 模式：强制启用改键")
        tray.Uncheck("⚪ 模式：强制停用改键")
        if (mode = "force_on")
            tray.Check("🟢 模式：强制启用改键")
        else if (mode = "force_off")
            tray.Check("⚪ 模式：强制停用改键")
        else
            tray.Check("🤖 模式：自动（插外接键盘即失效）")
    }
}

GetStartupShortcutPath() {
    return A_Startup . "\SmartKeyRemap.lnk"
}

GetStartupApprovalKey() {
    return "HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder"
}

IsStartupEnabled() {
    if !FileExist(GetStartupShortcutPath())
        return false
    ; 快捷方式存在时仍可能被任务管理器或自启管理器禁用。
    approval := RegRead(GetStartupApprovalKey(), "SmartKeyRemap.lnk", "")
    ; AutoHotkey 将 REG_BINARY 返回为十六进制字符串。
    if RegExMatch(approval, "i)^[0-9a-f]{2}")
        return (Integer("0x" . SubStr(approval, 1, 2)) & 1) = 0
    return true
}

SetStartupEnabled(enable) {
    global g_ChkStartup
    lnk := GetStartupShortcutPath()
    try {
        if enable {
            targetExe := A_IsCompiled ? A_ScriptFullPath : A_AhkPath
            args := A_IsCompiled ? "" : ('"' . A_ScriptFullPath . '"')
            FileCreateShortcut(targetExe, lnk, A_ScriptDir, args, "SmartKeyRemap 坏键转移与外接键盘自动旁路")
            ; 显式恢复启用状态；仅重建快捷方式不会清除已有的禁用标记。
            RegWrite("020000000000000000000000", "REG_BINARY", GetStartupApprovalKey(), "SmartKeyRemap.lnk")
        } else {
            if FileExist(lnk)
                FileDelete(lnk)
        }
    } catch as err {
        MsgBox("无法更新开机自启：`n" . err.Message, "SmartKeyRemap 自启设置", "Icon!")
    }
    if IsObject(g_ChkStartup)
        g_ChkStartup.Value := IsStartupEnabled() ? 1 : 0
}

; ==============================================================================
; 可视化全鼠标点选改键面板（解决坏键按不出来无法录制的痛点）
; ==============================================================================

MakeVirtualKeyHandler(ahkKey) {
    fn(*) {
        global g_RadPickTarget, g_RadPickSource, g_EdtTarget, g_EdtSource
        if g_RadPickTarget.Value {
            g_EdtTarget.Value := ahkKey
            ; 点完坏键自动切到「点选触发好键」，两次点击即可配好一对！
            g_RadPickSource.Value := 1
        } else {
            g_EdtSource.Value := ahkKey
        }
    }
    return fn
}

ShowConfigGui(*) {
    global g_Gui, g_LblStatus, g_LblDevices, g_RadPickTarget, g_RadPickSource
    global g_DdlMode, g_EdtSource, g_EdtTarget, g_EdtNote, g_LvRules, g_ChkStartup, g_Settings

    if IsObject(g_Gui) {
        try {
            RefreshGuiBanner()
            RefreshRulesListView()
            g_ChkStartup.Value := IsStartupEnabled() ? 1 : 0
            g_Gui.Show()
            return
        }
    }

    g_Gui := Gui("", "SmartKeyRemap — 键盘坏键转移 & 外接键盘自动失效控制台")
    g_Gui.SetFont("s9", "Microsoft YaHei UI")
    g_Gui.OnEvent("Close", (*) => g_Gui.Hide())

    ; --- 1. 顶部实时状态与外接键盘控制区 ---
    g_Gui.Add("GroupBox", "x14 y10 w892 h92", "🔌 外接键盘智能旁路状态（插入外接键盘自动失效，拔出自动恢复）")
    g_Gui.SetFont("s10 Bold", "Microsoft YaHei UI")
    g_LblStatus := g_Gui.Add("Text", "x28 y32 w860 h22", "正在读取状态...")
    g_Gui.SetFont("s9 Norm", "Microsoft YaHei UI")
    g_LblDevices := g_Gui.Add("Text", "x28 y56 w480 h36 c555555", "")

    btnAuto := g_Gui.Add("Button", "x518 y56 w95 h28", "自动模式")
    btnAuto.OnEvent("Click", (*) => SetRunMode("auto"))

    btnForceOn := g_Gui.Add("Button", "x618 y56 w82 h28", "强制启用")
    btnForceOn.OnEvent("Click", (*) => SetRunMode("force_on"))

    btnForceOff := g_Gui.Add("Button", "x705 y56 w82 h28", "强制停用")
    btnForceOff.OnEvent("Click", (*) => SetRunMode("force_off"))

    btnCalib := g_Gui.Add("Button", "x792 y56 w102 h28", "🎯 校准内置基线")
    btnCalib.OnEvent("Click", CalibrateBaselineAction)

    ; --- 2. 中部虚拟全键盘点选面板 ---
    g_Gui.Add("GroupBox", "x14 y110 w892 h246", "🖱️ 第一步：用鼠标在下方虚拟键盘点选【失灵坏键】与【替代好键】（无需敲击坏键！）")

    g_RadPickTarget := g_Gui.Add("Radio", "x28 y132 w250 h22 Checked", "① 当前点击填入：【目标坏键（失灵键）】")
    g_RadPickSource := g_Gui.Add("Radio", "x290 y132 w250 h22", "② 当前点击填入：【触发好键（替代键）】")
    btnDevInfo := g_Gui.Add("Button", "x756 y128 w138 h24", "🔍 查看键盘硬件ID")
    btnDevInfo.OnEvent("Click", ShowDeviceInspector)

    g_Gui.SetFont("s8", "Microsoft YaHei UI")
    rows := GetVisualKeyboardRows()
    unitW := 46
    gapX := 3
    rowH := 28
    startY := 160

    for rIdx, row in rows {
        curX := 24
        curY := startY + (rIdx - 1) * (rowH + 4)
        for _, keyDef in row {
            ahkKey := keyDef[1]
            dispLabel := keyDef[2]
            wMult := keyDef[3]
            btnW := Round(unitW * wMult)
            if (ahkKey != "") {
                b := g_Gui.Add("Button", Format("x{} y{} w{} h{}", curX, curY, btnW, rowH), dispLabel)
                b.OnEvent("Click", MakeVirtualKeyHandler(ahkKey))
            }
            curX += btnW + gapX
        }
    }
    g_Gui.SetFont("s9", "Microsoft YaHei UI")

    ; --- 3. 规则录入栏 ---
    g_Gui.Add("GroupBox", "x14 y364 w892 h74", "➕ 第二步：选择转移方式并添加（当前组合层主键为「" . g_Settings["layer_key"] . "」，不牺牲好键！）")

    g_Gui.Add("Text", "x28 y392 w42 h22", "模式:")
    g_DdlMode := g_Gui.Add("DropDownList", "x68 y388 w255 Choose1", [
        "layer (按住 " . g_Settings["layer_key"] . " + 好键 → 坏键)",
        "single (闲置单键直接顶替坏键)",
        "combo (自定义修饰符如 >!q → 坏键)"
    ])

    g_Gui.Add("Text", "x334 y392 w60 h22", "触发好键:")
    g_EdtSource := g_Gui.Add("Edit", "x394 y388 w95 h24", "")

    g_Gui.Add("Text", "x498 y392 w72 h22", "→ 目标坏键:")
    g_EdtTarget := g_Gui.Add("Edit", "x570 y388 w95 h24", "")

    g_Gui.Add("Text", "x674 y392 w36 h22", "备注:")
    g_EdtNote := g_Gui.Add("Edit", "x710 y388 w95 h24", "")

    btnAdd := g_Gui.Add("Button", "x812 y386 w84 h28 Default", "添加并生效")
    btnAdd.OnEvent("Click", OnAddRuleClick)

    ; --- 4. 规则列表区 ---
    g_Gui.Add("GroupBox", "x14 y446 w892 h225", "📋 已配置的坏键转移规则（勾选立即启用/停用，可随时增删）")
    g_LvRules := g_Gui.Add("ListView", "x26 y468 w868 h156 Checked Grid -Multi", ["状态", "模式", "触发好键 (Source)", "目标坏键 (Target)", "说明备注"])
    g_LvRules.ModifyCol(1, 65)
    g_LvRules.ModifyCol(2, 95)
    g_LvRules.ModifyCol(3, 145)
    g_LvRules.ModifyCol(4, 145)
    g_LvRules.ModifyCol(5, 390)
    g_LvRules.OnEvent("ItemCheck", OnRuleItemCheck)

    btnDel := g_Gui.Add("Button", "x26 y632 w115 h28", "🗑 删除选中规则")
    btnDel.OnEvent("Click", OnDeleteRuleClick)

    btnEnableAll := g_Gui.Add("Button", "x150 y632 w105 h28", "✅ 全部勾选")
    btnEnableAll.OnEvent("Click", (*) => ToggleAllRules(true))

    btnDisableAll := g_Gui.Add("Button", "x264 y632 w105 h28", "⬜ 全部取消")
    btnDisableAll.OnEvent("Click", (*) => ToggleAllRules(false))

    g_ChkStartup := g_Gui.Add("CheckBox", "x390 y636 w160 h22" . (IsStartupEnabled() ? " Checked" : ""), "开机自动后台运行")
    g_ChkStartup.OnEvent("Click", (*) => SetStartupEnabled(g_ChkStartup.Value = 1))

    g_Gui.Add("Text", "x565 y638 w330 h22 c666666 Right", "紧急切换快捷键: " . g_Settings["toggle_hotkey"] . "  |  关闭窗口最小化到托盘")

    RefreshGuiBanner()
    RefreshRulesListView()
    g_Gui.Show("w920 h684")
}

RefreshGuiBanner() {
    global g_Gui, g_LblStatus, g_LblDevices, g_LastEval, g_Settings
    if !IsObject(g_Gui)
        return
    try {
        mode := StrLower(Trim(g_Settings["mode"]))
        if A_IsSuspended
            g_LblStatus.SetFont("cC05621")
        else
            g_LblStatus.SetFont("c1E7E34")

        statusStr := (A_IsSuspended ? "【当前已自动失效 / 挂起】" : "【当前坏键转移生效中】")
        statusStr .= "  运行模式: " . mode
        if g_LastEval["hasExternal"]
            statusStr .= "  |  检测到外接键盘: " . JoinList(g_LastEval["externalList"], ", ")
        else
            statusStr .= "  |  当前无外接键盘"
        g_LblStatus.Value := statusStr

        devSummary := "识别到内置/白名单接口 " . g_LastEval["builtInList"].Length . " 个，外接键盘接口 " . g_LastEval["externalList"].Length . " 个。"
        if !g_LastEval["hasBaseline"]
            devSummary .= "`n提示：首次使用建议拔掉外接键盘后点击右侧「校准内置基线」，可彻底排除无线鼠标接收器干扰。"
        g_LblDevices.Value := devSummary
    }
}

RefreshRulesListView() {
    global g_LvRules, g_Rules, g_Settings, g_UpdatingListView
    if !IsObject(g_LvRules)
        return
    g_UpdatingListView := true
    try {
        g_LvRules.Delete()
        for r in g_Rules {
            modeCode := r["mode"]
            modeDisp := (modeCode = "layer") ? ("层:" . g_Settings["layer_key"]) : (modeCode = "single") ? "单键直替" : "组合键"
            opts := r["enabled"] ? "Check" : ""
            g_LvRules.Add(opts, r["enabled"] ? "启用" : "未启用", modeDisp, r["source"], r["target"], r["note"])
        }
    } finally {
        g_UpdatingListView := false
    }
}

OnAddRuleClick(*) {
    global g_DdlMode, g_EdtSource, g_EdtTarget, g_EdtNote, g_Rules, g_RulesFile, g_Settings, g_RadPickTarget

    src := Trim(g_EdtSource.Value)
    dst := Trim(g_EdtTarget.Value)
    if (src = "" || dst = "") {
        MsgBox("请先填入（或在虚拟键盘点选）【触发好键】与【目标坏键】！", "提示", "Icon!")
        return
    }
    if (StrLower(src) = StrLower(dst) && g_DdlMode.Value = 2) {
        MsgBox("单键直替模式下，触发好键与目标坏键不能是同一个键！", "提示", "Icon!")
        return
    }
    if (g_DdlMode.Value = 1 && IsConfiguredLayerKey(src, ParseLayerKeys(g_Settings["layer_key"]))) {
        MsgBox("组合层模式下，触发好键不能与层修饰键 (" . g_Settings["layer_key"] . ") 相同！请选择其他好键。", "提示", "Icon!")
        return
    }

    modeIdx := g_DdlMode.Value
    modeStr := (modeIdx = 1) ? "layer" : (modeIdx = 2) ? "single" : "combo"
    note := Trim(g_EdtNote.Value)
    if (note = "") {
        if (modeStr = "layer")
            note := "按住 " . g_Settings["layer_key"] . " + " . src . " 输出 " . dst
        else if (modeStr = "single")
            note := "用 " . src . " 直接顶替坏键 " . dst
        else
            note := "组合键 " . src . " 输出 " . dst
    }

    ; 若已存在相同 mode + source 的规则，直接原地更新覆盖，避免产生重复行弹窗
    updatedExisting := false
    for existing in g_Rules {
        if (StrLower(Trim(existing["mode"])) = modeStr && StrLower(Trim(existing["source"])) = StrLower(src)) {
            existing["enabled"] := true
            existing["target"] := dst
            existing["note"] := note
            updatedExisting := true
            break
        }
    }
    if !updatedExisting {
        g_Rules.Push(Map(
            "enabled", true,
            "mode", modeStr,
            "source", src,
            "target", dst,
            "note", note
        ))
    }

    SaveRules(g_RulesFile, g_Rules)
    errs := ApplyRemapRules(g_Rules, g_Settings)
    SyncKeyboardState(true)
    RefreshRulesListView()

    g_EdtSource.Value := ""
    g_EdtTarget.Value := ""
    g_EdtNote.Value := ""
    g_RadPickTarget.Value := 1

    if (errs.Length > 0)
        MsgBox("规则已保存，但热键注册提示：`n" . JoinList(errs, "`n"), "提示", "Icon!")
}

OnRuleItemCheck(ctrl, itemIdx, checked) {
    global g_Rules, g_RulesFile, g_Settings, g_UpdatingListView
    if g_UpdatingListView
        return
    if (itemIdx < 1 || itemIdx > g_Rules.Length)
        return
    g_Rules[itemIdx]["enabled"] := (checked = 1)
    ctrl.Modify(itemIdx, "", (checked = 1) ? "启用" : "未启用")
    SaveRules(g_RulesFile, g_Rules)
    ApplyRemapRules(g_Rules, g_Settings)
    SyncKeyboardState(true)
}

OnDeleteRuleClick(*) {
    global g_LvRules, g_Rules, g_RulesFile, g_Settings
    row := g_LvRules.GetNext(0)
    if (row = 0) {
        MsgBox("请先在列表中点击选中要删除的一行规则。", "提示", "Iconi")
        return
    }
    g_Rules.RemoveAt(row)
    SaveRules(g_RulesFile, g_Rules)
    ApplyRemapRules(g_Rules, g_Settings)
    SyncKeyboardState(true)
    RefreshRulesListView()
}

ToggleAllRules(enableState) {
    global g_Rules, g_RulesFile, g_Settings
    for r in g_Rules
        r["enabled"] := enableState
    SaveRules(g_RulesFile, g_Rules)
    ApplyRemapRules(g_Rules, g_Settings)
    SyncKeyboardState(true)
    RefreshRulesListView()
}
