<#
.SYNOPSIS
    Weixin-4.x.x-Toolkit - PC 微信 4.x 精准防更新/防弹窗与基线还原脚本。

.DESCRIPTION
    - Block 模式：在不改动源权限前提下，先只读完整备份原始 DACL（SDDL）与将被清理的目录内容，
      原子落盘 baseline_backup.json（已有基线绝不覆盖）；随后清空并锁定 5 个更新/弹窗目录，
      禁止安装目录内 WeixinUpdate.exe 执行并添加防火墙出站拦截；可选 -LockNewPlugins 禁止
      XPlugin\Plugins 根目录新建未知顶级子目录（不继承至已有正常插件）。
    - Restore 模式：按基线备份恢复已删文件与目标目录/EXE 的原始 DACL，并删除本工具创建的防火墙规则。
    - Status 模式：只读检查各目标 ACL 状态与防火墙规则状态（无需管理员权限）。
#>

param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('Block', 'Restore', 'Status')]
    [string]$Mode,

    [switch]$LockNewPlugins,
    [switch]$KillWeixin,

    [string]$AppDataRoaming = '',
    [string]$WeixinInstallDir = '',
    [string]$BackupRoot = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$USERS_SID = '*S-1-5-32-545'
$FW_RULE_PREFIX = 'Weixin4xToolkit_Block_WeixinUpdate_'

$repoRoot = Split-Path -Parent $PSScriptRoot

if ([string]::IsNullOrWhiteSpace($AppDataRoaming)) {
    $AppDataRoaming = $env:APPDATA
}
if ([string]::IsNullOrWhiteSpace($BackupRoot)) {
    $BackupRoot = Join-Path $repoRoot 'backups\update_backup'
}
if ([string]::IsNullOrWhiteSpace($WeixinInstallDir)) {
    try {
        $regVal = (Get-ItemProperty -LiteralPath 'HKCU:\Software\Tencent\Weixin' -Name 'InstallPath' -ErrorAction Stop).InstallPath
        if (-not [string]::IsNullOrWhiteSpace($regVal)) {
            $WeixinInstallDir = $regVal.Trim()
        }
    } catch {}
    if ([string]::IsNullOrWhiteSpace($WeixinInstallDir)) {
        foreach ($cand in @('C:\Program Files\Tencent\Weixin', 'D:\Program Files\Tencent\Weixin')) {
            if (Test-Path -LiteralPath $cand -PathType Container) {
                $WeixinInstallDir = $cand
                break
            }
        }
    }
}

$xwechatRoot = Join-Path $AppDataRoaming 'Tencent\xwechat'
$pluginsRoot = Join-Path $xwechatRoot 'XPlugin\Plugins'
$baselineFile = Join-Path $BackupRoot 'baseline_backup.json'
$baselineTmp  = Join-Path $BackupRoot 'baseline_backup.json.tmp'
$filesBackupDir = Join-Path $BackupRoot 'files'

$updateDirs = @(
    @{ Key = 'update';          Path = (Join-Path $xwechatRoot 'update') },
    @{ Key = 'UpdateNotify';    Path = (Join-Path $pluginsRoot 'UpdateNotify') },
    @{ Key = 'WeixinUpdate';    Path = (Join-Path $pluginsRoot 'WeixinUpdate') },
    @{ Key = 'WeixinUpdateNew'; Path = (Join-Path $pluginsRoot 'WeixinUpdateNew') },
    @{ Key = 'CourgettePatch';  Path = (Join-Path $pluginsRoot 'CourgettePatch') }
)

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p = New-Object Security.Principal.WindowsPrincipal($id)
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Invoke-IcaclsChecked {
    param([string[]]$Arguments)
    $out = & icacls.exe @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "icacls 失败 (exit=$LASTEXITCODE): icacls $($Arguments -join ' ')`n$($out -join "`n")"
    }
    return ($out -join "`n")
}

