<#
.SYNOPSIS
    Weixin-4.x.x-Toolkit - 自动扫描并升级/还原桌面、任务栏与开始菜单中的微信快捷方式。

.DESCRIPTION
    自动发现用户桌面、公共桌面、任务栏固定目录（User Pinned\TaskBar）、用户开始菜单、公共开始菜单中
    所有指向 Weixin.exe、本工具原生启动器（WeixinLauncher.exe）、旧版 weixin_launcher.py
    或被微信改写参数（--scene=taskbarpins）损坏的快捷方式（同时兼容 微信.lnk 与 Weixin.lnk），跳过卸载快捷方式（Uninstall.exe）。
    写入与原版 Weixin.exe 一致的 AppUserModelID 以解决合并任务栏另起新图标的问题；
    为各入口补回原版 --scene= 参数；对任务栏快捷方式通过 IPinnedList3 刷新固定缓存并加只读保护，防止微信登录后覆写启动参数。
    首次修改前将原 .lnk 完整备份至 backups\shortcuts_backup\ 并原子写入 manifest.json，支持一键无损还原。
#>

param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('Apply', 'Restore', 'Status', 'ResolveAppId')]
    [string]$Mode,

    [ValidateSet('All', 'TaskBar', 'NonTaskBar')]
    [string]$ScopeFilter = 'All',

    [switch]$SkipPinRefresh,

    [string]$UserAppData = '',
    [string]$UserDesktop = '',
    [string]$PublicDesktop = '',
    [string]$CommonStartMenu = '',
    [string]$WeixinExe = '',
    [string]$LauncherExe = '',
    [string]$TargetAppIdOverride = '',
    [string]$BackupRoot = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$defaultLauncherExe = Join-Path $repoRoot 'runtime\WeixinLauncher.exe'
$ws = New-Object -ComObject WScript.Shell

if ([string]::IsNullOrWhiteSpace($UserAppData)) {
    $UserAppData = $env:APPDATA
}
if ([string]::IsNullOrWhiteSpace($UserDesktop)) {
    $UserDesktop = $ws.SpecialFolders('Desktop')
}
if ([string]::IsNullOrWhiteSpace($PublicDesktop)) {
    $PublicDesktop = [Environment]::GetFolderPath('CommonDesktopDirectory')
}
if ([string]::IsNullOrWhiteSpace($CommonStartMenu)) {
    $CommonStartMenu = 'C:\ProgramData\Microsoft\Windows\Start Menu\Programs'
}
if ([string]::IsNullOrWhiteSpace($BackupRoot)) {
    $BackupRoot = Join-Path $repoRoot 'backups\shortcuts_backup'
}
if ([string]::IsNullOrWhiteSpace($WeixinExe)) {
    try {
        $regDir = (Get-ItemProperty -LiteralPath 'HKCU:\Software\Tencent\Weixin' -Name 'InstallPath' -ErrorAction Stop).InstallPath
        if (-not [string]::IsNullOrWhiteSpace($regDir)) {
            $cand = Join-Path $regDir.Trim() 'Weixin.exe'
            if (Test-Path -LiteralPath $cand -PathType Leaf) { $WeixinExe = $cand }
        }
    } catch {}
    if ([string]::IsNullOrWhiteSpace($WeixinExe)) {
        foreach ($c in @('C:\Program Files\Tencent\Weixin\Weixin.exe', 'D:\Program Files\Tencent\Weixin\Weixin.exe')) {
            if (Test-Path -LiteralPath $c -PathType Leaf) { $WeixinExe = $c; break }
        }
    }
}

$manifestFile = Join-Path $BackupRoot 'manifest.json'
$taskbarPinned = Join-Path $UserAppData 'Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar'
$userStartMenu = Join-Path $UserAppData 'Microsoft\Windows\Start Menu\Programs'

