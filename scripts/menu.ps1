<#
.SYNOPSIS
    Weixin-4.x.x-Toolkit v2.0 交互式中文主菜单（由根目录 Weixin-4.x.x-Toolkit.bat 启动）。
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'

$repoRoot    = Split-Path -Parent $PSScriptRoot
$buildPs1    = Join-Path $PSScriptRoot 'build_launcher.ps1'
$togglePs1   = Join-Path $PSScriptRoot 'toggle_update.ps1'
$shortcutPs1 = Join-Path $PSScriptRoot 'manage_shortcuts.ps1'
$runtimeDir  = Join-Path $repoRoot 'runtime'
$launcherExe = Join-Path $runtimeDir 'WeixinLauncher.exe'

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

function Invoke-NativeLauncher {
    param(
        [string]$Arguments = ''
    )
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $launcherExe
    $psi.Arguments = $Arguments
    $psi.WorkingDirectory = $runtimeDir
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = $utf8
    $psi.StandardErrorEncoding = $utf8
    $psi.CreateNoWindow = $true

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    try {
        [void]$proc.Start()
        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $errTask = $proc.StandardError.ReadToEndAsync()
        $proc.WaitForExit()
        $done = [System.Threading.Tasks.Task]::WaitAll(@([System.Threading.Tasks.Task]$outTask, [System.Threading.Tasks.Task]$errTask), 3000)
        return [pscustomobject]@{
            ExitCode = $proc.ExitCode
            StdOut   = if ($done -and $outTask.IsCompleted) { $outTask.GetAwaiter().GetResult() } else { '' }
            StdErr   = if ($done -and $errTask.IsCompleted) { $errTask.GetAwaiter().GetResult() } else { '' }
        }
    } finally {
        $proc.Dispose()
    }
}

function Ensure-NativeLauncher {
    Write-Host "`n正在检查并准备原生 64 位启动器（免装 Python，由系统自带组件本机编译）..." -ForegroundColor Cyan
    try {
        $out = & $buildPs1 -OutputPath $launcherExe
        foreach ($line in @($out)) {
            if (-not [string]::IsNullOrWhiteSpace([string]$line)) {
                Write-Host $line -ForegroundColor Gray
            }
        }
        if (-not (Test-Path -LiteralPath $launcherExe -PathType Leaf)) {
            throw "未生成启动器文件：$launcherExe"
        }
        return $true
    } catch {
        Write-Host "`n[错误] 准备原生启动器失败：$($_.Exception.Message)" -ForegroundColor Red
        return $false
    }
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
    param(
        [switch]$SkipBuild,
        [string]$PrecheckedWxExe = ''
    )
    if (-not $SkipBuild) {
        if (-not (Ensure-NativeLauncher)) { return }
    }

    $wxExe = $PrecheckedWxExe
    if ([string]::IsNullOrWhiteSpace($wxExe)) {
        $wxDir = Get-WeixinInstallDirFromUser
        $wxExe = if ($wxDir) { Join-Path $wxDir 'Weixin.exe' } else { '' }
    }
    if ([string]::IsNullOrWhiteSpace($wxExe) -or -not (Test-Path -LiteralPath $wxExe -PathType Leaf)) {
        Write-Host "`n[错误] 未检测到 PC 微信 4.x（Weixin.exe），请确认已正确安装微信。" -ForegroundColor Red
        return
    }

    $resolvedAppId = ''
    try {
        $resolvedAppId = [string]((& $shortcutPs1 -Mode ResolveAppId -ScopeFilter All -UserAppData $userAppData -UserDesktop $userDesktop -WeixinExe $wxExe) | Select-Object -Last 1)
        if ($null -eq $resolvedAppId) { $resolvedAppId = '' }
        $resolvedAppId = $resolvedAppId.Trim()
    } catch {
        $resolvedAppId = ''
    }

    Write-Host "`n步骤 1/2：更新任务栏、桌面与开始菜单微信快捷方式（写入合并 AppID 与原版场景参数）..." -ForegroundColor Cyan
    try {
        & $shortcutPs1 -Mode Apply -ScopeFilter TaskBar -UserAppData $userAppData -UserDesktop $userDesktop -WeixinExe $wxExe -LauncherExe $launcherExe -TargetAppIdOverride $resolvedAppId
    } catch {
        Write-Host "`n更新任务栏快捷方式失败：$($_.Exception.Message)" -ForegroundColor Red
        return
    }

    $ok = Invoke-ElevatedPs1 -ScriptPath $shortcutPs1 -NamedArgs @{
        Mode                = 'Apply'
        ScopeFilter         = 'NonTaskBar'
        UserAppData         = $userAppData
        UserDesktop         = $userDesktop
        WeixinExe           = $wxExe
        LauncherExe         = $launcherExe
        TargetAppIdOverride = $resolvedAppId
    }
    if (-not $ok) {
        Write-Host "`n[提示] 如你取消了管理员授权，任务栏快捷方式可能已先更新；可重新执行菜单 [1] 完成桌面/开始菜单更新，或按 [6] 一键还原。" -ForegroundColor Yellow
        return
    }

    Write-Host "`n步骤 2/2：使用原生启动器拉起微信并自动修补内存版本号..." -ForegroundColor Cyan
    $res = Invoke-NativeLauncher -Arguments "--exe `"$wxExe`" --scene=desktop"
    if (-not [string]::IsNullOrWhiteSpace($res.StdOut)) {
        Write-Host $res.StdOut.TrimEnd() -ForegroundColor Gray
    }
    if (-not [string]::IsNullOrWhiteSpace($res.StdErr)) {
        Write-Host $res.StdErr.TrimEnd() -ForegroundColor Red
    }
    if ($res.ExitCode -eq 0) {
        Write-Host "`n微信已拉起并修补完成！以后直接双击桌面/任务栏/开始菜单的微信图标即可。" -ForegroundColor Green
    } else {
        Write-Host "`n拉起微信失败（退出码 $($res.ExitCode)），请查看 runtime\weixin_launcher.log。" -ForegroundColor Red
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
    $csc   = Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'

    Write-Host "`n================ 当前环境与状态（只读） ================" -ForegroundColor Cyan
    if (Test-Path -LiteralPath $csc -PathType Leaf) {
        Write-Host "系统 64 位编译器: 就绪 ($csc)" -ForegroundColor Green
    } else {
        Write-Host "系统 64 位编译器: 未找到 ($csc)" -ForegroundColor Red
    }

    if (Test-Path -LiteralPath $launcherExe -PathType Leaf) {
        Write-Host "原生启动器产物  : 已编译 ($launcherExe)" -ForegroundColor Green
        $scanRes = Invoke-NativeLauncher -Arguments '--scan'
        if (-not [string]::IsNullOrWhiteSpace($scanRes.StdOut)) {
            Write-Host $scanRes.StdOut.TrimEnd()
        }
        if (-not [string]::IsNullOrWhiteSpace($scanRes.StdErr)) {
            Write-Host $scanRes.StdErr.TrimEnd() -ForegroundColor Red
        }
    } else {
        Write-Host "原生启动器产物  : 尚未本机编译（执行菜单 [1] 或 [3] 时将自动编译；当前只读模式不写入文件）" -ForegroundColor Yellow
    }
    Write-Host ""
    & $shortcutPs1 -Mode Status -UserAppData $userAppData -UserDesktop $userDesktop -WeixinExe $wxExe
    Write-Host ""
    & $togglePs1 -Mode Status -AppDataRoaming $userAppData -WeixinInstallDir $wxDir
}