function Get-WeixinUpdateExes {
    $found = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($WeixinInstallDir) -and (Test-Path -LiteralPath $WeixinInstallDir)) {
        $rootExe = Join-Path $WeixinInstallDir 'WeixinUpdate.exe'
        if (Test-Path -LiteralPath $rootExe -PathType Leaf) {
            $found.Add($rootExe)
        }
        $subExes = Get-ChildItem -LiteralPath $WeixinInstallDir -Directory -ErrorAction SilentlyContinue |
            ForEach-Object { Join-Path $_.FullName 'WeixinUpdate.exe' } |
            Where-Object { Test-Path -LiteralPath $_ -PathType Leaf }
        foreach ($e in $subExes) {
            if (-not $found.Contains($e)) { $found.Add($e) }
        }
    }
    return @($found)
}

function Ensure-WeixinStopped {
    $procNames = @('Weixin', 'WeixinUpdate', 'WeChatUpdate', 'courgette')
    $running = @(Get-Process -Name $procNames -ErrorAction SilentlyContinue)
    if ($running.Count -eq 0) {
        return
    }
    if (-not $KillWeixin) {
        $list = ($running | ForEach-Object { "$($_.ProcessName)(PID=$($_.Id))" }) -join ', '
        throw "检测到微信相关进程仍在运行：$list。请先完全退出微信，或传入 -KillWeixin 自动关闭。"
    }
    Write-Output "正在关闭运行中的微信进程..."
    foreach ($p in $running) {
        try { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } catch {}
    }
    $deadline = (Get-Date).AddSeconds(10)
    while ((Get-Date) -lt $deadline) {
        $still = @(Get-Process -Name $procNames -ErrorAction SilentlyContinue)
        if ($still.Count -eq 0) {
            Start-Sleep -Milliseconds 300
            Write-Output "微信相关进程已全部退出。"
            return
        }
        Start-Sleep -Milliseconds 200
    }
    $rem = (@(Get-Process -Name $procNames -ErrorAction SilentlyContinue) | ForEach-Object { "$($_.ProcessName)($($_.Id))" }) -join ', '
    throw "等待微信进程退出超时，仍有残留进程：$rem"
}

function Get-PathSddl {
    param([string]$LiteralPath)
    return (Get-Acl -LiteralPath $LiteralPath).Sddl
}

function Restore-PathDaclFromSddl {
    param(
        [string]$LiteralPath,
        [string]$Sddl,
        [bool]$IsDirectory
    )
    if (-not (Test-Path -LiteralPath $LiteralPath)) {
        return
    }
    $sec = if ($IsDirectory) {
        New-Object System.Security.AccessControl.DirectorySecurity
    } else {
        New-Object System.Security.AccessControl.FileSecurity
    }
    $sec.SetSecurityDescriptorSddlForm($Sddl, [System.Security.AccessControl.AccessControlSections]::Access)
    Set-Acl -LiteralPath $LiteralPath -AclObject $sec
}

