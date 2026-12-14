<#
.SYNOPSIS
    Weixin-4.x.x-Toolkit 交互式中文主菜单（由根目录 Weixin-4.x.x-Toolkit.bat 启动）。
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'

$repoRoot    = Split-Path -Parent $PSScriptRoot
$launcherPy  = Join-Path $PSScriptRoot 'weixin_launcher.py'
$togglePs1   = Join-Path $PSScriptRoot 'toggle_update.ps1'
$shortcutPs1 = Join-Path $PSScriptRoot 'manage_shortcuts.ps1'
$runtimeDir  = Join-Path $repoRoot 'runtime'

$ws = New-Object -ComObject WScript.Shell
$userAppData = $env:APPDATA
$userDesktop = $ws.SpecialFolders('Desktop')

function Get-WeixinInstallDirFromUser {
    try {
        $val = (Get-ItemProperty -LiteralPath 'HKCU:\Software\Tencent\Weixin' -Name 'InstallPath' -ErrorAction Stop).InstallPath
        if (-not [string]::IsNullOrWhiteSpace($val)) { return $val.Trim() }
    } catch {}
    foreach ($c in @('C:\Program Files\Tencent\Weixin', 'D:\Program Files\Tencent\Weixin')) {
        if (Test-Path -LiteralPath $c -PathType Container) { return $c }
    }
    return ''
}

function Get-Python64Info {
    $pyCmd = Get-Command python -ErrorAction SilentlyContinue
    if (-not $pyCmd) { return $null }
    $out = & $pyCmd.Source -c "import sys, pathlib; assert sys.maxsize > 2**32; p = pathlib.Path(sys.executable).with_name('pythonw.exe'); print(sys.executable); print(p if p.is_file() else sys.executable)" 2>$null
    if ($LASTEXITCODE -ne 0 -or @($out).Count -lt 2) { return $null }
    return @{ Python = $out[0].Trim(); Pythonw = $out[1].Trim() }
}

function Invoke-ElevatedPs1 {
    param(
        [string]$ScriptPath,
        [hashtable]$NamedArgs,
        [string[]]$SwitchArgs = @()
    )
    New-Item -ItemType Directory -Path $runtimeDir -Force | Out-Null
    $logFile = Join-Path $runtimeDir 'last_elevated.log'
    Remove-Item -LiteralPath $logFile -Force -ErrorAction SilentlyContinue

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('$ErrorActionPreference = "Stop"')
    $lines.Add('$params = @{}')
    foreach ($k in $NamedArgs.Keys) {
        $v = [string]$NamedArgs[$k]
        $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($v))
        $lines.Add("`$params['$k'] = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('$b64'))")
    }
    foreach ($sw in $SwitchArgs) {
        $lines.Add("`$params['$sw'] = `$true")
    }
    $scriptB64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($ScriptPath))
    $logB64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($logFile))
    $lines.Add("`$sp = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('$scriptB64'))")
    $lines.Add("`$lf = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('$logB64'))")
    $lines.Add('try { $out = & $sp @params *>&1; try { $out | Out-File -LiteralPath $lf -Encoding UTF8 } catch { $out | Write-Host }; exit 0 } catch { $err = ($_ | Out-String); try { $err | Out-File -LiteralPath $lf -Encoding UTF8 -Append } catch { Write-Host $err }; exit 1 }')

    $inner = $lines -join "`n"
    $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($inner))

    Write-Host "`n正在请求 Windows 管理员（UAC）权限，请在弹窗中点击“是”..." -ForegroundColor Yellow
    try {
        $proc = Start-Process -FilePath 'powershell.exe' -ArgumentList "-NoProfile -ExecutionPolicy Bypass -EncodedCommand $enc" -Verb RunAs -Wait -PassThru
    } catch {
        Write-Host "已取消管理员授权或提权失败：$($_.Exception.Message)" -ForegroundColor Red
        return $false
    }

    if (Test-Path -LiteralPath $logFile) {
        Get-Content -LiteralPath $logFile -Encoding UTF8 | ForEach-Object { Write-Host $_ }
    }
    if ($proc.ExitCode -ne 0) {
        Write-Host "`n操作执行失败（退出码 $($proc.ExitCode)），请查看上方报错信息。" -ForegroundColor Red
        return $false
    }
    return $true
}