:mainLoop while ($true) {
    Clear-Host
    Write-Host "==========================================================" -ForegroundColor Cyan
    Write-Host "       Weixin-4.x.x-Toolkit v2.0  电脑版微信 4.x 工具箱   " -ForegroundColor Cyan
    Write-Host "  免装 Python 原生启动  |  屏蔽更新弹窗  |  一键无损还原  " -ForegroundColor DarkCyan
    Write-Host "==========================================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  [1] 解除微信旧版本登录限制（免装 Python，改好图标并立即启动）"
    Write-Host "  [2] 屏蔽微信自动更新与弹窗（自动备份原始权限与文件，不影响正常功能）"
    Write-Host "  [3] 懒人全套：先屏蔽更新弹窗，再解除低版本登录限制（推荐）"
    Write-Host "  [4] 查看当前微信版本、图标指向与屏蔽更新状态（严格只读，不改动电脑）"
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
            # 先完成微信安装检测与原生启动器本机编译预检，避免任一项失败时已改动微信更新权限
            $preWxDir = Get-WeixinInstallDirFromUser
            $preWxExe = if ($preWxDir) { Join-Path $preWxDir 'Weixin.exe' } else { '' }
            if ([string]::IsNullOrWhiteSpace($preWxExe) -or -not (Test-Path -LiteralPath $preWxExe -PathType Leaf)) {
                Write-Host "`n[错误] 未检测到 PC 微信 4.x（Weixin.exe），已中止全套操作（未改动微信更新权限）。" -ForegroundColor Red
            } elseif (-not (Ensure-NativeLauncher)) {
                Write-Host "`n原生启动器准备未通过，已中止后续操作（未改动微信更新权限）。" -ForegroundColor Yellow
            } else {
                $step1Ok = Do-BlockUpdate
                if ($step1Ok) {
                    Write-Host "`n继续配置原生兼容启动器..." -ForegroundColor Cyan
                    Do-LaunchAndShortcuts -SkipBuild -PrecheckedWxExe $preWxExe
                } else {
                    Write-Host "`n第 1 步屏蔽更新未完成，已中止后续步骤。" -ForegroundColor Yellow
                }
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