function Save-BaselineIfMissing {
    param([string[]]$ExePaths)

    New-Item -ItemType Directory -Path $BackupRoot -Force | Out-Null

    if (Test-Path -LiteralPath $baselineFile) {
        $existing = Get-Content -LiteralPath $baselineFile -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($existing -and $existing.Complete -eq $true) {
            Write-Output "检测到已完成的原始基线备份，保留不覆盖：$baselineFile"
            return
        }
        throw "检测到不完整的基线备份文件 $baselineFile，请检查或手动删除后重试。"
    }

    Write-Output "首次运行，正在只读创建原始权限与文件基线备份：$BackupRoot"
    $stageFilesDir = Join-Path $BackupRoot 'files_staging'
    if (Test-Path -LiteralPath $stageFilesDir) {
        Remove-Item -LiteralPath $stageFilesDir -Recurse -Force
    }
    New-Item -ItemType Directory -Path $stageFilesDir -Force | Out-Null

    $entries = New-Object System.Collections.Generic.List[object]

    try {
        $pluginsExisted = Test-Path -LiteralPath $pluginsRoot -PathType Container
        $entries.Add([ordered]@{
            Key = 'PluginsRoot'
            Path = $pluginsRoot
            IsDirectory = $true
            Existed = $pluginsExisted
            Sddl = $(if ($pluginsExisted) { Get-PathSddl -LiteralPath $pluginsRoot } else { $null })
            HasBackedUpFiles = $false
        })

        foreach ($d in $updateDirs) {
            $p = $d.Path
            $existed = Test-Path -LiteralPath $p -PathType Container
            $sddl = $null
            $hasFiles = $false

            if ($existed) {
                $sddl = Get-PathSddl -LiteralPath $p
                $destSub = Join-Path $stageFilesDir $d.Key
                $items = @(Get-ChildItem -LiteralPath $p -Force)
                if ($items.Count -gt 0) {
                    New-Item -ItemType Directory -Path $destSub -Force | Out-Null
                    foreach ($it in $items) {
                        Copy-Item -LiteralPath $it.FullName -Destination $destSub -Recurse -Force
                    }
                    $hasFiles = $true
                }
            }
            $entries.Add([ordered]@{
                Key = $d.Key
                Path = $p
                IsDirectory = $true
                Existed = $existed
                Sddl = $sddl
                HasBackedUpFiles = $hasFiles
            })
        }

        $idx = 0
        foreach ($exe in $ExePaths) {
            $entries.Add([ordered]@{
                Key = "WeixinUpdateExe_$idx"
                Path = $exe
                IsDirectory = $false
                Existed = $true
                Sddl = (Get-PathSddl -LiteralPath $exe)
                HasBackedUpFiles = $false
            })
            $idx++
        }

        if (Test-Path -LiteralPath $filesBackupDir) {
            Remove-Item -LiteralPath $filesBackupDir -Recurse -Force
        }
        Move-Item -LiteralPath $stageFilesDir -Destination $filesBackupDir -Force

        $payload = [ordered]@{
            Complete = $true
            CreatedAt = (Get-Date).ToString('o')
            AppDataRoaming = $AppDataRoaming
            WeixinInstallDir = $WeixinInstallDir
            Entries = $entries
        }
        $utf8 = [System.Text.UTF8Encoding]::new($false)
        [System.IO.File]::WriteAllText($baselineTmp, ($payload | ConvertTo-Json -Depth 6), $utf8)
        Move-Item -LiteralPath $baselineTmp -Destination $baselineFile -Force
        Write-Output "基线备份完成：$baselineFile"
    } catch {
        Remove-Item -LiteralPath $baselineTmp -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $stageFilesDir -Recurse -Force -ErrorAction SilentlyContinue
        if (-not (Test-Path -LiteralPath $baselineFile)) {
            Remove-Item -LiteralPath $filesBackupDir -Recurse -Force -ErrorAction SilentlyContinue
        }
        throw
    }
}

function Clear-DirectoryContents {
    param([string]$DirPath)
    if (-not (Test-Path -LiteralPath $DirPath -PathType Container)) {
        return
    }
    Invoke-IcaclsChecked @($DirPath, '/remove:d', $USERS_SID, '/T', '/C') | Out-Null
    $children = @(Get-ChildItem -LiteralPath $DirPath -Force -ErrorAction SilentlyContinue)
    foreach ($c in $children) {
        Remove-Item -LiteralPath $c.FullName -Recurse -Force
    }
}