function Do-LaunchAndShortcuts {
    $pyInfo = Get-Python64Info
    if (-not $pyInfo) {
        Write-Host "`n[错误] 未检测到 64 位 Python 3！请先从 https://www.python.org/downloads/ 安装 64 位 Python 并勾选 Add Python to PATH。" -ForegroundColor Red
        return
    }
    $wxDir = Get-WeixinInstallDirFromUser
    $wxExe = if ($wxDir) { Join-Path $wxDir 'Weixin.exe' } else { '' }

    Write-Host "`n步骤 1/2：更新任务栏、桌面与开始菜单微信快捷方式（写入合并 AppID）..." -ForegroundColor Cyan
    try {
        & $shortcutPs1 -Mode Apply -ScopeFilter TaskBar -UserAppData $userAppData -UserDesktop $userDesktop -WeixinExe $wxExe -PythonwPath $pyInfo.Pythonw
    } catch {
        Write-Host "`n更新任务栏快捷方式失败：$($_.Exception.Message)" -ForegroundColor Red
        return
    }
    $ok = Invoke-ElevatedPs1 -ScriptPath $shortcutPs1 -NamedArgs @{
        Mode        = 'Apply'
        ScopeFilter = 'NonTaskBar'
        UserAppData = $userAppData
        UserDesktop = $userDesktop
        WeixinExe   = $wxExe
        PythonwPath = $pyInfo.Pythonw
    }
    if (-not $ok) { return }

    Write-Host "`n步骤 2/2：使用兼容启动器拉起微信并自动修补内存版本号..." -ForegroundColor Cyan
    & $pyInfo.Python $launcherPy
    if ($LASTEXITCODE -eq 0) {
        Write-Host "`n微信已拉起并修补完成！以后直接双击桌面/任务栏/开始菜单的微信图标即可。" -ForegroundColor Green
    } else {
        Write-Host "`n拉起微信失败，请查看 runtime\weixin_launcher.log。" -ForegroundColor Red
    }
}

function Do-BlockUpdate {
    $wxDir = Get-WeixinInstallDirFromUser
    Write-Host "`n提示：精准屏蔽将自动关闭微信，先备份原始权限与原文件，再清空并锁定 5 个更新/弹窗目录及 WeixinUpdate.exe。" -ForegroundColor Cyan
    $ans = Read-Host "是否同时开启强化层（禁止 XPlugin\Plugins 根目录新建未知新插件目录，更防未来复发）？[Y/n，默认 Y]"
    $switches = @('KillWeixin')
    if ([string]::IsNullOrWhiteSpace($ans) -or $ans -match '^(y|yes)$') {
        $switches += 'LockNewPlugins'
    }
    $ok = Invoke-ElevatedPs1 -ScriptPath $togglePs1 -NamedArgs @{
        Mode             = 'Block'
        AppDataRoaming   = $userAppData
        WeixinInstallDir = $wxDir
    } -SwitchArgs $switches
    if ($ok) {
        Write-Host "`n防更新与防弹窗封堵已完成！可随时按 [5] 一键恢复。" -ForegroundColor Green
    }
    return $ok
}

function Do-Status {
    $wxDir = Get-WeixinInstallDirFromUser
    $wxExe = if ($wxDir) { Join-Path $wxDir 'Weixin.exe' } else { '' }
    $pyInfo = Get-Python64Info
    Write-Host "`n================ 当前环境与状态 ================" -ForegroundColor Cyan
    if ($pyInfo) {
        Write-Host "64 位 Python: $($pyInfo.Python)" -ForegroundColor Green
        & $pyInfo.Python $launcherPy --scan
    } else {
        Write-Host "64 位 Python: 未检测到（仅屏蔽更新无需 Python；使用旧版兼容启动需 64 位 Python）" -ForegroundColor Yellow
    }
    Write-Host ""
    & $shortcutPs1 -Mode Status -UserAppData $userAppData -UserDesktop $userDesktop -WeixinExe $wxExe
    Write-Host ""
    & $togglePs1 -Mode Status -AppDataRoaming $userAppData -WeixinInstallDir $wxDir
}

