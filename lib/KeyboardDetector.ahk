#Requires AutoHotkey v2.0

; ==============================================================================
; KeyboardDetector.ahk — Win32 Raw Input 物理键盘枚举 + 基线白名单 + 插拔防抖检测
; 原理：
;   1. 调用 User32\GetRawInputDeviceList 枚举所有 RIM_TYPEKEYBOARD (dwType = 1) 设备
;   2. 调用 User32\GetRawInputDeviceInfoW (RIDI_DEVICENAME = 0x20000007) 提取设备路径
;      注意：RIDI_DEVICENAME 返回的是 UTF-16 字符数，Buffer 必须分配 charCount * 2 字节！
;   3. 支持「内置环境基线快照 (baseline.conf)」：一键把笔记本内置键盘 + 常插无线鼠标接收器
;      加入基线白名单；此后只要检测到基线之外的新键盘（USB / 蓝牙外接键盘），立即触发自动失效！
; ==============================================================================

NormalizeKeyboardSignature(rawPath) {
    ; 输入示例: \\?\HID#VID_046D&PID_C548&MI_01#8&2d49c6e&0&0000#{884b96c3-...}
    ; 标准化为前两段硬件特征: HID#VID_046D&PID_C548&MI_01 或 ACPI#PNP0303
    clean := Trim(rawPath)
    clean := RegExReplace(clean, "^(\\\\\?\\|\\\?\?\\)", "")
    clean := StrUpper(clean)
    parts := StrSplit(clean, "#")
    if (parts.Length >= 2)
        return parts[1] . "#" . parts[2]
    return clean
}

GuessIsBuiltInByHeuristic(sig) {
    ; 未校准基线时的启发式规则：
    ;   - ACPI#* (标准 PS/2 笔记本内置键盘) -> 内置
    ;   - HID#MSFT* / HID#ITE* / HID#ELAN* / HID#ATK* / HID#SYN* (常见 I2C/热键内置设备) -> 内置
    ;   - ROOT#RDP_KBD* (远程桌面虚拟键盘) -> 忽略(视同内置，不触发外接断联)
    if RegExMatch(sig, "^(ACPI#|ROOT#RDP_KBD|HID#(MSFT|ITE|ELAN|ATK|SYN|LEN|DELL|HPQ|ASUS|ACER))")
        return true
    return false
}

EnumConnectedKeyboards() {
    ; RAWINPUTDEVICELIST 结构体大小：Ptr(hDevice) + UInt(dwType) + 对齐填充 = A_PtrSize * 2 (64位为16字节)
    cbSize := A_PtrSize * 2
    devCount := 0

    res := DllCall("User32\GetRawInputDeviceList", "Ptr", 0, "UInt*", &devCount, "UInt", cbSize, "UInt")
    if (res = 0xFFFFFFFF || devCount = 0)
        return []

    extraCount := devCount + 8
    listBuf := Buffer(extraCount * cbSize, 0)
    actualCount := extraCount
    actualCount := DllCall("User32\GetRawInputDeviceList", "Ptr", listBuf, "UInt*", &actualCount, "UInt", cbSize, "UInt")
    if (actualCount = 0xFFFFFFFF || actualCount = 0)
        return []

    seen := Map()
    devices := []

    Loop actualCount {
        offset := (A_Index - 1) * cbSize
        hDevice := NumGet(listBuf, offset, "Ptr")
        dwType := NumGet(listBuf, offset + A_PtrSize, "UInt")

        ; RIM_TYPEKEYBOARD = 1
        if (dwType != 1)
            continue

        charCount := 0
        DllCall("User32\GetRawInputDeviceInfoW", "Ptr", hDevice, "UInt", 0x20000007, "Ptr", 0, "UInt*", &charCount, "UInt")
        if (charCount = 0)
            continue

        ; 关键：RIDI_DEVICENAME 的 charCount 为宽字符数，每字符 2 字节
        nameBuf := Buffer((charCount + 2) * 2, 0)
        ret := DllCall("User32\GetRawInputDeviceInfoW", "Ptr", hDevice, "UInt", 0x20000007, "Ptr", nameBuf, "UInt*", &charCount, "UInt")
        if (ret = 0xFFFFFFFF || ret = 0)
            continue

        rawPath := StrGet(nameBuf, "UTF-16")
        sig := NormalizeKeyboardSignature(rawPath)
        if (sig = "" || seen.Has(sig))
            continue

        seen[sig] := true
        devices.Push(Map(
            "sig", sig,
            "rawPath", rawPath,
            "heuristicBuiltIn", GuessIsBuiltInByHeuristic(sig)
        ))
    }

    return devices
}

LoadBaselineSet(baselineFile) {
    baseline := Map()
    hasFile := FileExist(baselineFile) ? true : false
    if !hasFile
        return Map("exists", false, "set", baseline)

    content := FileRead(baselineFile, "UTF-8")
    for line in StrSplit(content, "`n", "`r") {
        t := Trim(line)
        if (t = "" || SubStr(t, 1, 1) = "#")
            continue
        baseline[StrUpper(t)] := true
    }
    return Map("exists", true, "set", baseline)
}

SaveBaselineSet(baselineFile, sigArray) {
    f := FileOpen(baselineFile, "w", "UTF-8")
    f.WriteLine("# SmartKeyRemap 内置键盘与白名单设备基线 (UTF-8)")
    f.WriteLine("# 在【未插外接键盘】时校准生成；处于此列表中的设备不会触发「外接键盘自动失效」。")
    f.WriteLine("# 生成时间: " . FormatTime(, "yyyy-MM-dd HH:mm:ss"))
    written := Map()
    for sig in sigArray {
        u := StrUpper(Trim(sig))
        if (u != "" && !written.Has(u)) {
            f.WriteLine(u)
            written[u] := true
        }
    }
    f.Close()
}

EvaluateExternalKeyboardState(baselineFile) {
    devices := EnumConnectedKeyboards()
    blInfo := LoadBaselineSet(baselineFile)
    hasBaseline := blInfo["exists"]
    blSet := blInfo["set"]

    externalDevs := []
    builtInDevs := []

    for dev in devices {
        sig := dev["sig"]
        if RegExMatch(sig, "^ROOT#RDP_KBD") {
            builtInDevs.Push(sig)
            continue
        }

        if hasBaseline {
            if blSet.Has(sig)
                builtInDevs.Push(sig)
            else
                externalDevs.Push(sig)
        } else {
            if dev["heuristicBuiltIn"]
                builtInDevs.Push(sig)
            else
                externalDevs.Push(sig)
        }
    }

    return Map(
        "hasExternal", externalDevs.Length > 0,
        "hasBaseline", hasBaseline,
        "externalList", externalDevs,
        "builtInList", builtInDevs,
        "allDevices", devices
    )
}