function Invoke-Block {
    if (-not (Test-IsAdmin)) {
        throw "Block 模式需要管理员权限。请通过主菜单或管理员 PowerShell 运行。"
    }
    Ensure-WeixinStopped

    if (-not (Test-Path -LiteralPath $xwechatRoot -PathType Container)) {
        throw "未找到微信 4.x 数据目录：$xwechatRoot（请确认已安装并启动过至少一次微信 4.x）。"
    }

    $exePaths = @(Get-WeixinUpdateExes)
    Save-BaselineIfMissing -ExePaths $exePaths

    if (-not (Test-Path -LiteralPath $pluginsRoot -PathType Container)) {
        New-Item -ItemType Directory -Path $pluginsRoot -Force | Out-Null
    }
    Invoke-IcaclsChecked @($pluginsRoot, '/remove:d', $USERS_SID) | Out-Null

    foreach ($d in $updateDirs) {
        $p = $d.Path
        if (-not (Test-Path -LiteralPath $p -PathType Container)) {
            New-Item -ItemType Directory -Path $p -Force | Out-Null
        }
        Clear-DirectoryContents -DirPath $p
        Invoke-IcaclsChecked @($p, '/deny', "${USERS_SID}:(OI)(CI)(W,D,X,DC)") | Out-Null
        Write-Output "[已锁定目录] $p"
    }

    Get-NetFirewallRule -DisplayName "$FW_RULE_PREFIX*" -ErrorAction SilentlyContinue | Remove-NetFirewallRule -ErrorAction SilentlyContinue
    $fwIdx = 0
    foreach ($exe in $exePaths) {
        Invoke-IcaclsChecked @($exe, '/remove:d', $USERS_SID) | Out-Null
        Invoke-IcaclsChecked @($exe, '/deny', "${USERS_SID}:(X)") | Out-Null
        $ruleName = "${FW_RULE_PREFIX}${fwIdx}"
        New-NetFirewallRule `
            -DisplayName $ruleName `
            -Direction Outbound `
            -Action Block `
            -Program $exe `
            -Profile Any `
            -Enabled True `
            -Description 'Weixin-4.x.x-Toolkit: 阻止 WeixinUpdate.exe 联网更新' | Out-Null
        Write-Output "[已锁定更新程序 + 防火墙] $exe (规则: $ruleName)"
        $fwIdx++
    }

    if ($LockNewPlugins) {
        Invoke-IcaclsChecked @($pluginsRoot, '/deny', "${USERS_SID}:(WD,AD)") | Out-Null
        Write-Output "[已启用强化层] 禁止在 $pluginsRoot 根目录新建未知顶级子目录（不继承）"
    } else {
        Write-Output "[跳过强化层] 未启用 -LockNewPlugins（XPlugin\Plugins 根目录保持可建新目录）"
    }

    Write-Output "`n封堵执行完成！"
}

function Invoke-Restore {
    if (-not (Test-IsAdmin)) {
        throw "Restore 模式需要管理员权限。请通过主菜单或管理员 PowerShell 运行。"
    }
    Ensure-WeixinStopped

    $rules = @(Get-NetFirewallRule -DisplayName "$FW_RULE_PREFIX*" -ErrorAction SilentlyContinue)
    foreach ($r in $rules) {
        Remove-NetFirewallRule -Name $r.Name
        Write-Output "[已移除防火墙规则] $($r.DisplayName)"
    }

    if (-not (Test-Path -LiteralPath $baselineFile)) {
        Write-Warning "未找到基线备份文件 $baselineFile，将仅执行兜底移除 Users DENY 规则。"
        if (Test-Path -LiteralPath $pluginsRoot) {
            Invoke-IcaclsChecked @($pluginsRoot, '/remove:d', $USERS_SID) | Out-Null
        }
        foreach ($d in $updateDirs) {
            if (Test-Path -LiteralPath $d.Path) {
                Invoke-IcaclsChecked @($d.Path, '/remove:d', $USERS_SID, '/T', '/C') | Out-Null
            }
        }
        foreach ($exe in (Get-WeixinUpdateExes)) {
            Invoke-IcaclsChecked @($exe, '/remove:d', $USERS_SID) | Out-Null
        }
        Write-Output "兜底解除权限完成。"
        return
    }

    $baseline = Get-Content -LiteralPath $baselineFile -Raw -Encoding UTF8 | ConvertFrom-Json
    if (-not $baseline -or $baseline.Complete -ne $true) {
        throw "基线备份文件 $baselineFile 不完整，已拒绝自动恢复。"
    }

    if (Test-Path -LiteralPath $pluginsRoot) {
        Invoke-IcaclsChecked @($pluginsRoot, '/remove:d', $USERS_SID) | Out-Null
    }

    foreach ($e in $baseline.Entries) {
        if ($e.Key -eq 'PluginsRoot') { continue }
        $p = [string]$e.Path
        if ($e.IsDirectory) {
            if (-not $e.Existed) {
                if (Test-Path -LiteralPath $p) {
                    Invoke-IcaclsChecked @($p, '/remove:d', $USERS_SID, '/T', '/C') | Out-Null
                    Remove-Item -LiteralPath $p -Recurse -Force
                    Write-Output "[已移除新建目录] $p"
                }
                continue
            }
            if (-not (Test-Path -LiteralPath $p)) {
                New-Item -ItemType Directory -Path $p -Force | Out-Null
            }
            Invoke-IcaclsChecked @($p, '/remove:d', $USERS_SID, '/T', '/C') | Out-Null
            if ($e.HasBackedUpFiles) {
                $srcSub = Join-Path $filesBackupDir $e.Key
                if (Test-Path -LiteralPath $srcSub) {
                    foreach ($it in @(Get-ChildItem -LiteralPath $srcSub -Force -ErrorAction SilentlyContinue)) {
                        Copy-Item -LiteralPath $it.FullName -Destination $p -Recurse -Force
                    }
                    Write-Output "[已恢复原文件] $p"
                }
            }
            if ($e.Sddl) {
                Restore-PathDaclFromSddl -LiteralPath $p -Sddl ([string]$e.Sddl) -IsDirectory $true
                Write-Output "[已恢复原权限] $p"
            }
        } else {
            if (Test-Path -LiteralPath $p -PathType Leaf) {
                Invoke-IcaclsChecked @($p, '/remove:d', $USERS_SID) | Out-Null
                if ($e.Sddl) {
                    Restore-PathDaclFromSddl -LiteralPath $p -Sddl ([string]$e.Sddl) -IsDirectory $false
                    Write-Output "[已恢复原权限] $p"
                }
            }
        }
    }

    $pluginsEntry = @($baseline.Entries | Where-Object { $_.Key -eq 'PluginsRoot' })
    if ($pluginsEntry.Count -gt 0 -and (Test-Path -LiteralPath $pluginsRoot)) {
        if (-not $pluginsEntry[0].Existed) {
            $remItems = @(Get-ChildItem -LiteralPath $pluginsRoot -Force -ErrorAction SilentlyContinue)
            if ($remItems.Count -eq 0) {
                Remove-Item -LiteralPath $pluginsRoot -Force
                Write-Output "[已移除新建目录] $pluginsRoot"
            }
        } elseif ($pluginsEntry[0].Sddl) {
            Restore-PathDaclFromSddl -LiteralPath $pluginsRoot -Sddl ([string]$pluginsEntry[0].Sddl) -IsDirectory $true
            Write-Output "[已恢复原权限] $pluginsRoot"
        }
    }

    Write-Output "`n已按基线备份完成恢复！"
}

function Invoke-Status {
    Write-Output "=== 防更新基线备份 ==="
    Write-Output ("基线存在: " + (Test-Path -LiteralPath $baselineFile) + " ($baselineFile)")
    Write-Output ("xwechat : $xwechatRoot")
    Write-Output ("安装目录: $WeixinInstallDir")

    Write-Output "`n=== 目录与文件权限状态 ==="
    $checkList = @($pluginsRoot) + ($updateDirs | ForEach-Object { $_.Path }) + @(Get-WeixinUpdateExes)
    foreach ($p in $checkList) {
        if (Test-Path -LiteralPath $p) {
            $out = & icacls.exe $p 2>&1
            $denyLines = @($out | Where-Object { $_ -match 'DENY' })
            $childCount = if (Test-Path -LiteralPath $p -PathType Container) {
                " (子项数: $((@(Get-ChildItem -LiteralPath $p -Force -ErrorAction SilentlyContinue)).Count))"
            } else { '' }
            Write-Output ("* $p$childCount")
            if ($denyLines.Count -gt 0) {
                foreach ($dl in $denyLines) { Write-Output ("    " + $dl.Trim()) }
            } else {
                Write-Output "    (无 DENY 规则)"
            }
        } else {
            Write-Output "* $p -> (不存在)"
        }
    }

    Write-Output "`n=== 防火墙出站拦截规则 ==="
    $matched = @()
    $netshOut = & netsh.exe advfirewall firewall show rule name=all 2>&1
    foreach ($line in $netshOut) {
        if ($line -match [regex]::Escape($FW_RULE_PREFIX)) {
            $matched += $line.Trim()
        }
    }
    if ($matched.Count -eq 0) {
        Write-Output "(未检测到本工具创建的防火墙规则)"
    } else {
        foreach ($m in $matched) { Write-Output "* $m" }
    }
}

switch ($Mode) {
    'Block'   { Invoke-Block }
    'Restore' { Invoke-Restore }
    'Status'  { Invoke-Status }
}