:mainLoop while ($true) {
    Clear-Host
    Write-Host "==========================================================" -ForegroundColor Cyan
    Write-Host "          Weixin-4.x.x-Toolkit  电脑版微信 4.x 工具箱     " -ForegroundColor Cyan
    Write-Host "  解除旧版本登录限制  |  屏蔽自动更新弹窗  |  一键无损还原 " -ForegroundColor DarkCyan
    Write-Host "==========================================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  [1] 解除微信旧版本登录限制（改好桌面/任务栏/开始菜单图标并立即启动）"
    Write-Host "  [2] 屏蔽微信自动更新与弹窗（自动备份原始权限与文件，不影响正常功能）"
    Write-Host "  [3] 懒人全套：先屏蔽更新弹窗，再解除低版本登录限制（推荐）"
    Write-Host "  [4] 查看当前微信版本、图标指向与屏蔽更新状态（只读，不改动电脑）"
    Write-Host "  --------------------------------------------------------" -ForegroundColor DarkGray
    Write-Host "  [5] 一键恢复微信更新功能（按备份还原原权限、原文件并删除防火墙规则）"
    Write-Host "  [6] 一键还原桌面 / 任务栏 / 开始菜单回微信官方原版图标"
    Write-Host "  [0] 退出"
    Write-Host ""
    $choice = (Read-Host "请输入数字编号并回车").Trim()

    switch ($choice) {
        '1' { Do-LaunchAndShortcuts }
        '2' { [void](Do-BlockUpdate) }
        '3' {
            $step1Ok = Do-BlockUpdate
            if ($step1Ok) {
                Write-Host "`n继续配置兼容启动器..." -ForegroundColor Cyan
                Do-LaunchAndShortcuts
            } else {
                Write-Host "`n第 1 步屏蔽更新未完成，已中止后续步骤。" -ForegroundColor Yellow
            }
        }
        '4' { Do-Status }
        '5' {
            $wxDir = Get-WeixinInstallDirFromUser
            $ok = Invoke-ElevatedPs1 -ScriptPath $togglePs1 -NamedArgs @{
                Mode             = 'Restore'
                AppDataRoaming   = $userAppData
                WeixinInstallDir = $wxDir
            } -SwitchArgs @('KillWeixin')
            if ($ok) { Write-Host "`n微信更新功能已按原始基线恢复！" -ForegroundColor Green }
        }
        '6' {
            $wxDir = Get-WeixinInstallDirFromUser
            $wxExe = if ($wxDir) { Join-Path $wxDir 'Weixin.exe' } else { '' }
            $manifestCheck = Join-Path $repoRoot 'backups\shortcuts_backup\manifest.json'
            if (-not (Test-Path -LiteralPath $manifestCheck)) {
                Write-Host "`n未找到快捷方式备份清单（$manifestCheck），无需或无法还原。" -ForegroundColor Yellow
            } else {
                $tbOk = $true
                try {
                    & $shortcutPs1 -Mode Restore -ScopeFilter TaskBar -UserAppData $userAppData -UserDesktop $userDesktop -WeixinExe $wxExe
                } catch {
                    Write-Host "`n还原任务栏快捷方式失败：$($_.Exception.Message)" -ForegroundColor Red
                    $tbOk = $false
                }
                $ok = Invoke-ElevatedPs1 -ScriptPath $shortcutPs1 -NamedArgs @{
                    Mode        = 'Restore'
                    ScopeFilter = 'NonTaskBar'
                    UserAppData = $userAppData
                    UserDesktop = $userDesktop
                    WeixinExe   = $wxExe
                }
                if ($tbOk -and $ok) { Write-Host "`n原版微信快捷方式已全部还原！" -ForegroundColor Green }
            }
        }
        '0' { break mainLoop }
        default { Write-Host "无效选项，请输入 0-6。" -ForegroundColor Yellow }
    }
    Write-Host ""
    Read-Host "按回车键返回主菜单" | Out-Null
}