if (-not ([System.Management.Automation.PSTypeName]'WeixinToolkitShortcutHelper').Type) {
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

public static class WeixinToolkitShortcutHelper
{
    private const uint GPS_DEFAULT = 0x0;
    private const uint GPS_READWRITE = 0x2;
    private const ushort VT_LPWSTR = 31;
    private const uint PLMC_EXPLORER = 4;

    private static readonly Guid IID_IPropertyStore = new Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99");
    private static readonly Guid CLSID_TaskbandPin = new Guid("90AA3A4E-1CBA-4233-B8BB-535773D48449");
    private static readonly PROPERTYKEY PKEY_AppUserModel_ID = new PROPERTYKEY
    {
        fmtid = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3"),
        pid = 5
    };

    [StructLayout(LayoutKind.Sequential, Pack = 4)]
    private struct PROPERTYKEY
    {
        public Guid fmtid;
        public uint pid;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct PROPVARIANT
    {
        public ushort vt;
        public ushort r1;
        public ushort r2;
        public ushort r3;
        public IntPtr val;
        public IntPtr pad;
    }

    [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IPropertyStore
    {
        [PreserveSig] int GetCount(out uint cProps);
        [PreserveSig] int GetAt(uint iProp, out PROPERTYKEY pkey);
        [PreserveSig] int GetValue(ref PROPERTYKEY key, out PROPVARIANT pv);
        [PreserveSig] int SetValue(ref PROPERTYKEY key, ref PROPVARIANT pv);
        [PreserveSig] int Commit();
    }

    [ComImport, Guid("0DD79AE2-D156-45D4-9EEB-3B549769E940"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IPinnedList3
    {
        [PreserveSig] int EnumObjects(out IntPtr ppv);
        [PreserveSig] int GetPinnableInfo(IntPtr ido, int pinnableFlag, out IntPtr psi, out IntPtr psi2, out IntPtr ppsz, out int pfPinnable);
        [PreserveSig] int IsPinnable(IntPtr ido, int pinnableFlag);
        [PreserveSig] int Resolve(IntPtr hwnd, uint flags, IntPtr pidl, out IntPtr ppidl);
        [PreserveSig] int LegacyModify(IntPtr unpin, IntPtr pin);
        [PreserveSig] int GetChangeCount(out uint count);
        [PreserveSig] int IsPinned(IntPtr pidl);
        [PreserveSig] int GetPinnedItem(IntPtr pidl, out IntPtr ppidl);
        [PreserveSig] int GetAppIDForPinnedItem(IntPtr pidl, [MarshalAs(UnmanagedType.LPWStr)] out string appId);
        [PreserveSig] int ItemChangeNotify(IntPtr pidlOld, IntPtr pidlNew);
        [PreserveSig] int UpdateForRemovedItemsAsNecessary();
        [PreserveSig] int PinShellLink(uint flags, IntPtr psl);
        [PreserveSig] int GetPinnedItemForAppID([MarshalAs(UnmanagedType.LPWStr)] string appId, out IntPtr ppidl);
        [PreserveSig] int Modify(IntPtr unpin, IntPtr pin, uint caller);
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = true)]
    private static extern int SHGetPropertyStoreFromParsingName(
        string pszPath,
        IntPtr pbc,
        uint flags,
        ref Guid riid,
        [MarshalAs(UnmanagedType.Interface)] out IPropertyStore ppv);

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = true)]
    private static extern int SHParseDisplayName(
        string name,
        IntPtr bindingContext,
        out IntPtr pidl,
        uint sfgaoIn,
        out uint psfgaoOut);

    [DllImport("ole32.dll", PreserveSig = true)]
    private static extern int PropVariantClear(ref PROPVARIANT pvar);

    [DllImport("ole32.dll")]
    private static extern void CoTaskMemFree(IntPtr pv);

    public static void SetAppUserModelId(string lnkPath, string appId)
    {
        IPropertyStore store = null;
        PROPVARIANT pv = new PROPVARIANT();
        try
        {
            Guid iid = IID_IPropertyStore;
            int hr = SHGetPropertyStoreFromParsingName(lnkPath, IntPtr.Zero, GPS_READWRITE, ref iid, out store);
            Marshal.ThrowExceptionForHR(hr);

            pv.vt = VT_LPWSTR;
            pv.val = Marshal.StringToCoTaskMemUni(appId);

            PROPERTYKEY key = PKEY_AppUserModel_ID;
            hr = store.SetValue(ref key, ref pv);
            Marshal.ThrowExceptionForHR(hr);

            hr = store.Commit();
            Marshal.ThrowExceptionForHR(hr);
        }
        finally
        {
            PropVariantClear(ref pv);
            if (store != null) Marshal.ReleaseComObject(store);
        }
    }

    public static string GetAppUserModelId(string lnkPath)
    {
        IPropertyStore store = null;
        PROPVARIANT pv = new PROPVARIANT();
        try
        {
            Guid iid = IID_IPropertyStore;
            int hr = SHGetPropertyStoreFromParsingName(lnkPath, IntPtr.Zero, GPS_DEFAULT, ref iid, out store);
            Marshal.ThrowExceptionForHR(hr);

            PROPERTYKEY key = PKEY_AppUserModel_ID;
            hr = store.GetValue(ref key, out pv);
            Marshal.ThrowExceptionForHR(hr);

            if (pv.vt == VT_LPWSTR && pv.val != IntPtr.Zero)
            {
                return Marshal.PtrToStringUni(pv.val);
            }
            return null;
        }
        finally
        {
            PropVariantClear(ref pv);
            if (store != null) Marshal.ReleaseComObject(store);
        }
    }

    public static bool IsTaskbarPinned(string lnkPath)
    {
        IntPtr pidl = IntPtr.Zero;
        IPinnedList3 pinnedList = null;
        try
        {
            uint attrs;
            int hr = SHParseDisplayName(lnkPath, IntPtr.Zero, out pidl, 0, out attrs);
            Marshal.ThrowExceptionForHR(hr);

            Type t = Type.GetTypeFromCLSID(CLSID_TaskbandPin);
            pinnedList = (IPinnedList3)Activator.CreateInstance(t);
            hr = pinnedList.IsPinned(pidl);
            if (hr == 0) return true;   // S_OK
            if (hr == 1) return false;  // S_FALSE
            Marshal.ThrowExceptionForHR(hr);
            return false;
        }
        finally
        {
            if (pidl != IntPtr.Zero) CoTaskMemFree(pidl);
            if (pinnedList != null) Marshal.ReleaseComObject(pinnedList);
        }
    }

    public static void UnpinIfPinned(string lnkPath)
    {
        IntPtr pidl = IntPtr.Zero;
        IPinnedList3 pinnedList = null;
        try
        {
            uint attrs;
            int hr = SHParseDisplayName(lnkPath, IntPtr.Zero, out pidl, 0, out attrs);
            Marshal.ThrowExceptionForHR(hr);

            Type t = Type.GetTypeFromCLSID(CLSID_TaskbandPin);
            pinnedList = (IPinnedList3)Activator.CreateInstance(t);
            hr = pinnedList.IsPinned(pidl);
            if (hr == 0)
            {
                hr = pinnedList.Modify(pidl, IntPtr.Zero, PLMC_EXPLORER);
                Marshal.ThrowExceptionForHR(hr);
            }
            else if (hr != 1)
            {
                Marshal.ThrowExceptionForHR(hr);
            }
        }
        finally
        {
            if (pidl != IntPtr.Zero) CoTaskMemFree(pidl);
            if (pinnedList != null) Marshal.ReleaseComObject(pinnedList);
        }
    }

    public static void PinTaskbarShortcut(string lnkPath)
    {
        IntPtr pidl = IntPtr.Zero;
        IPinnedList3 pinnedList = null;
        try
        {
            uint attrs;
            int hr = SHParseDisplayName(lnkPath, IntPtr.Zero, out pidl, 0, out attrs);
            Marshal.ThrowExceptionForHR(hr);

            Type t = Type.GetTypeFromCLSID(CLSID_TaskbandPin);
            pinnedList = (IPinnedList3)Activator.CreateInstance(t);
            hr = pinnedList.Modify(IntPtr.Zero, pidl, PLMC_EXPLORER);
            Marshal.ThrowExceptionForHR(hr);
        }
        finally
        {
            if (pidl != IntPtr.Zero) CoTaskMemFree(pidl);
            if (pinnedList != null) Marshal.ReleaseComObject(pinnedList);
        }
    }
}
"@
}

function Get-ImplicitAppUserModelId {
    param([string]$ExePath)
    if ([string]::IsNullOrWhiteSpace($ExePath)) { return '' }
    $full = [System.IO.Path]::GetFullPath($ExePath)

    $pf64 = if (-not [string]::IsNullOrWhiteSpace($env:ProgramW6432)) { $env:ProgramW6432 } else { [Environment]::GetFolderPath('ProgramFiles') }
    $pf86 = if (-not [string]::IsNullOrWhiteSpace(${env:ProgramFiles(x86)})) { ${env:ProgramFiles(x86)} } else { [Environment]::GetFolderPath('ProgramFilesX86') }
    $winDir = $env:SystemRoot
    $sys32 = if (-not [string]::IsNullOrWhiteSpace($winDir)) { Join-Path $winDir 'System32' } else { '' }

    # 顺序重要：长前缀（ProgramFiles(x86) / System32）优先匹配
    $knownFolders = @(
        @{ Prefix = $pf86;   Guid = '{7C5A40EF-A0FB-4BFC-874A-C0F2E0B9FA8E}' },
        @{ Prefix = $pf64;   Guid = '{6D809377-6AF0-444B-8957-A3773F02200E}' },
        @{ Prefix = $sys32;  Guid = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}' },
        @{ Prefix = $winDir; Guid = '{F38BF404-1D43-42F2-9305-67DE0B28FC23}' }
    )

    foreach ($kf in $knownFolders) {
        if ([string]::IsNullOrWhiteSpace($kf.Prefix)) { continue }
        $normPrefix = [System.IO.Path]::GetFullPath($kf.Prefix).TrimEnd('\') + '\'
        if ($full.StartsWith($normPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
            $rel = $full.Substring($normPrefix.Length)
            return "$($kf.Guid)\$rel"
        }
    }
    return $full
}

function Clear-ReadOnlyAttribute {
    param([string]$FilePath)
    if (Test-Path -LiteralPath $FilePath) {
        $item = Get-Item -LiteralPath $FilePath -Force
        if ($item.Attributes -band [System.IO.FileAttributes]::ReadOnly) {
            $item.Attributes = $item.Attributes -bxor [System.IO.FileAttributes]::ReadOnly
        }
    }
}

function Set-ReadOnlyAttribute {
    param([string]$FilePath)
    $item = Get-Item -LiteralPath $FilePath -Force
    $item.Attributes = $item.Attributes -bor [System.IO.FileAttributes]::ReadOnly
}

function Test-ScopeMatch {
    param([string]$Scope)
    switch ($ScopeFilter) {
        'All'        { return $true }
        'TaskBar'    { return ($Scope -eq 'TaskBar') }
        'NonTaskBar' { return ($Scope -ne 'TaskBar') }
    }
}

function Test-CanRefreshTaskbarPin {
    param([string]$TargetPath)
    if ($SkipPinRefresh) { return $false }
    $currentTaskbarDir = Join-Path $env:APPDATA 'Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar'
    $normTargetDir = [System.IO.Path]::GetFullPath((Split-Path -Parent $TargetPath)).TrimEnd('\')
    $normCurrentDir = [System.IO.Path]::GetFullPath($currentTaskbarDir).TrimEnd('\')
    return $normTargetDir.Equals($normCurrentDir, [System.StringComparison]::OrdinalIgnoreCase)
}

function Resolve-NativeLauncherExe {
    $cand = if (-not [string]::IsNullOrWhiteSpace($LauncherExe)) { $LauncherExe } else { $defaultLauncherExe }
    if (-not (Test-Path -LiteralPath $cand -PathType Leaf)) {
        throw "未找到原生启动器程序：$cand（请先通过主菜单或 scripts\build_launcher.ps1 完成本机编译）。"
    }
    return [System.IO.Path]::GetFullPath($cand)
}

function Get-SceneForScope {
    param([string]$Scope)
    switch ($Scope) {
        'TaskBar'         { return 'taskbarpins' }
        'UserDesktop'     { return 'desktop' }
        'PublicDesktop'   { return 'desktop' }
        'UserStartMenu'   { return 'startmenu' }
        'CommonStartMenu' { return 'startmenu' }
        default           { return 'desktop' }
    }
}

function Find-WeixinShortcuts {
    param(
        [string]$OverrideScopeFilter = ''
    )
    $activeFilter = if ([string]::IsNullOrWhiteSpace($OverrideScopeFilter)) { $ScopeFilter } else { $OverrideScopeFilter }
    $scopes = @(
        @{ Scope = 'UserDesktop';     Dir = $UserDesktop;     Recurse = $false },
        @{ Scope = 'PublicDesktop';   Dir = $PublicDesktop;   Recurse = $false },
        @{ Scope = 'TaskBar';         Dir = $taskbarPinned;   Recurse = $false },
        @{ Scope = 'UserStartMenu';   Dir = $userStartMenu;   Recurse = $true  },
        @{ Scope = 'CommonStartMenu'; Dir = $CommonStartMenu; Recurse = $true  }
    )

    $seen = @{}
    $found = New-Object System.Collections.ArrayList

    foreach ($s in $scopes) {
        $match = switch ($activeFilter) {
            'All'        { $true }
            'TaskBar'    { ($s.Scope -eq 'TaskBar') }
            'NonTaskBar' { ($s.Scope -ne 'TaskBar') }
            default      { $false }
        }
        if (-not $match) { continue }
        if ([string]::IsNullOrWhiteSpace($s.Dir) -or -not (Test-Path -LiteralPath $s.Dir)) { continue }
        $gciParams = @{ LiteralPath = $s.Dir; Filter = '*.lnk'; ErrorAction = 'SilentlyContinue' }
        if ($s.Recurse) { $gciParams['Recurse'] = $true }

        foreach ($lnk in @(Get-ChildItem @gciParams)) {
            if ($seen.ContainsKey($lnk.FullName)) { continue }
            $seen[$lnk.FullName] = $true
            try {
                $sc = $ws.CreateShortcut($lnk.FullName)
                $tp = [string]$sc.TargetPath
                $ar = [string]$sc.Arguments
                $ic = [string]$sc.IconLocation
                if ($tp -match 'Uninstall\.exe$' -or $lnk.Name -match '卸载') { continue }

                $isWeixinTarget   = ($tp -match '(?i)\\Weixin\.exe$')
                $isLegacyPyTarget = ($ar -match '(?i)weixin_launcher\.py')
                $isNativeTarget   = ($tp -match '(?i)\\WeixinLauncher\.exe$')
                # 兜底识别：任务栏目录中微信登录后可能将参数覆写为 --scene=taskbarpins，冲掉旧版脚本或 --exe 参数
                $isBrokenLauncher = (
                    $s.Scope -eq 'TaskBar' -and (
                        ($tp -match '(?i)\\pythonw?\.exe$' -and $ar -match '(?i)--scene=taskbarpins' -and $ic -match '(?i)\\Weixin\.exe') -or
                        ($isNativeTarget -and $ar -notmatch '(?i)--exe\b')
                    )
                )

                if ($isWeixinTarget -or $isLegacyPyTarget -or $isNativeTarget -or $isBrokenLauncher) {
                    $appId = ''
                    try { $appId = [string]([WeixinToolkitShortcutHelper]::GetAppUserModelId($lnk.FullName)) } catch {}
                    $isReadOnly = [bool]($lnk.Attributes -band [System.IO.FileAttributes]::ReadOnly)
                    [void]$found.Add([pscustomobject]@{
                        Scope      = $s.Scope
                        Path       = $lnk.FullName
                        Name       = $lnk.Name
                        TargetPath = $tp
                        Arguments  = $ar
                        Icon       = $ic
                        AppId      = $appId
                        ReadOnly   = $isReadOnly
                        IsLegacyPy = [bool]$isLegacyPyTarget
                        IsNative   = [bool]($isNativeTarget -and -not $isBrokenLauncher)
                        IsBroken   = [bool]($isBrokenLauncher -and -not $isLegacyPyTarget)
                    })
                }
            } catch {}
        }
    }
    return $found.ToArray()
}

function Invoke-WithBackupMutex {
    param([scriptblock]$Action)
    $norm = [System.IO.Path]::GetFullPath($BackupRoot).TrimEnd('\').ToLowerInvariant()
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hashBytes = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($norm))
        $hashHex = ([BitConverter]::ToString($hashBytes)).Replace('-', '').Substring(0, 16)
    } finally {
        $sha.Dispose()
    }
    $mutexName = "Local\WeixinToolkitShortcuts_$hashHex"
    $mutex = New-Object System.Threading.Mutex($false, $mutexName)
    $acquired = $false
    try {
        try {
            $acquired = $mutex.WaitOne(15000)
        } catch [System.Threading.AbandonedMutexException] {
            $acquired = $true
        }
        if (-not $acquired) {
            throw "等待快捷方式备份锁超时（可能有另一个实例正在运行），请稍后重试。"
        }
        & $Action
    } finally {
        if ($acquired) {
            try { $mutex.ReleaseMutex() } catch {}
        }
        $mutex.Dispose()
    }
}

function Resolve-TargetAppUserModelId {
    param(
        [object[]]$Links,
        [string]$ExePath
    )
    # 1. 若原版 Weixin.exe 快捷方式本身携带显式 AppID（非系统自动生成的临时 ID），优先沿用
    foreach ($l in $Links) {
        if ($l.TargetPath -match '(?i)\\Weixin\.exe$' -and
            -not [string]::IsNullOrWhiteSpace($l.AppId) -and
            -not $l.AppId.StartsWith('Microsoft.AutoGenerated.', [System.StringComparison]::OrdinalIgnoreCase)) {
            return $l.AppId
        }
    }
    # 2. 若已存在基线清单，且首阶段已将显式 AppID 持久化，则两阶段及重复执行均复用同一值
    if (Test-Path -LiteralPath $manifestFile) {
        try {
            $mf = Get-Content -LiteralPath $manifestFile -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($mf -and $mf.PSObject.Properties['TargetAppId'] -and -not [string]::IsNullOrWhiteSpace([string]$mf.TargetAppId)) {
                return [string]$mf.TargetAppId
            }
        } catch {}
    }
    return (Get-ImplicitAppUserModelId -ExePath $ExePath)
}

function Resolve-NewDesktopShortcutPath {
    param([string]$DesktopDir)
    $candidates = @('微信.lnk', '微信 (兼容启动).lnk')
    foreach ($name in $candidates) {
        $p = Join-Path $DesktopDir $name
        if (-not (Test-Path -LiteralPath $p)) { return $p }
    }
    for ($i = 2; $i -le 20; $i++) {
        $p = Join-Path $DesktopDir ("微信 (兼容启动 {0}).lnk" -f $i)
        if (-not (Test-Path -LiteralPath $p)) { return $p }
    }
    throw "桌面目录中无法找到未占用的快捷方式文件名：$DesktopDir"
}

function Save-ManifestAtomic {
    param(
        [object[]]$Items,
        [string]$CreatedAt,
        [string]$TargetAppId = ''
    )
    New-Item -ItemType Directory -Path $BackupRoot -Force | Out-Null
    foreach ($it in @($Items)) {
        if (-not $it.CreatedByTool -and -not [string]::IsNullOrWhiteSpace([string]$it.BackupFile)) {
            $bakCheck = Join-Path $BackupRoot ([string]$it.BackupFile)
            if (-not (Test-Path -LiteralPath $bakCheck -PathType Leaf)) {
                throw "提交清单前校验失败，缺少备份文件：$bakCheck"
            }
        }
    }
    $manifest = [ordered]@{
        Complete    = $true
        CreatedAt   = $CreatedAt
        TargetAppId = $TargetAppId
        Items       = @($Items)
    }
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    $tmpManifest = Join-Path $BackupRoot ("manifest_{0}.tmp" -f [guid]::NewGuid().ToString('N'))
    [System.IO.File]::WriteAllText($tmpManifest, ($manifest | ConvertTo-Json -Depth 5), $utf8)
    Move-Item -LiteralPath $tmpManifest -Destination $manifestFile -Force
}

function Ensure-BackupBaseline {
    param(
        [object[]]$Links,
        [string]$CreatedDesktopPath = '',
        [string]$TargetAppId = ''
    )
    $existingItems = New-Object System.Collections.Generic.List[object]
    $knownPaths = @{}
    $createdAt = (Get-Date).ToString('o')
    $savedAppId = $TargetAppId
    $isNewManifest = $true

    if (Test-Path -LiteralPath $manifestFile) {
        $existing = Get-Content -LiteralPath $manifestFile -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($existing -and $existing.Complete -eq $true) {
            $isNewManifest = $false
            if ($existing.CreatedAt) { $createdAt = [string]$existing.CreatedAt }
            if ($existing.PSObject.Properties['TargetAppId'] -and -not [string]::IsNullOrWhiteSpace([string]$existing.TargetAppId)) {
                $savedAppId = [string]$existing.TargetAppId
            }
            foreach ($it in @($existing.Items)) {
                $existingItems.Add($it)
                if ($it.OriginalPath) {
                    $knownPaths[([string]$it.OriginalPath).ToLowerInvariant()] = $true
                }
            }
        }
    }

    $polluting = @($Links | Where-Object {
        (-not $knownPaths.ContainsKey($_.Path.ToLowerInvariant())) -and
        ($_.IsLegacyPy -or $_.IsNative -or $_.IsBroken)
    })
    if ($polluting.Count -gt 0) {
        $listText = ($polluting | ForEach-Object { "  - [$($_.Scope)] $($_.Path) -> $($_.TargetPath)" }) -join "`n"
        throw "检测到系统里已有旧版或其他目录的兼容启动器快捷方式，但当前目录缺少对应的原始微信图标备份清单（$manifestFile）：`n$listText`n`n为防止把旧启动器当成原版图标备份（导致以后无法一键还原），已暂停写入：`n1. 推荐直接将新版压缩包解压覆盖到原工具目录（保留原 backups 文件夹），再执行菜单 [1]；`n2. 如确需更换存放目录，请先在旧目录运行菜单 [6] 还原原版微信图标，再在新目录运行菜单 [1]。"
    }

    $changed = $isNewManifest
    if (-not [string]::IsNullOrWhiteSpace($TargetAppId) -and $TargetAppId -ne $savedAppId) {
        $savedAppId = $TargetAppId
        $changed = $true
    }
    if ($isNewManifest) {
        New-Item -ItemType Directory -Path $BackupRoot -Force | Out-Null
    }

    $nextIdx = $existingItems.Count
    foreach ($l in $Links) {
        $key = $l.Path.ToLowerInvariant()
        if ($knownPaths.ContainsKey($key)) { continue }
        $bakName = ("{0:D2}_{1}_{2}.bak" -f $nextIdx, $l.Scope, $l.Name)
        $bakPath = Join-Path $BackupRoot $bakName
        Copy-Item -LiteralPath $l.Path -Destination $bakPath -Force
        Clear-ReadOnlyAttribute -FilePath $bakPath
        $existingItems.Add([ordered]@{
            Scope         = $l.Scope
            OriginalPath  = $l.Path
            BackupFile    = $bakName
            CreatedByTool = $false
        })
        $knownPaths[$key] = $true
        $nextIdx++
        $changed = $true
    }

    if (-not [string]::IsNullOrWhiteSpace($CreatedDesktopPath)) {
        $key = $CreatedDesktopPath.ToLowerInvariant()
        if (-not $knownPaths.ContainsKey($key)) {
            $existingItems.Add([ordered]@{
                Scope         = 'UserDesktop'
                OriginalPath  = $CreatedDesktopPath
                BackupFile    = $null
                CreatedByTool = $true
            })
            $knownPaths[$key] = $true
            $changed = $true
        }
    }

    if ($changed) {
        Save-ManifestAtomic -Items $existingItems.ToArray() -CreatedAt $createdAt -TargetAppId $savedAppId
        if ($isNewManifest) {
            Write-Output "已原子备份原版快捷方式基线：$manifestFile"
        }
    }
}

function New-VerifiedLauncherShortcut {
    param(
        [string]$OutPath,
        [string]$TargetExe,
        [string]$ArgumentsStr,
        [string]$IconExe,
        [string]$AppUserModelId
    )
    if (Test-Path -LiteralPath $OutPath) {
        Clear-ReadOnlyAttribute -FilePath $OutPath
        Remove-Item -LiteralPath $OutPath -Force
    }
    $sc = $ws.CreateShortcut($OutPath)
    $sc.TargetPath = $TargetExe
    $sc.Arguments = $ArgumentsStr
    $sc.WorkingDirectory = (Split-Path -Parent $TargetExe)
    $sc.IconLocation = "$IconExe,0"
    $sc.Description = '微信 4.x 原生兼容启动器（无后台常驻）'
    $sc.Save()

    if (-not [string]::IsNullOrWhiteSpace($AppUserModelId)) {
        [WeixinToolkitShortcutHelper]::SetAppUserModelId($OutPath, $AppUserModelId)
    }

    $verifySc = $ws.CreateShortcut($OutPath)
    $verifyAppId = [string]([WeixinToolkitShortcutHelper]::GetAppUserModelId($OutPath))
    if ($verifySc.TargetPath -ne $TargetExe -or $verifySc.Arguments -ne $ArgumentsStr -or
        (-not [string]::IsNullOrWhiteSpace($AppUserModelId) -and $verifyAppId -ne $AppUserModelId)) {
        throw "快捷方式回读校验失败: Target=$($verifySc.TargetPath), Args=$($verifySc.Arguments), AppID=$verifyAppId"
    }
}

function Replace-ShortcutFile {
    param(
        [string]$Scope,
        [string]$SourceLnk,
        [string]$TargetPath,
        [bool]$ProtectReadOnly,
        [string]$TmpDir,
        [scriptblock]$VerifyAction
    )

    $hadOriginal = Test-Path -LiteralPath $TargetPath
    $origReadOnly = $false
    $origWasPinned = $false
    $usePinApi = ($Scope -eq 'TaskBar') -and (Test-CanRefreshTaskbarPin -TargetPath $TargetPath)
    $origBak = Join-Path $TmpDir ("orig_{0}_{1}.lnk" -f $Scope, [guid]::NewGuid().ToString('N'))

    if ($hadOriginal) {
        $origItem = Get-Item -LiteralPath $TargetPath -Force
        $origReadOnly = [bool]($origItem.Attributes -band [System.IO.FileAttributes]::ReadOnly)
        Copy-Item -LiteralPath $TargetPath -Destination $origBak -Force
        Clear-ReadOnlyAttribute -FilePath $origBak
        if ($usePinApi) {
            try {
                $origWasPinned = [WeixinToolkitShortcutHelper]::IsTaskbarPinned($TargetPath)
            } catch {
                $usePinApi = $false
            }
        }
    }

    $pinRefreshed = $false
    $note = ''
    $unpinnedOriginal = $false
    try {
        if ($usePinApi) {
            try {
                if ($hadOriginal) {
                    Clear-ReadOnlyAttribute -FilePath $TargetPath
                    if ($origWasPinned) {
                        [WeixinToolkitShortcutHelper]::UnpinIfPinned($TargetPath)
                        $unpinnedOriginal = $true
                    }
                    if (Test-Path -LiteralPath $TargetPath) {
                        Remove-Item -LiteralPath $TargetPath -Force
                    }
                }
                [WeixinToolkitShortcutHelper]::PinTaskbarShortcut($SourceLnk)
                if (-not (Test-Path -LiteralPath $TargetPath) -or -not [WeixinToolkitShortcutHelper]::IsTaskbarPinned($TargetPath)) {
                    throw "IPinnedList3 固定后未检测到目标快捷方式或未处于固定状态: $TargetPath"
                }
                $pinRefreshed = $true
            } catch {
                # 若已经取消了原固定项，绝不能降级静默吞错（否则原任务栏按钮会丢失），必须抛出触发完整回滚
                if ($unpinnedOriginal) {
                    throw
                }
                # 未取消原固定项时（如原文件本就不在固定列表中且当前外壳不支持 IPinnedList3），才降级为直接写入文件
                $note = "自动刷新任务栏固定缓存未成功（$($_.Exception.Message)），已降级为直接写入快捷方式，重启资源管理器即可生效。"
                Clear-ReadOnlyAttribute -FilePath $TargetPath
                Copy-Item -LiteralPath $SourceLnk -Destination $TargetPath -Force
            }
        } else {
            Clear-ReadOnlyAttribute -FilePath $TargetPath
            Copy-Item -LiteralPath $SourceLnk -Destination $TargetPath -Force
        }

        if ($VerifyAction) {
            & $VerifyAction $TargetPath
        }

        if ($ProtectReadOnly) {
            Set-ReadOnlyAttribute -FilePath $TargetPath
        }
        return [pscustomobject]@{
            PinRefreshed = [bool]$pinRefreshed
            Note         = $note
        }
    } catch {
        $primaryErr = $_
        if ($hadOriginal -and (Test-Path -LiteralPath $origBak)) {
            try {
                if ($usePinApi) {
                    if (Test-Path -LiteralPath $TargetPath) {
                        Clear-ReadOnlyAttribute -FilePath $TargetPath
                        try { [WeixinToolkitShortcutHelper]::UnpinIfPinned($TargetPath) } catch {}
                        if (Test-Path -LiteralPath $TargetPath) {
                            Remove-Item -LiteralPath $TargetPath -Force
                        }
                    }
                    if ($origWasPinned) {
                        $rbDir = Join-Path $TmpDir ('rb_' + [guid]::NewGuid().ToString('N'))
                        New-Item -ItemType Directory -Path $rbDir -Force | Out-Null
                        $rbLnk = Join-Path $rbDir (Split-Path -Leaf $TargetPath)
                        Copy-Item -LiteralPath $origBak -Destination $rbLnk -Force
                        [WeixinToolkitShortcutHelper]::PinTaskbarShortcut($rbLnk)
                        if (-not (Test-Path -LiteralPath $TargetPath) -or -not [WeixinToolkitShortcutHelper]::IsTaskbarPinned($TargetPath)) {
                            throw "回滚后原固定状态校验失败：$TargetPath"
                        }
                    } else {
                        Copy-Item -LiteralPath $origBak -Destination $TargetPath -Force
                    }
                } else {
                    Clear-ReadOnlyAttribute -FilePath $TargetPath
                    Copy-Item -LiteralPath $origBak -Destination $TargetPath -Force
                }
                if ($origReadOnly -and (Test-Path -LiteralPath $TargetPath)) {
                    Set-ReadOnlyAttribute -FilePath $TargetPath
                }
                if (-not (Test-Path -LiteralPath $TargetPath)) {
                    throw "回滚后原文件未恢复：$TargetPath"
                }
            } catch {
                $script:keepTmpDir = $true
                throw "快捷方式更新失败（$($primaryErr.Exception.Message)），且回滚失败（$($_.Exception.Message)）；备份保留在：$origBak"
            }
        }
        throw
    }
}

function Invoke-Apply {
    Invoke-WithBackupMutex {
        if ([string]::IsNullOrWhiteSpace($WeixinExe) -or -not (Test-Path -LiteralPath $WeixinExe -PathType Leaf)) {
            throw "未找到 Weixin.exe，请确认已安装 PC 微信 4.x。"
        }
        $launcher = Resolve-NativeLauncherExe

        $links = @(Find-WeixinShortcuts)
        $weixinAppId = if (-not [string]::IsNullOrWhiteSpace($TargetAppIdOverride)) {
            $TargetAppIdOverride.Trim()
        } else {
            $allLinksForAppId = @(Find-WeixinShortcuts -OverrideScopeFilter 'All')
            Resolve-TargetAppUserModelId -Links $allLinksForAppId -ExePath $WeixinExe
        }
        $shouldHandleDesktop = (Test-ScopeMatch -Scope 'UserDesktop')
        $hasDesktop = (@($links | Where-Object { $_.Scope -in @('UserDesktop', 'PublicDesktop') })).Count -gt 0
        $needCreateDesktop = ($shouldHandleDesktop -and -not $hasDesktop)

        if ($links.Count -eq 0 -and -not $needCreateDesktop) {
            if ($ScopeFilter -eq 'TaskBar') {
                Write-Output "[提示] 未检测到任务栏固定的微信快捷方式，已跳过任务栏更新。"
                return
            }
        }

        if ($links.Count -gt 0) {
            Ensure-BackupBaseline -Links $links -TargetAppId $weixinAppId
        }

        $tmpDir = Join-Path $env:TEMP ('wx_toolkit_sc_' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null
        $script:keepTmpDir = $false

        $updated = 0
        $anyTaskbarPinRefreshed = $false
        $failed = New-Object System.Collections.Generic.List[string]

        try {
            foreach ($l in $links) {
                try {
                    $scene = Get-SceneForScope -Scope $l.Scope
                    $argsStr = "--exe `"$WeixinExe`" --scene=$scene"
                    $itemTmpDir = Join-Path $tmpDir ([guid]::NewGuid().ToString('N'))
                    New-Item -ItemType Directory -Path $itemTmpDir -Force | Out-Null
                    $tmpLnk = Join-Path $itemTmpDir $l.Name

                    New-VerifiedLauncherShortcut -OutPath $tmpLnk -TargetExe $launcher -ArgumentsStr $argsStr -IconExe $WeixinExe -AppUserModelId $weixinAppId

                    $protectRo = ($l.Scope -eq 'TaskBar')
                    $res = Replace-ShortcutFile -Scope $l.Scope -SourceLnk $tmpLnk -TargetPath $l.Path -ProtectReadOnly:$protectRo -TmpDir $tmpDir -VerifyAction {
                        param($p)
                        $finalSc = $ws.CreateShortcut($p)
                        $finalAppId = [string]([WeixinToolkitShortcutHelper]::GetAppUserModelId($p))
                        if ($finalSc.TargetPath -ne $launcher -or $finalSc.Arguments -ne $argsStr -or $finalAppId -ne $weixinAppId) {
                            throw "最终落盘校验失败: Target=$($finalSc.TargetPath), Args=$($finalSc.Arguments), AppID=$finalAppId"
                        }
                    }
                    if ($res.Note) { Write-Output "[提示] $($res.Note)" }
                    if ($res.PinRefreshed) { $anyTaskbarPinRefreshed = $true }
                    $extra = if ($protectRo) { ' [已写 AppID + 只读防覆写]' } else { ' [已写 AppID]' }
                    Write-Output "[已更新][$($l.Scope)] $($l.Path)$extra"
                    $updated++
                } catch {
                    $failed.Add("$($l.Path) -> $($_.Exception.Message)")
                }
            }

            if ($needCreateDesktop) {
                $desktopArgsStr = "--exe `"$WeixinExe`" --scene=desktop"
                $newDeskLnk = Resolve-NewDesktopShortcutPath -DesktopDir $UserDesktop
                $itemTmpDir = Join-Path $tmpDir ([guid]::NewGuid().ToString('N'))
                New-Item -ItemType Directory -Path $itemTmpDir -Force | Out-Null
                $tmpLnk = Join-Path $itemTmpDir (Split-Path -Leaf $newDeskLnk)
                New-VerifiedLauncherShortcut -OutPath $tmpLnk -TargetExe $launcher -ArgumentsStr $desktopArgsStr -IconExe $WeixinExe -AppUserModelId $weixinAppId
                # 使用不覆盖复制（overwrite=$false），避免误覆盖用户已有未识别的同名文件；登记清单失败时回滚删掉新建文件
                [System.IO.File]::Copy($tmpLnk, $newDeskLnk, $false)
                try {
                    Ensure-BackupBaseline -Links @() -CreatedDesktopPath $newDeskLnk -TargetAppId $weixinAppId
                } catch {
                    Remove-Item -LiteralPath $newDeskLnk -Force -ErrorAction SilentlyContinue
                    throw
                }
                Write-Output "[已新建][UserDesktop] $newDeskLnk [已写 AppID]"
                $updated++
            }
        } finally {
            if (-not $script:keepTmpDir) {
                Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        if ($failed.Count -gt 0) {
            throw "部分快捷方式更新失败（通常需要管理员权限）：`n" + ($failed -join "`n")
        }
        if ($ScopeFilter -eq 'TaskBar') {
            $hint = if ($anyTaskbarPinRefreshed) { '已刷新任务栏固定缓存并写入合并 AppID，点击将与运行中的微信合并。' } else { '若任务栏图标尚未合并，重启资源管理器或重新登录即可刷新缓存。' }
            Write-Output "任务栏微信快捷方式更新完成（共 $updated 个）。$hint"
        } else {
            Write-Output "`n共更新/创建 $updated 个微信快捷方式（已写入 AppUserModelID：$weixinAppId）。"
        }
    }
}

function Invoke-Restore {
    Invoke-WithBackupMutex {
        if (-not (Test-Path -LiteralPath $manifestFile)) {
            if ($ScopeFilter -eq 'TaskBar') { return }
            throw "未找到快捷方式备份清单 $manifestFile，无法还原。"
        }
        $manifest = Get-Content -LiteralPath $manifestFile -Raw -Encoding UTF8 | ConvertFrom-Json
        if (-not $manifest -or $manifest.Complete -ne $true) {
            throw "快捷方式备份清单不完整：$manifestFile"
        }

        $tmpDir = Join-Path $env:TEMP ('wx_toolkit_restore_' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null
        $script:keepTmpDir = $false

        $failed = New-Object System.Collections.Generic.List[string]
        $restored = 0
        $removedCreatedKeys = @{}
        try {
            foreach ($it in @($manifest.Items)) {
                $scope = [string]$it.Scope
                if (-not (Test-ScopeMatch -Scope $scope)) { continue }
                $orig = [string]$it.OriginalPath
                try {
                    if ($it.CreatedByTool) {
                        if (Test-Path -LiteralPath $orig) {
                            # 删除前核验归属，避免二次还原时误删用户后来在同路径新建的无关文件
                            $checkSc = $ws.CreateShortcut($orig)
                            if (([string]$checkSc.Arguments -match '(?i)weixin_launcher\.py') -or ([string]$checkSc.TargetPath -match '(?i)\\WeixinLauncher\.exe$')) {
                                Clear-ReadOnlyAttribute -FilePath $orig
                                Remove-Item -LiteralPath $orig -Force
                                Write-Output "[已删除新建快捷方式] $orig"
                                $restored++
                                $removedCreatedKeys[$orig.ToLowerInvariant()] = $true
                            } else {
                                Write-Output "[跳过] $orig 已不再指向本工具，保留用户文件不删除。"
                                $removedCreatedKeys[$orig.ToLowerInvariant()] = $true
                            }
                        } else {
                            $removedCreatedKeys[$orig.ToLowerInvariant()] = $true
                        }
                    } else {
                        $bakPath = Join-Path $BackupRoot ([string]$it.BackupFile)
                        if (-not (Test-Path -LiteralPath $bakPath)) {
                            $failed.Add("缺少备份文件: $bakPath")
                            continue
                        }
                        $itemTmpDir = Join-Path $tmpDir ([guid]::NewGuid().ToString('N'))
                        New-Item -ItemType Directory -Path $itemTmpDir -Force | Out-Null
                        $stagedBak = Join-Path $itemTmpDir (Split-Path -Leaf $orig)
                        Copy-Item -LiteralPath $bakPath -Destination $stagedBak -Force
                        Clear-ReadOnlyAttribute -FilePath $stagedBak

                        $res = Replace-ShortcutFile -Scope $scope -SourceLnk $stagedBak -TargetPath $orig -ProtectReadOnly:$false -TmpDir $tmpDir -VerifyAction {
                            param($p)
                            if (-not (Test-Path -LiteralPath $p)) { throw "还原后文件不存在: $p" }
                        }
                        if ($res.Note) { Write-Output "[提示] $($res.Note)" }
                        Write-Output "[已还原原版快捷方式][$scope] $orig"
                        $restored++
                    }
                } catch {
                    $failed.Add("$orig -> $($_.Exception.Message)")
                }
            }
        } finally {
            if (-not $script:keepTmpDir) {
                Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        if ($removedCreatedKeys.Count -gt 0) {
            $remainingItems = @($manifest.Items | Where-Object {
                -not ($_.CreatedByTool -and $removedCreatedKeys.ContainsKey(([string]$_.OriginalPath).ToLowerInvariant()))
            })
            $savedCreatedAt = if ($manifest.CreatedAt) { [string]$manifest.CreatedAt } else { (Get-Date).ToString('o') }
            $savedAppId = if ($manifest.PSObject.Properties['TargetAppId']) { [string]$manifest.TargetAppId } else { '' }
            Save-ManifestAtomic -Items $remainingItems -CreatedAt $savedCreatedAt -TargetAppId $savedAppId
        }

        if ($failed.Count -gt 0) {
            throw "部分快捷方式还原失败（请以管理员权限运行）：`n" + ($failed -join "`n")
        }
        if ($ScopeFilter -ne 'TaskBar') {
            Write-Output "`n原版微信快捷方式已全部还原！"
        } elseif ($restored -gt 0) {
            Write-Output "任务栏原版微信快捷方式已还原（共 $restored 个）。"
        }
    }
}

function Invoke-Status {
    Write-Output "=== 已检测到的微信快捷方式 ==="
    $links = @(Find-WeixinShortcuts)
    $allLinks = @(Find-WeixinShortcuts -OverrideScopeFilter 'All')
    $expectedAppId = if (-not [string]::IsNullOrWhiteSpace($WeixinExe)) { Resolve-TargetAppUserModelId -Links $allLinks -ExePath $WeixinExe } else { '' }
    if ($links.Count -eq 0) {
        Write-Output "(未检测到微信快捷方式)"
        return
    }
    foreach ($l in $links) {
        $tag = if ($l.IsBroken) {
            '[异常: 参数已被微信覆写，请重新执行菜单 1 修复]'
        } elseif ($l.IsNative) {
            if ($expectedAppId -and $l.AppId -ne $expectedAppId) { '[原生启动器 v2 - 未写合并 AppID]' } else { '[原生启动器 v2]' }
        } elseif ($l.IsLegacyPy) {
            '[旧版 Python 启动器 - 建议执行菜单 1 升级为原生 v2]'
        } else {
            '[原版 Weixin.exe]'
        }
        $roTag = if ($l.ReadOnly) { ' [只读保护]' } else { '' }
        Write-Output "* $tag$roTag [$($l.Scope)] $($l.Path)"
        Write-Output "    Target: $($l.TargetPath)"
        if ($l.Arguments) { Write-Output "    Args  : $($l.Arguments)" }
        if ($l.AppId)     { Write-Output "    AppID : $($l.AppId)" }
    }
}

function Invoke-ResolveAppId {
    if ([string]::IsNullOrWhiteSpace($WeixinExe)) {
        Write-Output ''
        return
    }
    $allLinks = @(Find-WeixinShortcuts -OverrideScopeFilter 'All')
    Write-Output (Resolve-TargetAppUserModelId -Links $allLinks -ExePath $WeixinExe)
}

switch ($Mode) {
    'Apply'        { Invoke-Apply }
    'Restore'      { Invoke-Restore }
    'Status'       { Invoke-Status }
    'ResolveAppId' { Invoke-ResolveAppId }
}
