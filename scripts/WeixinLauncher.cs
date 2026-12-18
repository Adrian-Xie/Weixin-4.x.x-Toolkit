// Windows PC 微信 4.x（Weixin.exe / Weixin.dll）原生 64 位无常驻启动器
// 编译方式（无需第三方依赖，使用系统自带 64 位 .NET Framework 4 csc.exe）：
//   C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe /nologo /utf8output /codepage:65001 /platform:x64 /target:winexe /optimize+ /warn:4 /out:WeixinLauncher.exe WeixinLauncher.cs
//
// 命令行参数：
//   (默认)                   拉起 Weixin.exe（或唤醒已有实例）-> 校验并修补内存版本号 -> 立即退出（0 后台常驻）
//   --exe <path>             手动指定 Weixin.exe 路径
//   --dll <path>             配合 --scan 指定 Weixin.dll 路径
//   --source <hex>           手动覆盖源版本号（如 0xF254173B）
//   --target <hex>           伪装目标版本号（默认 0xF2542109，对应 4.2.1.9）
//   --scene=<name>           透传微信原生场景参数（desktop / taskbarpins / startmenu 等）
//   --exclude <0,3,...>      排除某些扫描序号
//   --timeout <sec>          等待 Weixin.dll 加载超时（秒，默认 15）
//   --no-cache               禁用本次 RVA 缓存
//   --scan                   仅只读扫描磁盘 Weixin.dll 并输出结果，不修改内存
//   --attach                 仅附加到已运行的 Weixin.exe 主进程执行修补
//   --self-test              在本进程模拟 RX/RO 内存页执行完整自测（不触碰微信）

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using Microsoft.Win32;

namespace WeixinLauncherApp
{
    internal sealed class PatchSite
    {
        public int Index;
        public int FileOffset;
        public int Rva;
        public int CtxRva;
        public int ImmRelOffset;
        public byte[] ExpectedCtx;
        public string OpcodeHint;
    }

    internal sealed class ModuleInfo
    {
        public IntPtr BaseAddr;
        public uint BaseSize;
        public string ExePath;
    }

    internal sealed class FatalPatchTransactionException : InvalidOperationException
    {
        public FatalPatchTransactionException(string message, Exception inner = null)
            : base(message, inner)
        {
        }
    }

    internal sealed class Options
    {
        public bool ScanOnly;
        public bool AttachOnly;
        public bool SelfTest;
        public bool NoCache;
        public string ExeOverride;
        public string DllOverride;
        public uint? SourceOverride;
        public uint TargetVersion = Program.DefaultTargetVersionHex;
        public double TimeoutSec = 15.0;
        public HashSet<int> ExcludeIndices = new HashSet<int>();
        public List<string> PassthroughArgs = new List<string>();
    }

    internal static class Native
    {
        public const uint TH32CS_SNAPPROCESS = 0x00000002;
        public const uint TH32CS_SNAPMODULE = 0x00000008;
        public const uint TH32CS_SNAPMODULE32 = 0x00000010;
        public static readonly IntPtr INVALID_HANDLE_VALUE = new IntPtr(-1);

        public const int ERROR_ACCESS_DENIED = 5;
        public const int STD_INPUT_HANDLE = -10;
        public const int STD_OUTPUT_HANDLE = -11;
        public const int STD_ERROR_HANDLE = -12;
        public const uint FILE_TYPE_UNKNOWN = 0x0000;
        public const uint HANDLE_FLAG_INHERIT = 0x00000001;

        public const uint WAIT_OBJECT_0 = 0x00000000;
        public const uint WAIT_TIMEOUT = 0x00000102;
        public const uint WAIT_FAILED = 0xFFFFFFFF;

        public const uint PROCESS_VM_OPERATION = 0x0008;
        public const uint PROCESS_VM_READ = 0x0010;
        public const uint PROCESS_VM_WRITE = 0x0020;
        public const uint PROCESS_QUERY_INFORMATION = 0x0400;
        public const uint PROCESS_SUSPEND_RESUME = 0x0800;
        public const uint PROCESS_QUERY_LIMITED_INFORMATION = 0x1000;
        public const uint PROCESS_SYNCHRONIZE = 0x00100000;
        public const uint PROCESS_PATCH_ACCESS =
            PROCESS_VM_OPERATION | PROCESS_VM_READ | PROCESS_VM_WRITE |
            PROCESS_QUERY_INFORMATION | PROCESS_SUSPEND_RESUME | PROCESS_SYNCHRONIZE;

        public const uint PAGE_READONLY = 0x02;
        public const uint PAGE_READWRITE = 0x04;
        public const uint PAGE_EXECUTE_READ = 0x20;
        public const uint PAGE_EXECUTE_READWRITE = 0x40;
        public const uint MEM_COMMIT = 0x1000;
        public const uint MEM_RESERVE = 0x2000;
        public const uint MEM_RELEASE = 0x8000;

        public const uint MB_OK = 0x00000000;
        public const uint MB_ICONERROR = 0x00000010;

        public const int SW_RESTORE = 9;

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        public struct PROCESSENTRY32W
        {
            public uint dwSize;
            public uint cntUsage;
            public uint th32ProcessID;
            public UIntPtr th32DefaultHeapID;
            public uint th32ModuleID;
            public uint cntThreads;
            public uint th32ParentProcessID;
            public int pcPriClassBase;
            public uint dwFlags;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)]
            public string szExeFile;
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        public struct MODULEENTRY32W
        {
            public uint dwSize;
            public uint th32ModuleID;
            public uint th32ProcessID;
            public uint GlblcntUsage;
            public uint ProccntUsage;
            public IntPtr modBaseAddr;
            public uint modBaseSize;
            public IntPtr hModule;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)]
            public string szModule;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)]
            public string szExePath;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct MEMORY_BASIC_INFORMATION
        {
            public IntPtr BaseAddress;
            public IntPtr AllocationBase;
            public uint AllocationProtect;
            public ushort PartitionId;
            public UIntPtr RegionSize;
            public uint State;
            public uint Protect;
            public uint Type;
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        public struct STARTUPINFO
        {
            public int cb;
            public string lpReserved;
            public string lpDesktop;
            public string lpTitle;
            public int dwX;
            public int dwY;
            public int dwXSize;
            public int dwYSize;
            public int dwXCountChars;
            public int dwYCountChars;
            public int dwFillAttribute;
            public int dwFlags;
            public short wShowWindow;
            public short cbReserved2;
            public IntPtr lpReserved2;
            public IntPtr hStdInput;
            public IntPtr hStdOutput;
            public IntPtr hStdError;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct PROCESS_INFORMATION
        {
            public IntPtr hProcess;
            public IntPtr hThread;
            public uint dwProcessId;
            public uint dwThreadId;
        }

        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        public static extern bool CreateProcessW(
            string lpApplicationName,
            StringBuilder lpCommandLine,
            IntPtr lpProcessAttributes,
            IntPtr lpThreadAttributes,
            bool bInheritHandles,
            uint dwCreationFlags,
            IntPtr lpEnvironment,
            string lpCurrentDirectory,
            ref STARTUPINFO lpStartupInfo,
            out PROCESS_INFORMATION lpProcessInformation);

        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern uint WaitForSingleObject(IntPtr hHandle, uint dwMilliseconds);

        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern IntPtr GetStdHandle(int nStdHandle);

        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern uint GetFileType(IntPtr hFile);

        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern bool SetHandleInformation(IntPtr hObject, uint dwMask, uint dwFlags);

        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern IntPtr CreateToolhelp32Snapshot(uint dwFlags, uint th32ProcessID);

        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        public static extern bool Process32FirstW(IntPtr hSnapshot, ref PROCESSENTRY32W lppe);

        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        public static extern bool Process32NextW(IntPtr hSnapshot, ref PROCESSENTRY32W lppe);

        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        public static extern bool Module32FirstW(IntPtr hSnapshot, ref MODULEENTRY32W lpme);

        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        public static extern bool Module32NextW(IntPtr hSnapshot, ref MODULEENTRY32W lpme);

        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern IntPtr OpenProcess(uint dwDesiredAccess, bool bInheritHandle, uint dwProcessId);

        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern bool CloseHandle(IntPtr hObject);

        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern IntPtr GetCurrentProcess();

        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        public static extern bool QueryFullProcessImageNameW(IntPtr hProcess, uint dwFlags, StringBuilder lpExeName, ref uint lpdwSize);

        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern bool ReadProcessMemory(IntPtr hProcess, IntPtr lpBaseAddress, byte[] lpBuffer, UIntPtr nSize, out UIntPtr lpNumberOfBytesRead);

        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern bool WriteProcessMemory(IntPtr hProcess, IntPtr lpBaseAddress, byte[] lpBuffer, UIntPtr nSize, out UIntPtr lpNumberOfBytesWritten);

        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern bool VirtualProtectEx(IntPtr hProcess, IntPtr lpAddress, UIntPtr dwSize, uint flNewProtect, out uint lpflOldProtect);

        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern bool FlushInstructionCache(IntPtr hProcess, IntPtr lpBaseAddress, UIntPtr dwSize);

        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern IntPtr VirtualAlloc(IntPtr lpAddress, UIntPtr dwSize, uint flAllocationType, uint flProtect);

        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern bool VirtualFree(IntPtr lpAddress, UIntPtr dwSize, uint dwFreeType);

        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern UIntPtr VirtualQueryEx(IntPtr hProcess, IntPtr lpAddress, out MEMORY_BASIC_INFORMATION lpBuffer, UIntPtr dwLength);

        [DllImport("ntdll.dll")]
        public static extern int NtSuspendProcess(IntPtr ProcessHandle);

        [DllImport("ntdll.dll")]
        public static extern int NtResumeProcess(IntPtr ProcessHandle);

        [DllImport("user32.dll", SetLastError = true)]
        public static extern uint WaitForInputIdle(IntPtr hProcess, uint dwMilliseconds);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        public static extern int MessageBoxW(IntPtr hWnd, string lpText, string lpCaption, uint uType);

        [DllImport("user32.dll")]
        public static extern bool IsIconic(IntPtr hWnd);

        [DllImport("user32.dll")]
        public static extern bool ShowWindowAsync(IntPtr hWnd, int nCmdShow);

        [DllImport("user32.dll")]
        public static extern bool SetForegroundWindow(IntPtr hWnd);
    }

    internal static class Program
    {
        // 默认伪装目标版本号：4.2.1.9 -> 0xF2542109
        // 以后官方提高最低登录版本门槛时，只需改这一行并重新运行 build_launcher.ps1（或传 --target 0x...）
        public const uint DefaultTargetVersionHex = 0xF2542109;

        private const int MinExpectedHits = 1;
        private const int MaxExpectedHits = 32;
        private const int ContextBefore = 4;
        private const int ContextAfter = 4;
        private const long PageSize = 4096;
        private const int PollIntervalMs = 15;
        private const uint WaitInputIdleMs = 250;
        private const int MutexWaitMs = 20000;

        private static readonly byte[][] KnownPrefixes2B = new byte[][]
        {
            new byte[] { 0x41, 0xB8 }, // mov r8d, imm32
            new byte[] { 0x41, 0xB9 }, // mov r9d, imm32
            new byte[] { 0x41, 0xBA }, // mov r10d, imm32
            new byte[] { 0x41, 0xBB }, // mov r11d, imm32
            new byte[] { 0x48, 0xB8 }, // mov rax, imm64 (low 32)
            new byte[] { 0x81, 0xF8 }, // cmp eax, imm32
            new byte[] { 0x81, 0xF9 }, // cmp ecx, imm32
            new byte[] { 0x81, 0xFA }, // cmp edx, imm32
            new byte[] { 0x81, 0xFB }, // cmp ebx, imm32
            new byte[] { 0x81, 0xFE }, // cmp esi, imm32
            new byte[] { 0x81, 0xFF }, // cmp edi, imm32
        };

        private static readonly byte[] KnownPrefixes1B = new byte[]
        {
            0xB8, 0xB9, 0xBA, 0xBB, 0xBE, 0xBF
        };

        private static string BaseDir
        {
            get { return AppDomain.CurrentDomain.BaseDirectory; }
        }

        private static string CacheFile
        {
            get { return Path.Combine(BaseDir, "rva_cache_native.txt"); }
        }

        private static string LogFile
        {
            get { return Path.Combine(BaseDir, "weixin_launcher.log"); }
        }

        private static bool IsStdHandleWritable(int stdHandleId)
        {
            IntPtr h = Native.GetStdHandle(stdHandleId);
            if (h == IntPtr.Zero || h == Native.INVALID_HANDLE_VALUE)
            {
                return false;
            }
            uint ft = Native.GetFileType(h);
            return ft != Native.FILE_TYPE_UNKNOWN;
        }

        private static bool _suppressFileLog;

        private static void ClearStdHandleInheritance(int stdHandleId)
        {
            IntPtr h = Native.GetStdHandle(stdHandleId);
            if (h != IntPtr.Zero && h != Native.INVALID_HANDLE_VALUE)
            {
                Native.SetHandleInformation(h, Native.HANDLE_FLAG_INHERIT, 0);
            }
        }

        private static void ConfigureUtf8StdStreams()
        {
            // 清除标准句柄可继承标志，防止拉起的 Weixin.exe 继承父进程重定向管道写端导致调用方阻塞等待 EOF
            ClearStdHandleInheritance(Native.STD_INPUT_HANDLE);
            ClearStdHandleInheritance(Native.STD_OUTPUT_HANDLE);
            ClearStdHandleInheritance(Native.STD_ERROR_HANDLE);

            Encoding utf8 = new UTF8Encoding(false);
            if (IsStdHandleWritable(Native.STD_OUTPUT_HANDLE))
            {
                try
                {
                    Console.SetOut(new StreamWriter(Console.OpenStandardOutput(), utf8) { AutoFlush = true });
                }
                catch
                {
                }
            }
            if (IsStdHandleWritable(Native.STD_ERROR_HANDLE))
            {
                try
                {
                    Console.SetError(new StreamWriter(Console.OpenStandardError(), utf8) { AutoFlush = true });
                }
                catch
                {
                }
            }
        }

        private static void SafeWriteStdout(string text)
        {
            if (!IsStdHandleWritable(Native.STD_OUTPUT_HANDLE)) return;
            try
            {
                Console.WriteLine(text);
            }
            catch
            {
                // 隔离任何标准输出 I/O 异常，绝不干扰主逻辑或回滚
            }
        }

        private static void Log(string level, string message)
        {
            string line = string.Format(
                CultureInfo.InvariantCulture,
                "{0:yyyy-MM-dd HH:mm:ss,fff} [{1}] [Native] {2}",
                DateTime.Now,
                level,
                message);
            if (!_suppressFileLog)
            {
                try
                {
                    File.AppendAllText(LogFile, line + Environment.NewLine, new UTF8Encoding(false));
                }
                catch
                {
                    // 日志目录不可写时不阻断启动或回滚
                }
            }
            SafeWriteStdout(line);
        }

        private static void ReportFatalError(string message)
        {
            if (IsStdHandleWritable(Native.STD_ERROR_HANDLE))
            {
                try
                {
                    Console.Error.WriteLine(message);
                    return;
                }
                catch
                {
                }
            }
            Native.MessageBoxW(
                IntPtr.Zero,
                message + "\n\n详细日志：\n" + LogFile,
                "微信 4.x 原生启动器失败",
                Native.MB_OK | Native.MB_ICONERROR);
        }

        [STAThread]
        public static int Main(string[] args)
        {
            ConfigureUtf8StdStreams();
            if (args != null)
            {
                for (int i = 0; i < args.Length; i++)
                {
                    if (string.Equals(args[i], "--scan", StringComparison.OrdinalIgnoreCase))
                    {
                        _suppressFileLog = true;
                        break;
                    }
                }
            }
            Stopwatch totalSw = Stopwatch.StartNew();
            try
            {
                if (IntPtr.Size != 8)
                {
                    throw new InvalidOperationException("必须以 64 位进程运行，无法可靠操作 64 位 Weixin.exe。");
                }

                Options opt = ParseArgs(args);

                if (opt.SelfTest)
                {
                    return RunSelfTests();
                }
                if (opt.ScanOnly)
                {
                    return RunScan(opt);
                }
                return RunLaunchOrAttach(opt, totalSw);
            }
            catch (Exception ex)
            {
                Log("ERROR", "执行失败: " + ex.ToString());
                ReportFatalError(ex.Message);
                return 1;
            }
        }

        private static string RequireArgValue(string[] args, ref int index, string flagName)
        {
            if (index + 1 >= args.Length)
            {
                throw new ArgumentException("参数 " + flagName + " 缺少值。");
            }
            string val = args[++index];
            if (string.IsNullOrWhiteSpace(val) || val.StartsWith("--", StringComparison.Ordinal))
            {
                throw new ArgumentException("参数 " + flagName + " 的值无效: " + val);
            }
            return val;
        }

        private static Options ParseArgs(string[] args)
        {
            Options opt = new Options();
            for (int i = 0; i < args.Length; i++)
            {
                string a = args[i];
                if (string.Equals(a, "--scan", StringComparison.OrdinalIgnoreCase))
                {
                    opt.ScanOnly = true;
                }
                else if (string.Equals(a, "--attach", StringComparison.OrdinalIgnoreCase))
                {
                    opt.AttachOnly = true;
                }
                else if (string.Equals(a, "--self-test", StringComparison.OrdinalIgnoreCase))
                {
                    opt.SelfTest = true;
                }
                else if (string.Equals(a, "--no-cache", StringComparison.OrdinalIgnoreCase))
                {
                    opt.NoCache = true;
                }
                else if (string.Equals(a, "--exe", StringComparison.OrdinalIgnoreCase))
                {
                    opt.ExeOverride = RequireArgValue(args, ref i, "--exe");
                }
                else if (string.Equals(a, "--dll", StringComparison.OrdinalIgnoreCase))
                {
                    opt.DllOverride = RequireArgValue(args, ref i, "--dll");
                }
                else if (string.Equals(a, "--source", StringComparison.OrdinalIgnoreCase))
                {
                    opt.SourceOverride = ParseUInt32(RequireArgValue(args, ref i, "--source"));
                }
                else if (string.Equals(a, "--target", StringComparison.OrdinalIgnoreCase))
                {
                    opt.TargetVersion = ParseUInt32(RequireArgValue(args, ref i, "--target"));
                }
                else if (string.Equals(a, "--timeout", StringComparison.OrdinalIgnoreCase))
                {
                    string rawT = RequireArgValue(args, ref i, "--timeout");
                    double t;
                    if (!double.TryParse(rawT, NumberStyles.Float, CultureInfo.InvariantCulture, out t) ||
                        double.IsNaN(t) || double.IsInfinity(t) || t <= 0.0 || t > 300.0)
                    {
                        throw new ArgumentException("无效的 --timeout 参数（允许范围 0~300 秒）: " + rawT);
                    }
                    opt.TimeoutSec = t;
                }
                else if (string.Equals(a, "--exclude", StringComparison.OrdinalIgnoreCase))
                {
                    string raw = RequireArgValue(args, ref i, "--exclude");
                    foreach (string part in raw.Split(new char[] { ',' }, StringSplitOptions.RemoveEmptyEntries))
                    {
                        int idx;
                        if (!int.TryParse(part.Trim(), NumberStyles.Integer, CultureInfo.InvariantCulture, out idx) || idx < 0)
                        {
                            throw new ArgumentException("无效的 --exclude 序号: " + part);
                        }
                        opt.ExcludeIndices.Add(idx);
                    }
                }
                else if (a.StartsWith("--scene=", StringComparison.OrdinalIgnoreCase))
                {
                    opt.PassthroughArgs.Add(a);
                }
                else
                {
                    throw new ArgumentException("不支持的命令行参数: " + a);
                }
            }
            return opt;
        }

        private static string QuoteWin32Arg(string arg)
        {
            if (string.IsNullOrEmpty(arg)) return "\"\"";
            bool needsQuotes = false;
            for (int i = 0; i < arg.Length; i++)
            {
                char c = arg[i];
                if (c == ' ' || c == '\t' || c == '"' || c == '\n' || c == '\r')
                {
                    needsQuotes = true;
                    break;
                }
            }
            if (!needsQuotes) return arg;

            StringBuilder sb = new StringBuilder();
            sb.Append('"');
            int backslashes = 0;
            for (int i = 0; i < arg.Length; i++)
            {
                char c = arg[i];
                if (c == '\\')
                {
                    backslashes++;
                }
                else if (c == '"')
                {
                    sb.Append('\\', backslashes * 2 + 1);
                    sb.Append('"');
                    backslashes = 0;
                }
                else
                {
                    if (backslashes > 0)
                    {
                        sb.Append('\\', backslashes);
                        backslashes = 0;
                    }
                    sb.Append(c);
                }
            }
            if (backslashes > 0)
            {
                sb.Append('\\', backslashes * 2);
            }
            sb.Append('"');
            return sb.ToString();
        }

        private static string BuildPassthroughArgs(Options opt)
        {
            if (opt.PassthroughArgs.Count == 0) return "--scene=desktop";
            List<string> encoded = new List<string>(opt.PassthroughArgs.Count);
            foreach (string a in opt.PassthroughArgs)
            {
                encoded.Add(QuoteWin32Arg(a));
            }
            return string.Join(" ", encoded);
        }

        private static uint ParseUInt32(string raw)
        {
            string s = raw.Trim();
            if (s.StartsWith("0x", StringComparison.OrdinalIgnoreCase))
            {
                return uint.Parse(s.Substring(2), NumberStyles.HexNumber, CultureInfo.InvariantCulture);
            }
            return uint.Parse(s, NumberStyles.Integer, CultureInfo.InvariantCulture);
        }

        private static string NormalizePath(string path)
        {
            return Path.GetFullPath(path).TrimEnd('\\').ToLowerInvariant();
        }

        private static string ComputeShortHash(string input)
        {
            using (SHA256 sha = SHA256.Create())
            {
                byte[] hash = sha.ComputeHash(Encoding.UTF8.GetBytes(input));
                StringBuilder sb = new StringBuilder(16);
                for (int i = 0; i < 8; i++) sb.Append(hash[i].ToString("x2", CultureInfo.InvariantCulture));
                return sb.ToString();
            }
        }

        private static Mutex AcquireNamedMutex(string name, int waitMs)
        {
            Mutex mtx = new Mutex(false, name);
            bool acquired = false;
            try
            {
                try
                {
                    acquired = mtx.WaitOne(waitMs);
                }
                catch (AbandonedMutexException)
                {
                    acquired = true;
                }
                if (!acquired)
                {
                    mtx.Dispose();
                    throw new TimeoutException("等待同路径启动器互斥锁超时（可能有另一个启动器实例正在处理微信）。");
                }
                return mtx;
            }
            catch
            {
                if (!acquired) mtx.Dispose();
                throw;
            }
        }

        private static void ReadWeixinRegistry(out string installPath, out uint? regVersion)
        {
            installPath = null;
            regVersion = null;
            using (RegistryKey key = Registry.CurrentUser.OpenSubKey(@"Software\Tencent\Weixin"))
            {
                if (key == null) return;
                object ip = key.GetValue("InstallPath");
                if (ip is string && !string.IsNullOrWhiteSpace((string)ip))
                {
                    installPath = ((string)ip).Trim();
                }
                object v = key.GetValue("Version");
                if (v is int)
                {
                    regVersion = unchecked((uint)(int)v);
                }
                else if (v is long)
                {
                    regVersion = unchecked((uint)(long)v);
                }
            }
        }

        private static int[] DecodeWeixin4VersionHex(uint ver)
        {
            if (((ver >> 20) & 0xFFF) != 0xF25) return null;
            return new int[]
            {
                (int)((ver >> 16) & 0xF),
                (int)((ver >> 12) & 0xF),
                (int)((ver >> 8) & 0xF),
                (int)(ver & 0xFF)
            };
        }

        private static string ResolveWeixinExe(string overridePath)
        {
            List<string> candidates = new List<string>();
            if (!string.IsNullOrWhiteSpace(overridePath)) candidates.Add(overridePath);
            string regInstall;
            uint? regVer;
            ReadWeixinRegistry(out regInstall, out regVer);
            if (!string.IsNullOrWhiteSpace(regInstall))
            {
                candidates.Add(Path.Combine(regInstall, "Weixin.exe"));
            }
            candidates.Add(@"C:\Program Files\Tencent\Weixin\Weixin.exe");
            candidates.Add(@"D:\Program Files\Tencent\Weixin\Weixin.exe");

            foreach (string c in candidates)
            {
                if (File.Exists(c)) return Path.GetFullPath(c);
            }
            throw new FileNotFoundException("未找到 Weixin.exe，请通过 --exe 指定路径。");
        }

        private static string FindDiskWeixinDll(string installDir, uint? regVer)
        {
            List<FileInfo> dlls = new List<FileInfo>();
            if (Directory.Exists(installDir))
            {
                foreach (string sub in Directory.GetDirectories(installDir, "4.*"))
                {
                    string cand = Path.Combine(sub, "Weixin.dll");
                    if (File.Exists(cand)) dlls.Add(new FileInfo(cand));
                }
            }
            if (dlls.Count == 0)
            {
                string direct = Path.Combine(installDir, "Weixin.dll");
                if (File.Exists(direct)) return Path.GetFullPath(direct);
                throw new FileNotFoundException("未在安装目录找到 4.*\\Weixin.dll: " + installDir);
            }
            dlls.Sort((a, b) => b.LastWriteTimeUtc.CompareTo(a.LastWriteTimeUtc));
            if (regVer.HasValue)
            {
                int[] dec = DecodeWeixin4VersionHex(regVer.Value);
                if (dec != null)
                {
                    string expectedDir = string.Format(CultureInfo.InvariantCulture, "{0}.{1}.{2}.{3}", dec[0], dec[1], dec[2], dec[3]);
                    foreach (FileInfo fi in dlls)
                    {
                        if (fi.Directory != null && string.Equals(fi.Directory.Name, expectedDir, StringComparison.OrdinalIgnoreCase))
                        {
                            return fi.FullName;
                        }
                    }
                }
            }
            return dlls[0].FullName;
        }

        private static string VerifyVersionConsistency(string dllPath, uint sourceVer, bool fromRegistry)
        {
            FileVersionInfo fvi = FileVersionInfo.GetVersionInfo(dllPath);
            int[] fileVer = new int[] { fvi.FileMajorPart, fvi.FileMinorPart, fvi.FileBuildPart, fvi.FilePrivatePart };
            string fileVerStr = string.Format(CultureInfo.InvariantCulture, "{0}.{1}.{2}.{3}", fileVer[0], fileVer[1], fileVer[2], fileVer[3]);

            DirectoryInfo parent = Directory.GetParent(dllPath);
            if (parent != null && parent.Name.StartsWith("4.", StringComparison.Ordinal) &&
                !string.Equals(parent.Name, fileVerStr, StringComparison.OrdinalIgnoreCase))
            {
                throw new InvalidOperationException(
                    string.Format(CultureInfo.InvariantCulture, "Weixin.dll 目录名 ({0}) 与文件版本 ({1}) 不一致，拒绝写入。", parent.Name, fileVerStr));
            }

            int[] decoded = DecodeWeixin4VersionHex(sourceVer);
            if (decoded != null && fileVer[2] < 16)
            {
                bool match = decoded[0] == fileVer[0] && decoded[1] == fileVer[1] && decoded[2] == fileVer[2] && decoded[3] == fileVer[3];
                if (!match)
                {
                    string msg = string.Format(
                        CultureInfo.InvariantCulture,
                        "源版本 0x{0:X8} 解码为 {1}.{2}.{3}.{4}，但实际加载的 {5} 文件版本为 {6}。",
                        sourceVer, decoded[0], decoded[1], decoded[2], decoded[3], dllPath, fileVerStr);
                    if (fromRegistry)
                    {
                        throw new InvalidOperationException(msg + " 存在注册表与 DLL 不一致，已拒绝写入。");
                    }
                    Log("WARNING", msg + "（显式指定 --source，继续扫描）");
                }
            }
            return fileVerStr;
        }

        private static void ParsePeTextSectionHeader(byte[] head, long fileLength, out uint vaddr, out uint vsize, out uint rawPtr, out uint rawSize)
        {
            if (head.Length < 0x100 || head[0] != (byte)'M' || head[1] != (byte)'Z')
            {
                throw new InvalidDataException("无效 PE 文件（缺少 MZ 头）");
            }
            uint eLfanew = BitConverter.ToUInt32(head, 0x3C);
            if (eLfanew + 24 > (uint)head.Length ||
                head[eLfanew] != (byte)'P' || head[eLfanew + 1] != (byte)'E' || head[eLfanew + 2] != 0 || head[eLfanew + 3] != 0)
            {
                throw new InvalidDataException("无效 PE 文件（缺少 PE 签名）");
            }
            ushort machine = BitConverter.ToUInt16(head, (int)eLfanew + 4);
            if (machine != 0x8664)
            {
                throw new InvalidDataException(string.Format(CultureInfo.InvariantCulture, "目标 DLL 非 64 位 PE (Machine=0x{0:X4})", machine));
            }
            ushort numSections = BitConverter.ToUInt16(head, (int)eLfanew + 6);
            ushort optSize = BitConverter.ToUInt16(head, (int)eLfanew + 20);
            int secTableOff = (int)eLfanew + 24 + optSize;
            if (secTableOff + numSections * 40 > head.Length)
            {
                throw new InvalidDataException("PE 节区表超出预读头部范围");
            }
            for (int i = 0; i < numSections; i++)
            {
                int o = secTableOff + i * 40;
                string name = Encoding.ASCII.GetString(head, o, 8).TrimEnd('\0');
                if (name == ".text")
                {
                    vsize = BitConverter.ToUInt32(head, o + 8);
                    vaddr = BitConverter.ToUInt32(head, o + 12);
                    rawSize = BitConverter.ToUInt32(head, o + 16);
                    rawPtr = BitConverter.ToUInt32(head, o + 20);
                    if (rawSize == 0 || (long)rawPtr + rawSize > fileLength)
                    {
                        throw new InvalidDataException(".text 节区原始数据范围无效");
                    }
                    return;
                }
            }
            throw new InvalidDataException("未在 PE 中找到 .text 节区");
        }

        private static void GetTextRvaBounds(string dllPath, out int textStart, out int textEnd)
        {
            FileInfo fi = new FileInfo(dllPath);
            byte[] head = new byte[(int)Math.Min(65536L, fi.Length)];
            using (FileStream fs = File.OpenRead(dllPath))
            {
                int read = fs.Read(head, 0, head.Length);
                if (read < 0x100) throw new InvalidDataException("无法读取 PE 头");
            }
            uint vaddr, vsize, rawPtr, rawSize;
            ParsePeTextSectionHeader(head, fi.Length, out vaddr, out vsize, out rawPtr, out rawSize);
            textStart = checked((int)vaddr);
            textEnd = checked((int)(vaddr + Math.Max(vsize, rawSize)));
        }

        private static string ClassifyOpcodePrefix(byte[] data, int off)
        {
            if (off >= 2)
            {
                byte b0 = data[off - 2];
                byte b1 = data[off - 1];
                for (int i = 0; i < KnownPrefixes2B.Length; i++)
                {
                    if (KnownPrefixes2B[i][0] == b0 && KnownPrefixes2B[i][1] == b1)
                    {
                        return b0.ToString("x2", CultureInfo.InvariantCulture) + b1.ToString("x2", CultureInfo.InvariantCulture);
                    }
                }
            }
            if (off >= 1)
            {
                byte b = data[off - 1];
                for (int i = 0; i < KnownPrefixes1B.Length; i++)
                {
                    if (KnownPrefixes1B[i] == b)
                    {
                        return b.ToString("x2", CultureInfo.InvariantCulture);
                    }
                }
            }
            return null;
        }

        private static void ValidatePatchSite(PatchSite site, int textStart, int textEnd, uint? expectedSourceVer)
        {
            if (site == null) throw new InvalidDataException("PatchSite 为空");
            if (site.Index < 0 || site.FileOffset < 0 || site.Rva < 0 || site.CtxRva < 0 || site.ImmRelOffset < 0)
            {
                throw new InvalidDataException("PatchSite 偏移字段包含负值");
            }
            if (site.ExpectedCtx == null || site.ExpectedCtx.Length < 4)
            {
                throw new InvalidDataException("PatchSite 上下文长度不足 4 字节");
            }
            if (site.ImmRelOffset + 4 > site.ExpectedCtx.Length)
            {
                throw new InvalidDataException("PatchSite ImmRelOffset 越界");
            }
            if (site.Rva != site.CtxRva + site.ImmRelOffset)
            {
                throw new InvalidDataException(string.Format(
                    CultureInfo.InvariantCulture,
                    "PatchSite #{0} 地址关系异常: rva=0x{1:X} != ctx_rva(0x{2:X}) + {3}",
                    site.Index, site.Rva, site.CtxRva, site.ImmRelOffset));
            }
            if (textEnd > textStart)
            {
                if (site.CtxRva < textStart || site.CtxRva + site.ExpectedCtx.Length > textEnd ||
                    site.Rva < textStart || site.Rva + 4 > textEnd)
                {
                    throw new InvalidDataException(string.Format(
                        CultureInfo.InvariantCulture,
                        "PatchSite #{0} 超出 .text 边界 [0x{1:X}, 0x{2:X})",
                        site.Index, textStart, textEnd));
                }
            }
            if (expectedSourceVer.HasValue)
            {
                uint imm = BitConverter.ToUInt32(site.ExpectedCtx, site.ImmRelOffset);
                if (imm != expectedSourceVer.Value)
                {
                    throw new InvalidDataException(string.Format(
                        CultureInfo.InvariantCulture,
                        "PatchSite #{0} 缓存上下文与源版本号不一致", site.Index));
                }
            }
        }

        private static List<PatchSite> ScanTextForVersion(string dllPath, uint sourceVer, out List<int> unclassifiedOffsets)
        {
            byte[] data = File.ReadAllBytes(dllPath);
            uint vaddr, vsize, rawPtr, rawSize;
            ParsePeTextSectionHeader(data, data.Length, out vaddr, out vsize, out rawPtr, out rawSize);

            int secStart = checked((int)rawPtr);
            int secEnd = checked((int)(rawPtr + rawSize));
            int textStart = checked((int)vaddr);
            int textEnd = checked((int)(vaddr + Math.Max(vsize, rawSize)));

            byte p0 = (byte)(sourceVer & 0xFF);
            byte p1 = (byte)((sourceVer >> 8) & 0xFF);
            byte p2 = (byte)((sourceVer >> 16) & 0xFF);
            byte p3 = (byte)((sourceVer >> 24) & 0xFF);

            List<PatchSite> sites = new List<PatchSite>();
            unclassifiedOffsets = new List<int>();

            int limit = secEnd - 4;
            for (int i = secStart; i <= limit; i++)
            {
                if (data[i] == p0 && data[i + 1] == p1 && data[i + 2] == p2 && data[i + 3] == p3)
                {
                    string op = ClassifyOpcodePrefix(data, i);
                    if (op == null)
                    {
                        unclassifiedOffsets.Add(i);
                        continue;
                    }
                    int rva = textStart + (i - secStart);
                    int ctxStart = Math.Max(secStart, i - ContextBefore);
                    int ctxEnd = Math.Min(secEnd, i + 4 + ContextAfter);
                    int ctxLen = ctxEnd - ctxStart;
                    byte[] ctx = new byte[ctxLen];
                    Buffer.BlockCopy(data, ctxStart, ctx, 0, ctxLen);

                    PatchSite site = new PatchSite
                    {
                        Index = sites.Count,
                        FileOffset = i,
                        Rva = rva,
                        CtxRva = textStart + (ctxStart - secStart),
                        ImmRelOffset = i - ctxStart,
                        ExpectedCtx = ctx,
                        OpcodeHint = op
                    };
                    ValidatePatchSite(site, textStart, textEnd, sourceVer);
                    sites.Add(site);
                }
            }
            return sites;
        }

        private static string BytesToHex(byte[] b)
        {
            StringBuilder sb = new StringBuilder(b.Length * 2);
            for (int i = 0; i < b.Length; i++) sb.Append(b[i].ToString("x2", CultureInfo.InvariantCulture));
            return sb.ToString();
        }

        private static byte[] HexToBytes(string hex)
        {
            if (string.IsNullOrEmpty(hex) || (hex.Length & 1) != 0) throw new InvalidDataException("无效 Hex 字符串");
            byte[] res = new byte[hex.Length / 2];
            for (int i = 0; i < res.Length; i++)
            {
                res[i] = byte.Parse(hex.Substring(i * 2, 2), NumberStyles.HexNumber, CultureInfo.InvariantCulture);
            }
            return res;
        }

        private static List<PatchSite> LoadOrScanSites(
            string dllPath,
            uint sourceVer,
            bool useCache,
            out int textStart,
            out int textEnd,
            out int unclassifiedCount)
        {
            GetTextRvaBounds(dllPath, out textStart, out textEnd);
            FileInfo fi = new FileInfo(dllPath);
            string cacheKey = string.Format(
                CultureInfo.InvariantCulture,
                "{0}|{1}|{2}|0x{3:X8}",
                NormalizePath(dllPath), fi.Length, fi.LastWriteTimeUtc.Ticks, sourceVer);

            if (useCache && File.Exists(CacheFile))
            {
                try
                {
                    string[] lines = File.ReadAllLines(CacheFile, Encoding.UTF8);
                    if (lines.Length >= 2 && string.Equals(lines[0].Trim(), "KEY=" + cacheKey, StringComparison.Ordinal))
                    {
                        List<PatchSite> cached = new List<PatchSite>();
                        int unc = 0;
                        for (int i = 1; i < lines.Length; i++)
                        {
                            string ln = lines[i].Trim();
                            if (ln.Length == 0) continue;
                            if (ln.StartsWith("UNCLASSIFIED=", StringComparison.Ordinal))
                            {
                                unc = int.Parse(ln.Substring("UNCLASSIFIED=".Length), CultureInfo.InvariantCulture);
                                continue;
                            }
                            string[] parts = ln.Split('|');
                            if (parts.Length != 7) throw new InvalidDataException("缓存行字段数异常");
                            PatchSite s = new PatchSite
                            {
                                Index = int.Parse(parts[0], CultureInfo.InvariantCulture),
                                FileOffset = int.Parse(parts[1], CultureInfo.InvariantCulture),
                                Rva = int.Parse(parts[2], CultureInfo.InvariantCulture),
                                CtxRva = int.Parse(parts[3], CultureInfo.InvariantCulture),
                                ImmRelOffset = int.Parse(parts[4], CultureInfo.InvariantCulture),
                                OpcodeHint = parts[5],
                                ExpectedCtx = HexToBytes(parts[6])
                            };
                            ValidatePatchSite(s, textStart, textEnd, sourceVer);
                            cached.Add(s);
                        }
                        if (cached.Count > 0)
                        {
                            unclassifiedCount = unc;
                            Log("INFO", string.Format(CultureInfo.InvariantCulture, "命中本地 RVA 缓存（{0} 处）。", cached.Count));
                            return cached;
                        }
                    }
                }
                catch (Exception ex)
                {
                    Log("WARNING", "本地缓存无效，将重新扫描: " + ex.Message);
                }
            }

            Stopwatch sw = Stopwatch.StartNew();
            List<int> uncList;
            List<PatchSite> sites = ScanTextForVersion(dllPath, sourceVer, out uncList);
            sw.Stop();
            unclassifiedCount = uncList.Count;
            Log("INFO", string.Format(
                CultureInfo.InvariantCulture,
                "完成 .text 扫描（{0} ms）：已知指令 {1} 处，未归类 {2} 处。",
                sw.ElapsedMilliseconds, sites.Count, unclassifiedCount));

            if (useCache && sites.Count > 0)
            {
                string tmp = Path.Combine(BaseDir, "rva_cache_native." + Guid.NewGuid().ToString("N") + ".tmp");
                string cacheMutexName = @"Local\WeixinLauncherCache_" + ComputeShortHash(NormalizePath(CacheFile));
                try
                {
                    StringBuilder sb = new StringBuilder();
                    sb.AppendLine("KEY=" + cacheKey);
                    sb.AppendLine("UNCLASSIFIED=" + unclassifiedCount.ToString(CultureInfo.InvariantCulture));
                    foreach (PatchSite s in sites)
                    {
                        sb.AppendFormat(
                            CultureInfo.InvariantCulture,
                            "{0}|{1}|{2}|{3}|{4}|{5}|{6}",
                            s.Index, s.FileOffset, s.Rva, s.CtxRva, s.ImmRelOffset, s.OpcodeHint, BytesToHex(s.ExpectedCtx));
                        sb.AppendLine();
                    }
                    File.WriteAllText(tmp, sb.ToString(), new UTF8Encoding(false));

                    using (AcquireNamedMutex(cacheMutexName, 5000))
                    {
                        if (File.Exists(CacheFile))
                        {
                            File.Replace(tmp, CacheFile, null, true);
                        }
                        else
                        {
                            File.Move(tmp, CacheFile);
                        }
                    }
                }
                catch (Exception ex)
                {
                    Log("WARNING", "写入 RVA 缓存失败（不影响本次运行）: " + ex.Message);
                }
                finally
                {
                    try { if (File.Exists(tmp)) File.Delete(tmp); } catch { }
                }
            }
            return sites;
        }

        private static string GetProcessImagePathFromHandle(IntPtr hProc)
        {
            uint len = 32768;
            StringBuilder sb = new StringBuilder((int)len);
            if (!Native.QueryFullProcessImageNameW(hProc, 0, sb, ref len))
            {
                return null;
            }
            return sb.ToString();
        }

        private static string GetProcessImagePath(uint pid)
        {
            IntPtr h = Native.OpenProcess(Native.PROCESS_QUERY_LIMITED_INFORMATION, false, pid);
            if (h == IntPtr.Zero) return null;
            try
            {
                return GetProcessImagePathFromHandle(h);
            }
            finally
            {
                Native.CloseHandle(h);
            }
        }

        private static HashSet<uint> ListPidsByName(string exeName, string expectedExePath)
        {
            IntPtr snap = Native.CreateToolhelp32Snapshot(Native.TH32CS_SNAPPROCESS, 0);
            if (snap == Native.INVALID_HANDLE_VALUE)
            {
                throw new InvalidOperationException("CreateToolhelp32Snapshot(PROCESS) 失败 err=" + Marshal.GetLastWin32Error());
            }
            HashSet<uint> pids = new HashSet<uint>();
            string expectedNorm = expectedExePath != null ? NormalizePath(expectedExePath) : null;
            try
            {
                Native.PROCESSENTRY32W entry = new Native.PROCESSENTRY32W();
                entry.dwSize = (uint)Marshal.SizeOf(typeof(Native.PROCESSENTRY32W));
                bool ok = Native.Process32FirstW(snap, ref entry);
                while (ok)
                {
                    if (string.Equals(entry.szExeFile, exeName, StringComparison.OrdinalIgnoreCase))
                    {
                        if (expectedNorm != null)
                        {
                            string img = GetProcessImagePath(entry.th32ProcessID);
                            if (img != null && !string.Equals(NormalizePath(img), expectedNorm, StringComparison.Ordinal))
                            {
                                ok = Native.Process32NextW(snap, ref entry);
                                continue;
                            }
                        }
                        pids.Add(entry.th32ProcessID);
                    }
                    ok = Native.Process32NextW(snap, ref entry);
                }
            }
            finally
            {
                Native.CloseHandle(snap);
            }
            return pids;
        }

        private static ModuleInfo GetModuleInfo(uint pid, string moduleName, out int win32Err)
        {
            win32Err = 0;
            IntPtr snap = Native.CreateToolhelp32Snapshot(Native.TH32CS_SNAPMODULE | Native.TH32CS_SNAPMODULE32, pid);
            if (snap == Native.INVALID_HANDLE_VALUE)
            {
                win32Err = Marshal.GetLastWin32Error();
                return null;
            }
            try
            {
                Native.MODULEENTRY32W entry = new Native.MODULEENTRY32W();
                entry.dwSize = (uint)Marshal.SizeOf(typeof(Native.MODULEENTRY32W));
                bool ok = Native.Module32FirstW(snap, ref entry);
                while (ok)
                {
                    if (string.Equals(entry.szModule, moduleName, StringComparison.OrdinalIgnoreCase))
                    {
                        return new ModuleInfo
                        {
                            BaseAddr = entry.modBaseAddr,
                            BaseSize = entry.modBaseSize,
                            ExePath = entry.szExePath
                        };
                    }
                    ok = Native.Module32NextW(snap, ref entry);
                }
            }
            finally
            {
                Native.CloseHandle(snap);
            }
            return null;
        }

        private static Dictionary<uint, ModuleInfo> FindLoadedMainProcesses(string expectedExePath, out int lastErr)
        {
            Dictionary<uint, ModuleInfo> map = new Dictionary<uint, ModuleInfo>();
            lastErr = 0;
            foreach (uint pid in ListPidsByName("Weixin.exe", expectedExePath))
            {
                int err;
                ModuleInfo mod = GetModuleInfo(pid, "Weixin.dll", out err);
                if (mod != null)
                {
                    map[pid] = mod;
                }
                else if (err != 0)
                {
                    lastErr = err;
                }
            }
            return map;
        }

        private static byte[] ReadProcessBytes(IntPtr hProc, long addr, int size)
        {
            byte[] buf = new byte[size];
            UIntPtr readCount;
            if (!Native.ReadProcessMemory(hProc, new IntPtr(addr), buf, (UIntPtr)size, out readCount) ||
                readCount.ToUInt64() != (ulong)size)
            {
                throw new InvalidOperationException(string.Format(
                    CultureInfo.InvariantCulture,
                    "ReadProcessMemory 失败 addr=0x{0:X} size={1} err={2}",
                    addr, size, Marshal.GetLastWin32Error()));
            }
            return buf;
        }

        private static List<long> GetTouchedPageBases(long addr, int size)
        {
            List<long> pages = new List<long>();
            long cur = (addr / PageSize) * PageSize;
            long end = addr + size;
            while (cur < end)
            {
                pages.Add(cur);
                cur += PageSize;
            }
            return pages;
        }

        private static void EnsurePagesWritableForTransaction(
            IntPtr hProc,
            long addr,
            int size,
            Dictionary<long, uint> txOrigPageProts,
            List<long> txPageOrder)
        {
            foreach (long pageBase in GetTouchedPageBases(addr, size))
            {
                if (txOrigPageProts.ContainsKey(pageBase)) continue;
                uint oldProt;
                if (!Native.VirtualProtectEx(hProc, new IntPtr(pageBase), (UIntPtr)PageSize, Native.PAGE_EXECUTE_READWRITE, out oldProt))
                {
                    throw new InvalidOperationException(string.Format(
                        CultureInfo.InvariantCulture,
                        "VirtualProtectEx(RWX) 失败 page=0x{0:X} err={1}",
                        pageBase, Marshal.GetLastWin32Error()));
                }
                txOrigPageProts[pageBase] = oldProt;
                txPageOrder.Add(pageBase);
            }
        }

        private static void WriteRawBytes(IntPtr hProc, long addr, byte[] payload)
        {
            UIntPtr written;
            if (!Native.WriteProcessMemory(hProc, new IntPtr(addr), payload, (UIntPtr)payload.Length, out written) ||
                written.ToUInt64() != (ulong)payload.Length)
            {
                throw new InvalidOperationException(string.Format(
                    CultureInfo.InvariantCulture,
                    "WriteProcessMemory 失败 addr=0x{0:X} written={1}/{2} err={3}",
                    addr, written.ToUInt64(), payload.Length, Marshal.GetLastWin32Error()));
            }
        }

        private static List<string> RestoreAllTransactionPages(
            IntPtr hProc,
            Dictionary<long, uint> txOrigPageProts,
            List<long> txPageOrder)
        {
            List<string> errors = new List<string>();
            List<long> remaining = new List<long>();
            for (int i = txPageOrder.Count - 1; i >= 0; i--)
            {
                long pageBase = txPageOrder[i];
                uint origProt = txOrigPageProts[pageBase];
                uint dummy;
                if (!Native.VirtualProtectEx(hProc, new IntPtr(pageBase), (UIntPtr)PageSize, origProt, out dummy))
                {
                    remaining.Add(pageBase);
                    errors.Add(string.Format(
                        CultureInfo.InvariantCulture,
                        "恢复页保护失败 page=0x{0:X} orig=0x{1:X} err={2}",
                        pageBase, origProt, Marshal.GetLastWin32Error()));
                    continue;
                }
                Native.MEMORY_BASIC_INFORMATION mbi;
                UIntPtr qret = Native.VirtualQueryEx(
                    hProc,
                    new IntPtr(pageBase),
                    out mbi,
                    (UIntPtr)Marshal.SizeOf(typeof(Native.MEMORY_BASIC_INFORMATION)));
                if (qret == UIntPtr.Zero || mbi.Protect != origProt)
                {
                    remaining.Add(pageBase);
                    errors.Add(string.Format(
                        CultureInfo.InvariantCulture,
                        "页保护核验不符 page=0x{0:X} 预期=0x{1:X} 实际=0x{2:X}",
                        pageBase, origProt, qret == UIntPtr.Zero ? 0u : mbi.Protect));
                    continue;
                }
                txOrigPageProts.Remove(pageBase);
            }
            remaining.Reverse();
            txPageOrder.Clear();
            txPageOrder.AddRange(remaining);
            return errors;
        }

        private static bool BytesEqual(byte[] a, byte[] b)
        {
            if (a.Length != b.Length) return false;
            for (int i = 0; i < a.Length; i++)
            {
                if (a[i] != b[i]) return false;
            }
            return true;
        }

        private static Tuple<int, int> PatchMemoryTargets(
            IntPtr hProc,
            long baseAddr,
            long moduleSize,
            List<PatchSite> sites,
            uint sourceVer,
            uint targetVer,
            bool suspendProcess,
            int textStart,
            int textEnd,
            Action<IntPtr, long, byte[]> writeHookForTest = null,
            Func<IntPtr, long, int, byte[]> readHookForTest = null,
            Func<IntPtr, bool> flushHookForTest = null)
        {
            if (sites == null || sites.Count == 0)
            {
                throw new InvalidOperationException("待修补偏移列表为空。");
            }

            byte[] oldBytes = BitConverter.GetBytes(sourceVer);
            byte[] newBytes = BitConverter.GetBytes(targetVer);

            foreach (PatchSite s in sites)
            {
                ValidatePatchSite(s, textStart, textEnd, sourceVer);
                if ((long)s.CtxRva + s.ExpectedCtx.Length > moduleSize || (long)s.CtxRva + s.ImmRelOffset + 4 > moduleSize)
                {
                    throw new InvalidOperationException(string.Format(
                        CultureInfo.InvariantCulture,
                        "偏移 #{0} 超出模块映射范围 (modSize=0x{1:X})", s.Index, moduleSize));
                }
            }

            bool suspended = false;
            if (suspendProcess)
            {
                int st = Native.NtSuspendProcess(hProc);
                if (st != 0)
                {
                    throw new InvalidOperationException(string.Format(CultureInfo.InvariantCulture, "NtSuspendProcess 失败 NTSTATUS=0x{0:X8}", unchecked((uint)st)));
                }
                suspended = true;
            }

            Exception primaryEx = null;
            int appliedCount = 0;
            int alreadyCount = 0;
            string deferredRollbackLog = null;
            Dictionary<long, uint> txOrigPageProts = new Dictionary<long, uint>();
            List<long> txPageOrder = new List<long>();

            try
            {
                // 阶段 A：先核验每个目标立即数的完整状态（旧值或目标值），再校验所有上下文非立即数字节
                // 这样即使两个相邻 mov 指令的立即数彼此落入对方上下文窗口，连续幂等调用也能精确核对。
                Dictionary<int, byte[]> siteActualImmByRva = new Dictionary<int, byte[]>();
                List<Tuple<PatchSite, long, byte[]>> toWrite = new List<Tuple<PatchSite, long, byte[]>>();

                foreach (PatchSite s in sites)
                {
                    int writeRva = s.CtxRva + s.ImmRelOffset;
                    byte[] actualImm = readHookForTest != null
                        ? readHookForTest(hProc, baseAddr + writeRva, 4)
                        : ReadProcessBytes(hProc, baseAddr + writeRva, 4);

                    if (BytesEqual(actualImm, oldBytes))
                    {
                        siteActualImmByRva[writeRva] = oldBytes;
                        toWrite.Add(Tuple.Create(s, baseAddr + writeRva, oldBytes));
                    }
                    else if (BytesEqual(actualImm, newBytes))
                    {
                        siteActualImmByRva[writeRva] = newBytes;
                        alreadyCount++;
                    }
                    else
                    {
                        throw new InvalidOperationException(string.Format(
                            CultureInfo.InvariantCulture,
                            "目标立即数校验失败（#{0} RVA=0x{1:X}）：实际={2}",
                            s.Index, writeRva, BytesToHex(actualImm)));
                    }
                }

                // 按各点实际状态合成预期上下文并全量校验，确保其余字节 100% 吻合
                foreach (PatchSite s in sites)
                {
                    byte[] expectedCtx = (byte[])s.ExpectedCtx.Clone();
                    int ctxStartRva = s.CtxRva;
                    int ctxEndRva = ctxStartRva + expectedCtx.Length;

                    foreach (KeyValuePair<int, byte[]> kv in siteActualImmByRva)
                    {
                        int immStart = kv.Key;
                        int immEnd = immStart + 4;
                        int ovStart = Math.Max(ctxStartRva, immStart);
                        int ovEnd = Math.Min(ctxEndRva, immEnd);
                        if (ovStart < ovEnd)
                        {
                            for (int r = ovStart; r < ovEnd; r++)
                            {
                                expectedCtx[r - ctxStartRva] = kv.Value[r - immStart];
                            }
                        }
                    }

                    byte[] actualCtx = readHookForTest != null
                        ? readHookForTest(hProc, baseAddr + ctxStartRva, expectedCtx.Length)
                        : ReadProcessBytes(hProc, baseAddr + ctxStartRva, expectedCtx.Length);

                    if (!BytesEqual(actualCtx, expectedCtx))
                    {
                        throw new InvalidOperationException(string.Format(
                            CultureInfo.InvariantCulture,
                            "内存上下文校验失败（#{0} RVA=0x{1:X}）：预期={2} 实际={3}",
                            s.Index, s.Rva, BytesToHex(expectedCtx), BytesToHex(actualCtx)));
                    }
                }

                if (toWrite.Count > 0)
                {
                    // 阶段 B：事务级按页切 RWX -> 写前登记 -> 写入 -> 回读校验 -> 刷新指令缓存 -> 恢复全部页保护
                    List<Tuple<int, long, byte[]>> attempted = new List<Tuple<int, long, byte[]>>();
                    try
                    {
                        foreach (Tuple<PatchSite, long, byte[]> item in toWrite)
                        {
                            PatchSite s = item.Item1;
                            long addr = item.Item2;
                            byte[] origImm = item.Item3;

                            EnsurePagesWritableForTransaction(hProc, addr, 4, txOrigPageProts, txPageOrder);
                            attempted.Add(Tuple.Create(s.Index, addr, origImm));

                            if (writeHookForTest != null)
                            {
                                writeHookForTest(hProc, addr, newBytes);
                            }
                            else
                            {
                                WriteRawBytes(hProc, addr, newBytes);
                            }

                            byte[] verify = readHookForTest != null
                                ? readHookForTest(hProc, addr, 4)
                                : ReadProcessBytes(hProc, addr, 4);
                            if (!BytesEqual(verify, newBytes))
                            {
                                throw new InvalidOperationException(string.Format(
                                    CultureInfo.InvariantCulture,
                                    "回读校验失败（#{0} addr=0x{1:X}）：实际={2}",
                                    s.Index, addr, BytesToHex(verify)));
                            }
                        }

                        bool flushed = flushHookForTest != null
                            ? flushHookForTest(hProc)
                            : Native.FlushInstructionCache(hProc, IntPtr.Zero, UIntPtr.Zero);
                        if (!flushed)
                        {
                            throw new InvalidOperationException("FlushInstructionCache 失败 err=" + Marshal.GetLastWin32Error());
                        }

                        List<string> protErrors = RestoreAllTransactionPages(hProc, txOrigPageProts, txPageOrder);
                        if (protErrors.Count > 0)
                        {
                            throw new FatalPatchTransactionException("写入后恢复页保护失败: " + string.Join("; ", protErrors));
                        }

                        appliedCount = attempted.Count;
                    }
                    catch (Exception writeFailEx)
                    {
                        // 挂起期间不执行任何日志 I/O，先完成全部回滚、刷缓存与事务级页保护恢复
                        List<string> rbErrors = new List<string>();
                        for (int i = attempted.Count - 1; i >= 0; i--)
                        {
                            Tuple<int, long, byte[]> a = attempted[i];
                            try
                            {
                                foreach (long pg in GetTouchedPageBases(a.Item2, 4))
                                {
                                    uint dummy;
                                    if (!Native.VirtualProtectEx(hProc, new IntPtr(pg), (UIntPtr)PageSize, Native.PAGE_EXECUTE_READWRITE, out dummy))
                                    {
                                        throw new InvalidOperationException("回滚提权失败 page=0x" + pg.ToString("X", CultureInfo.InvariantCulture));
                                    }
                                }
                                WriteRawBytes(hProc, a.Item2, a.Item3);
                                byte[] rbVerify = ReadProcessBytes(hProc, a.Item2, 4);
                                if (!BytesEqual(rbVerify, a.Item3))
                                {
                                    rbErrors.Add(string.Format(CultureInfo.InvariantCulture, "#{0} 回读不符", a.Item1));
                                }
                            }
                            catch (Exception rbEx)
                            {
                                rbErrors.Add(string.Format(CultureInfo.InvariantCulture, "#{0} 异常({1})", a.Item1, rbEx.Message));
                            }
                        }

                        bool rbFlushed = flushHookForTest != null
                            ? flushHookForTest(hProc)
                            : Native.FlushInstructionCache(hProc, IntPtr.Zero, UIntPtr.Zero);
                        if (!rbFlushed)
                        {
                            rbErrors.Add("回滚后 FlushInstructionCache 失败");
                        }

                        if (txPageOrder.Count > 0)
                        {
                            rbErrors.AddRange(RestoreAllTransactionPages(hProc, txOrigPageProts, txPageOrder));
                        }

                        deferredRollbackLog = string.Format(
                            CultureInfo.InvariantCulture,
                            "写入事务失败并已执行 {0} 处回滚（回滚异常数={1}）。",
                            attempted.Count, rbErrors.Count);

                        if (rbErrors.Count > 0)
                        {
                            throw new FatalPatchTransactionException(writeFailEx.Message + "；且回滚不完整: " + string.Join("; ", rbErrors), writeFailEx);
                        }
                        throw;
                    }
                }
            }
            catch (Exception ex)
            {
                primaryEx = ex;
            }
            finally
            {
                string cleanupErr = null;
                if (txPageOrder.Count > 0)
                {
                    List<string> pe = RestoreAllTransactionPages(hProc, txOrigPageProts, txPageOrder);
                    if (pe.Count > 0) cleanupErr = string.Join("; ", pe);
                }

                string resumeErr = null;
                if (suspended)
                {
                    int rst = Native.NtResumeProcess(hProc);
                    if (rst != 0)
                    {
                        resumeErr = string.Format(CultureInfo.InvariantCulture, "NtResumeProcess 失败 NTSTATUS=0x{0:X8}", unchecked((uint)rst));
                    }
                }

                // 只有在目标进程已恢复运行后才输出诊断日志，彻底杜绝管道满阻塞导致微信卡在挂起态
                if (deferredRollbackLog != null)
                {
                    Log("ERROR", deferredRollbackLog);
                }
                if (resumeErr != null)
                {
                    Log("ERROR", resumeErr);
                }

                List<string> tailErrs = new List<string>();
                if (cleanupErr != null) tailErrs.Add(cleanupErr);
                if (resumeErr != null) tailErrs.Add(resumeErr);

                if (primaryEx != null && tailErrs.Count > 0)
                {
                    throw new FatalPatchTransactionException(primaryEx.Message + "；且清理失败: " + string.Join("; ", tailErrs), primaryEx);
                }
                if (primaryEx != null) throw primaryEx;
                if (tailErrs.Count > 0) throw new FatalPatchTransactionException(string.Join("; ", tailErrs));
            }

            return Tuple.Create(appliedCount, alreadyCount);
        }

        private static Tuple<int, int> PatchWeixinPid(
            uint pid,
            ModuleInfo mod,
            string expectedExePath,
            Options opt,
            bool waitIdleBeforePatch)
        {
            string dllPath = mod.ExePath;
            string regInstall;
            uint? regVer;
            ReadWeixinRegistry(out regInstall, out regVer);

            uint sourceVer;
            bool fromReg;
            if (opt.SourceOverride.HasValue)
            {
                sourceVer = opt.SourceOverride.Value;
                fromReg = false;
            }
            else if (regVer.HasValue)
            {
                sourceVer = regVer.Value;
                fromReg = true;
            }
            else
            {
                throw new InvalidOperationException("无法从注册表读取源版本号，请通过 --source 0x... 指定。");
            }

            string fileVerStr = VerifyVersionConsistency(dllPath, sourceVer, fromReg);
            if (sourceVer == opt.TargetVersion)
            {
                Log("INFO", string.Format(CultureInfo.InvariantCulture, "当前版本 {0} (0x{1:X8}) 与目标一致，跳过写入。", fileVerStr, sourceVer));
                return Tuple.Create(0, 0);
            }

            int textStart, textEnd, uncCount;
            List<PatchSite> sites = LoadOrScanSites(dllPath, sourceVer, !opt.NoCache, out textStart, out textEnd, out uncCount);
            if (uncCount > 0)
            {
                Log("WARNING", string.Format(CultureInfo.InvariantCulture, "发现 {0} 处未归类 .text 命中（已自动忽略）。", uncCount));
            }

            List<PatchSite> filtered = new List<PatchSite>();
            foreach (PatchSite s in sites)
            {
                if (!opt.ExcludeIndices.Contains(s.Index)) filtered.Add(s);
            }
            if (filtered.Count < MinExpectedHits || filtered.Count > MaxExpectedHits)
            {
                throw new InvalidOperationException(string.Format(
                    CultureInfo.InvariantCulture,
                    "有效命中数量异常（{0} 处，允许 {1}~{2}），已拒绝写入。",
                    filtered.Count, MinExpectedHits, MaxExpectedHits));
            }

            IntPtr hProc = Native.OpenProcess(Native.PROCESS_PATCH_ACCESS, false, pid);
            if (hProc == IntPtr.Zero)
            {
                throw new InvalidOperationException(string.Format(
                    CultureInfo.InvariantCulture, "OpenProcess(PID={0}) 失败 err={1}", pid, Marshal.GetLastWin32Error()));
            }
            try
            {
                string actualImg = GetProcessImagePathFromHandle(hProc);
                if (string.IsNullOrEmpty(actualImg))
                {
                    throw new InvalidOperationException("无法核对目标进程镜像路径 PID=" + pid);
                }
                if (!string.IsNullOrEmpty(expectedExePath) &&
                    !string.Equals(NormalizePath(actualImg), NormalizePath(expectedExePath), StringComparison.Ordinal))
                {
                    throw new InvalidOperationException(string.Format(
                        CultureInfo.InvariantCulture, "PID={0} 镜像路径不匹配（实际={1}），拒绝写入。", pid, actualImg));
                }

                if (waitIdleBeforePatch)
                {
                    uint waitRet = Native.WaitForInputIdle(hProc, WaitInputIdleMs);
                    if (waitRet == Native.WAIT_OBJECT_0)
                    {
                        Log("INFO", string.Format(CultureInfo.InvariantCulture, "PID {0} 已进入输入空闲（WaitForInputIdle=OK）。", pid));
                    }
                    else if (waitRet == Native.WAIT_TIMEOUT)
                    {
                        Log("INFO", string.Format(CultureInfo.InvariantCulture, "PID {0} 等待输入空闲超时（{1}ms），继续安全核验修补。", pid, WaitInputIdleMs));
                    }
                    else
                    {
                        Log("WARNING", string.Format(CultureInfo.InvariantCulture, "PID {0} WaitForInputIdle 返回 0x{1:X} (err={2})，继续二次核验。", pid, waitRet, Marshal.GetLastWin32Error()));
                    }
                }

                int snapErr;
                ModuleInfo rechecked = GetModuleInfo(pid, "Weixin.dll", out snapErr);
                if (rechecked == null || !string.Equals(NormalizePath(rechecked.ExePath), NormalizePath(dllPath), StringComparison.Ordinal))
                {
                    throw new InvalidOperationException(string.Format(
                        CultureInfo.InvariantCulture, "二次核对 Weixin.dll 失败（PID={0}, err={1}）。", pid, snapErr));
                }

                Tuple<int, int> res = PatchMemoryTargets(
                    hProc,
                    rechecked.BaseAddr.ToInt64(),
                    rechecked.BaseSize,
                    filtered,
                    sourceVer,
                    opt.TargetVersion,
                    true,
                    textStart,
                    textEnd);

                Log("INFO", string.Format(
                    CultureInfo.InvariantCulture,
                    "PID {0} ({1}, 0x{2:X8} -> 0x{3:X8}) 修补完成：新写入 {4} 处，已存在 {5} 处。",
                    pid, fileVerStr, sourceVer, opt.TargetVersion, res.Item1, res.Item2));
                return res;
            }
            finally
            {
                Native.CloseHandle(hProc);
            }
        }

        private static bool TryActivateWindowAsync(uint pid)
        {
            try
            {
                using (Process p = Process.GetProcessById((int)pid))
                {
                    IntPtr hWnd = p.MainWindowHandle;
                    if (hWnd == IntPtr.Zero) return false;
                    if (Native.IsIconic(hWnd))
                    {
                        Native.ShowWindowAsync(hWnd, Native.SW_RESTORE);
                    }
                    return Native.SetForegroundWindow(hWnd);
                }
            }
            catch
            {
                return false;
            }
        }

        private static int RunScan(Options opt)
        {
            string exePath = ResolveWeixinExe(opt.ExeOverride);
            string regInstall;
            uint? regVer;
            ReadWeixinRegistry(out regInstall, out regVer);

            uint sourceVer;
            bool fromReg;
            if (opt.SourceOverride.HasValue)
            {
                sourceVer = opt.SourceOverride.Value;
                fromReg = false;
            }
            else if (regVer.HasValue)
            {
                sourceVer = regVer.Value;
                fromReg = true;
            }
            else
            {
                throw new InvalidOperationException("注册表未找到 Version，请传 --source 0x...。");
            }

            string dllPath = !string.IsNullOrWhiteSpace(opt.DllOverride)
                ? Path.GetFullPath(opt.DllOverride)
                : FindDiskWeixinDll(Path.GetDirectoryName(exePath), regVer);

            string fileVerStr = VerifyVersionConsistency(dllPath, sourceVer, fromReg);
            int textStart, textEnd, uncCount;
            List<PatchSite> sites = LoadOrScanSites(dllPath, sourceVer, false, out textStart, out textEnd, out uncCount);

            StringBuilder sb = new StringBuilder();
            sb.AppendLine("Weixin.exe     : " + exePath);
            sb.AppendLine("Weixin.dll     : " + dllPath);
            sb.AppendLine("文件版本号     : " + fileVerStr);
            sb.AppendLine("注册表 Version : " + (regVer.HasValue ? string.Format(CultureInfo.InvariantCulture, "0x{0:X8}", regVer.Value) : "未找到"));
            sb.AppendLine(string.Format(CultureInfo.InvariantCulture, "扫描目标值     : 0x{0:X8}", sourceVer));
            sb.AppendLine(string.Format(CultureInfo.InvariantCulture, "默认伪装目标   : 0x{0:X8}", opt.TargetVersion));
            sb.AppendLine(string.Format(CultureInfo.InvariantCulture, "已知指令命中   : {0} 处（未归类 {1} 处）", sites.Count, uncCount));
            foreach (PatchSite s in sites)
            {
                sb.AppendFormat(
                    CultureInfo.InvariantCulture,
                    "  [#{0:D2}] file=0x{1:X8}  rva=0x{2:X8}  op={3,-4}  ctx={4}",
                    s.Index, s.FileOffset, s.Rva, s.OpcodeHint, BytesToHex(s.ExpectedCtx));
                sb.AppendLine();
            }
            SafeWriteStdout(sb.ToString().TrimEnd());
            return 0;
        }

        private static IntPtr StartWeixinNoInherit(string exePath, string wxArgs, out uint pid)
        {
            Native.STARTUPINFO si = new Native.STARTUPINFO();
            si.cb = Marshal.SizeOf(typeof(Native.STARTUPINFO));
            Native.PROCESS_INFORMATION pi;
            string fullCmd = string.IsNullOrEmpty(wxArgs)
                ? QuoteWin32Arg(exePath)
                : QuoteWin32Arg(exePath) + " " + wxArgs;
            StringBuilder cmdBuf = new StringBuilder(fullCmd);
            string workDir = Path.GetDirectoryName(exePath);

            // bInheritHandles = false：从内核层彻底阻止 Weixin.exe 继承父进程重定向的管道或同步句柄
            bool ok = Native.CreateProcessW(
                exePath,
                cmdBuf,
                IntPtr.Zero,
                IntPtr.Zero,
                false,
                0,
                IntPtr.Zero,
                workDir,
                ref si,
                out pi);
            if (!ok)
            {
                throw new InvalidOperationException("CreateProcessW 启动 Weixin.exe 失败 err=" + Marshal.GetLastWin32Error());
            }
            if (pi.hThread != IntPtr.Zero)
            {
                Native.CloseHandle(pi.hThread);
            }
            pid = pi.dwProcessId;
            return pi.hProcess;
        }

        private static bool IsProcessHandleExited(IntPtr hProcess)
        {
            return Native.WaitForSingleObject(hProcess, 0) == Native.WAIT_OBJECT_0;
        }

        private static int RunLaunchOrAttach(Options opt, Stopwatch totalSw)
        {
            string exePath = ResolveWeixinExe(opt.ExeOverride);
            string wxArgs = BuildPassthroughArgs(opt);
            string lockName = @"Local\WeixinLauncherLock_" + ComputeShortHash(NormalizePath(exePath));

            // 跨进程互斥锁串行化同一安装路径的查找、启动、修补与回滚，防止连点两下并发改页保护
            using (AcquireNamedMutex(lockName, MutexWaitMs))
            {
                if (opt.AttachOnly)
                {
                    int attachErr;
                    Dictionary<uint, ModuleInfo> mains = FindLoadedMainProcesses(exePath, out attachErr);
                    if (mains.Count == 0)
                    {
                        throw new InvalidOperationException("未发现匹配且已加载 Weixin.dll 的微信主进程 (err=" + attachErr + ")");
                    }
                    foreach (KeyValuePair<uint, ModuleInfo> kv in mains)
                    {
                        PatchWeixinPid(kv.Key, kv.Value, exePath, opt, false);
                    }
                    return 0;
                }

                // 1. 已有实例快路径：先核验/修补，再尝试非阻塞激活窗口；若在托盘或前置失败则发一次原生唤醒信号
                int preErr;
                Dictionary<uint, ModuleInfo> runningMains = FindLoadedMainProcesses(exePath, out preErr);
                if (runningMains.Count > 0)
                {
                    Log("INFO", string.Format(CultureInfo.InvariantCulture, "检测到已有微信主进程（{0} 个），执行快速核验...", runningMains.Count));
                    bool activated = false;
                    foreach (KeyValuePair<uint, ModuleInfo> kv in runningMains)
                    {
                        PatchWeixinPid(kv.Key, kv.Value, exePath, opt, false);
                        if (TryActivateWindowAsync(kv.Key))
                        {
                            activated = true;
                        }
                    }
                    if (!activated)
                    {
                        uint wakePid;
                        IntPtr hWake = StartWeixinNoInherit(exePath, wxArgs, out wakePid);
                        if (hWake != IntPtr.Zero)
                        {
                            Native.CloseHandle(hWake);
                        }
                        Log("INFO", string.Format(CultureInfo.InvariantCulture, "窗口未处于可见前台（可能最小化至托盘），已发送原生唤醒请求，总耗时 {0} ms。", totalSw.ElapsedMilliseconds));
                    }
                    else
                    {
                        Log("INFO", string.Format(CultureInfo.InvariantCulture, "已直接激活现有微信主窗口，总耗时 {0} ms。", totalSw.ElapsedMilliseconds));
                    }
                    return 0;
                }

                // 2. 冷启动路径
                HashSet<uint> existingPids = ListPidsByName("Weixin.exe", exePath);
                Log("INFO", string.Format(CultureInfo.InvariantCulture, "正在拉起微信: {0} {1}", exePath, wxArgs));

                uint spawnedPid;
                IntPtr hSpawnedProc = StartWeixinNoInherit(exePath, wxArgs, out spawnedPid);

                try
                {
                    Stopwatch waitSw = Stopwatch.StartNew();
                    long deadlineMs = (long)(opt.TimeoutSec * 1000.0);
                    int lastSnapErr = 0;
                    Exception lastPatchAttemptEx = null;

                    while (waitSw.ElapsedMilliseconds < deadlineMs)
                    {
                        // 每轮合并全部匹配路径且已加载 Weixin.dll 的候选（按优先级：首选进程 -> 新主进程 -> 单实例交接旧进程，按 PID 去重）
                        List<Tuple<uint, ModuleInfo, bool>> candidates = new List<Tuple<uint, ModuleInfo, bool>>();
                        HashSet<uint> seenCandPids = new HashSet<uint>();
                        bool spawnedExited = IsProcessHandleExited(hSpawnedProc);

                        if (!spawnedExited)
                        {
                            int err;
                            ModuleInfo mod = GetModuleInfo(spawnedPid, "Weixin.dll", out err);
                            if (mod != null && seenCandPids.Add(spawnedPid))
                            {
                                candidates.Add(Tuple.Create(spawnedPid, mod, true));
                            }
                            else if (err == Native.ERROR_ACCESS_DENIED)
                            {
                                throw new UnauthorizedAccessException("枚举目标进程模块被拒绝 (ERROR_ACCESS_DENIED)。");
                            }
                            else if (err != 0)
                            {
                                lastSnapErr = err;
                            }
                        }

                        int allErr;
                        Dictionary<uint, ModuleInfo> allMains = FindLoadedMainProcesses(exePath, out allErr);
                        if (allErr == Native.ERROR_ACCESS_DENIED)
                        {
                            throw new UnauthorizedAccessException("枚举微信主进程模块被拒绝 (ERROR_ACCESS_DENIED)。");
                        }
                        if (allErr != 0) lastSnapErr = allErr;

                        foreach (KeyValuePair<uint, ModuleInfo> kv in allMains)
                        {
                            if (!existingPids.Contains(kv.Key) && seenCandPids.Add(kv.Key))
                            {
                                candidates.Add(Tuple.Create(kv.Key, kv.Value, true));
                            }
                        }
                        if (spawnedExited)
                        {
                            foreach (KeyValuePair<uint, ModuleInfo> kv in allMains)
                            {
                                if (seenCandPids.Add(kv.Key))
                                {
                                    candidates.Add(Tuple.Create(kv.Key, kv.Value, false));
                                }
                            }
                        }

                        foreach (Tuple<uint, ModuleInfo, bool> cand in candidates)
                        {
                            try
                            {
                                PatchWeixinPid(cand.Item1, cand.Item2, exePath, opt, cand.Item3);
                                if (!cand.Item3)
                                {
                                    TryActivateWindowAsync(cand.Item1);
                                }
                                Log("INFO", string.Format(
                                    CultureInfo.InvariantCulture,
                                    "{0}修补完成，总耗时 {1} ms。",
                                    cand.Item3 ? "冷启动" : "单实例交接",
                                    totalSw.ElapsedMilliseconds));
                                return 0;
                            }
                            catch (Exception patchEx)
                            {
                                // 事务级回滚/页保护/恢复失败、数据校验或权限异常均不可重试，立即中止
                                if (patchEx is FatalPatchTransactionException ||
                                    patchEx is InvalidDataException ||
                                    patchEx is UnauthorizedAccessException)
                                {
                                    throw;
                                }
                                lastPatchAttemptEx = patchEx;
                                Log("WARNING", string.Format(
                                    CultureInfo.InvariantCulture,
                                    "候选 PID {0} 修补尝试未完成，将在超时内继续重检: {1}",
                                    cand.Item1, patchEx.Message));
                            }
                        }

                        Thread.Sleep(PollIntervalMs);
                    }

                    if (lastPatchAttemptEx != null)
                    {
                        throw new TimeoutException(
                            string.Format(CultureInfo.InvariantCulture, "在 {0:F1} 秒内未能完成修补，最后错误：{1}", opt.TimeoutSec, lastPatchAttemptEx.Message),
                            lastPatchAttemptEx);
                    }
                    throw new TimeoutException(string.Format(
                        CultureInfo.InvariantCulture,
                        "在 {0:F1} 秒内未检测到 Weixin.dll 加载（last_err={1}）。",
                        opt.TimeoutSec, lastSnapErr));
                }
                finally
                {
                    if (hSpawnedProc != IntPtr.Zero)
                    {
                        Native.CloseHandle(hSpawnedProc);
                    }
                }
            }
        }

        // =========================
        // 内置安全自动化自测（纯本进程模拟内存页，绝不触碰微信）
        // =========================
        private static void Assert(bool cond, string msg)
        {
            if (!cond) throw new InvalidOperationException("SELF-TEST FAILED: " + msg);
        }

        private static uint QueryProtect(IntPtr hProc, IntPtr addr)
        {
            Native.MEMORY_BASIC_INFORMATION mbi;
            UIntPtr ret = Native.VirtualQueryEx(hProc, addr, out mbi, (UIntPtr)Marshal.SizeOf(typeof(Native.MEMORY_BASIC_INFORMATION)));
            Assert(ret != UIntPtr.Zero, "VirtualQueryEx failed");
            return mbi.Protect;
        }

        private static int RunSelfTests()
        {
            IntPtr hSelf = Native.GetCurrentProcess();
            const uint oldVer = 0xF254173B;
            const uint newVer = 0xF2542109;
            byte[] oldB = BitConverter.GetBytes(oldVer);
            byte[] newB = BitConverter.GetBytes(newVer);

            // 1. 版本解码、参数校验与命令行转义测试
            int[] d1 = DecodeWeixin4VersionHex(0xF254173B);
            Assert(d1 != null && d1[0] == 4 && d1[1] == 1 && d1[2] == 7 && d1[3] == 59, "decode 4.1.7.59");
            int[] d2 = DecodeWeixin4VersionHex(0xF2542109);
            Assert(d2 != null && d2[0] == 4 && d2[1] == 2 && d2[2] == 1 && d2[3] == 9, "decode 4.2.1.9");
            Assert(DecodeWeixin4VersionHex(0x63090A1B) == null, "decode non-4x returns null");

            bool argRejected = false;
            try { ParseArgs(new string[] { "--exe", "--scan" }); } catch (ArgumentException) { argRejected = true; }
            Assert(argRejected, "--exe --scan must reject");
            argRejected = false;
            try { ParseArgs(new string[] { "--timeout", "NaN" }); } catch (ArgumentException) { argRejected = true; }
            Assert(argRejected, "--timeout NaN must reject");
            argRejected = false;
            try { ParseArgs(new string[] { "--unknown-flag" }); } catch (ArgumentException) { argRejected = true; }
            Assert(argRejected, "unknown flag must reject");
            Assert(QuoteWin32Arg("--scene=a b\"c\\") == "\"--scene=a b\\\"c\\\\\"", "QuoteWin32Arg escaping");

            // 2. 跨 4KB 页写入 + 不同页保护属性恢复 + 相邻两点重叠上下文连续幂等重入
            IntPtr mem = Native.VirtualAlloc(IntPtr.Zero, (UIntPtr)8192, Native.MEM_COMMIT | Native.MEM_RESERVE, Native.PAGE_READWRITE);
            Assert(mem != IntPtr.Zero, "VirtualAlloc 8192");
            try
            {
                byte[] buf = new byte[8192];
                for (int i = 0; i < buf.Length; i++) buf[i] = 0x90;
                // Site 0 横跨 4096 页边界 (4094..4098)，Site 1 紧贴其后仅相距 5 字节 (4099..4103)，彼此落入对方校验窗口
                int imm0 = 4094;
                int imm1 = 4099;
                buf[imm0 - 1] = 0xBA; Buffer.BlockCopy(oldB, 0, buf, imm0, 4);
                buf[imm1 - 1] = 0xB8; Buffer.BlockCopy(oldB, 0, buf, imm1, 4);
                buf[imm1 + 4] = 0xC3;
                Marshal.Copy(buf, 0, mem, buf.Length);

                uint oldP;
                Assert(Native.VirtualProtectEx(hSelf, mem, (UIntPtr)4096, Native.PAGE_EXECUTE_READ, out oldP), "prot page0 RX");
                Assert(Native.VirtualProtectEx(hSelf, new IntPtr(mem.ToInt64() + 4096), (UIntPtr)4096, Native.PAGE_READONLY, out oldP), "prot page1 RO");

                byte[] ctx0 = new byte[12]; Buffer.BlockCopy(buf, imm0 - 4, ctx0, 0, 12);
                byte[] ctx1 = new byte[12]; Buffer.BlockCopy(buf, imm1 - 4, ctx1, 0, 12);
                List<PatchSite> adjacentSites = new List<PatchSite>
                {
                    new PatchSite { Index = 0, FileOffset = imm0, Rva = imm0, CtxRva = imm0 - 4, ImmRelOffset = 4, ExpectedCtx = ctx0, OpcodeHint = "ba" },
                    new PatchSite { Index = 1, FileOffset = imm1, Rva = imm1, CtxRva = imm1 - 4, ImmRelOffset = 4, ExpectedCtx = ctx1, OpcodeHint = "b8" }
                };

                Tuple<int, int> r1 = PatchMemoryTargets(hSelf, mem.ToInt64(), 8192, adjacentSites, oldVer, newVer, false, 0, 8192);
                Assert(r1.Item1 == 2 && r1.Item2 == 0, "cross-page adjacent write count");
                Assert(BytesEqual(ReadProcessBytes(hSelf, mem.ToInt64() + imm0, 4), newB), "imm0 new bytes");
                Assert(BytesEqual(ReadProcessBytes(hSelf, mem.ToInt64() + imm1, 4), newB), "imm1 new bytes");
                Assert(QueryProtect(hSelf, mem) == Native.PAGE_EXECUTE_READ, "page0 RX restored");
                Assert(QueryProtect(hSelf, new IntPtr(mem.ToInt64() + 4096)) == Native.PAGE_READONLY, "page1 RO restored");

                // 第二次连续调用（相邻重叠上下文必须精确通过幂等校验）
                Tuple<int, int> r2 = PatchMemoryTargets(hSelf, mem.ToInt64(), 8192, adjacentSites, oldVer, newVer, false, 0, 8192);
                Assert(r2.Item1 == 0 && r2.Item2 == 2, "adjacent idempotent second call");
            }
            finally
            {
                Native.VirtualFree(mem, UIntPtr.Zero, Native.MEM_RELEASE);
            }

            // 3. 篡改 RVA、回读失败全量回滚、FlushInstructionCache 失败全量回滚（均验证页保护恢复为 RX）
            IntPtr mem2 = Native.VirtualAlloc(IntPtr.Zero, (UIntPtr)4096, Native.MEM_COMMIT | Native.MEM_RESERVE, Native.PAGE_READWRITE);
            Assert(mem2 != IntPtr.Zero, "VirtualAlloc 4096");
            try
            {
                byte[] buf = new byte[256];
                for (int i = 0; i < buf.Length; i++) buf[i] = 0x90;
                buf[0x0F] = 0xBA; Buffer.BlockCopy(oldB, 0, buf, 0x10, 4); buf[0x14] = 0xC3;
                buf[0x3F] = 0xBA; Buffer.BlockCopy(oldB, 0, buf, 0x40, 4); buf[0x44] = 0xC3;
                Marshal.Copy(buf, 0, mem2, buf.Length);
                uint op;
                Assert(Native.VirtualProtectEx(hSelf, mem2, (UIntPtr)4096, Native.PAGE_EXECUTE_READ, out op), "prot mem2 RX");

                byte[] ctx0 = new byte[12]; Buffer.BlockCopy(buf, 0x0C, ctx0, 0, 12);
                byte[] ctx1 = new byte[12]; Buffer.BlockCopy(buf, 0x3C, ctx1, 0, 12);

                // 3a: 篡改 RVA
                PatchSite tampered = new PatchSite { Index = 0, FileOffset = 0x10, Rva = 0x50, CtxRva = 0x0C, ImmRelOffset = 4, ExpectedCtx = ctx0, OpcodeHint = "ba" };
                bool threw = false;
                try { PatchMemoryTargets(hSelf, mem2.ToInt64(), 4096, new List<PatchSite> { tampered }, oldVer, newVer, false, 0, 4096); }
                catch (InvalidDataException) { threw = true; }
                Assert(threw, "tampered RVA must throw");
                Assert(BytesEqual(ReadProcessBytes(hSelf, mem2.ToInt64() + 0x10, 4), oldB), "tampered RVA no write");

                // 3b: 第 2 处写入后回读失败 -> 第 1、2 处全量回滚且页恢复 RX
                PatchSite s0 = new PatchSite { Index = 0, FileOffset = 0x10, Rva = 0x10, CtxRva = 0x0C, ImmRelOffset = 4, ExpectedCtx = ctx0, OpcodeHint = "ba" };
                PatchSite s1 = new PatchSite { Index = 1, FileOffset = 0x40, Rva = 0x40, CtxRva = 0x3C, ImmRelOffset = 4, ExpectedCtx = ctx1, OpcodeHint = "ba" };
                int readCalls = 0;
                threw = false;
                try
                {
                    PatchMemoryTargets(
                        hSelf, mem2.ToInt64(), 4096, new List<PatchSite> { s0, s1 }, oldVer, newVer, false, 0, 4096,
                        null,
                        (hp, ad, sz) =>
                        {
                            readCalls++;
                            // 1,2=立即数读; 3,4=上下文读; 5=site0回读; 6=site1回读
                            if (readCalls == 6) return new byte[] { 0xDE, 0xAD, 0xBE, 0xEF };
                            return ReadProcessBytes(hp, ad, sz);
                        },
                        null);
                }
                catch (InvalidOperationException) { threw = true; }
                Assert(threw, "readback failure must throw");
                Assert(BytesEqual(ReadProcessBytes(hSelf, mem2.ToInt64() + 0x10, 4), oldB), "site0 rolled back after readback fail");
                Assert(BytesEqual(ReadProcessBytes(hSelf, mem2.ToInt64() + 0x40, 4), oldB), "site1 rolled back after readback fail");
                Assert(QueryProtect(hSelf, mem2) == Native.PAGE_EXECUTE_READ, "mem2 RX restored after readback fail");

                // 3c: FlushInstructionCache 失败 -> 全量回滚且页恢复 RX
                int flushCalls = 0;
                threw = false;
                try
                {
                    PatchMemoryTargets(
                        hSelf, mem2.ToInt64(), 4096, new List<PatchSite> { s0, s1 }, oldVer, newVer, false, 0, 4096,
                        null, null,
                        hp =>
                        {
                            flushCalls++;
                            return flushCalls != 1;
                        });
                }
                catch (InvalidOperationException) { threw = true; }
                Assert(threw, "flush failure must throw");
                Assert(BytesEqual(ReadProcessBytes(hSelf, mem2.ToInt64() + 0x10, 4), oldB), "site0 rolled back after flush fail");
                Assert(BytesEqual(ReadProcessBytes(hSelf, mem2.ToInt64() + 0x40, 4), oldB), "site1 rolled back after flush fail");
                Assert(QueryProtect(hSelf, mem2) == Native.PAGE_EXECUTE_READ, "mem2 RX restored after flush fail");
            }
            finally
            {
                Native.VirtualFree(mem2, UIntPtr.Zero, Native.MEM_RELEASE);
            }

            // 4. 真实本机磁盘 Weixin.dll 只读扫描测试
            string regInstall;
            uint? regVer;
            ReadWeixinRegistry(out regInstall, out regVer);
            if (!string.IsNullOrWhiteSpace(regInstall) && regVer.HasValue)
            {
                string dllPath = FindDiskWeixinDll(regInstall, regVer);
                VerifyVersionConsistency(dllPath, regVer.Value, true);
                List<int> unc;
                List<PatchSite> realSites = ScanTextForVersion(dllPath, regVer.Value, out unc);
                Assert(realSites.Count >= 1 && unc.Count == 0, "real Weixin.dll readonly scan");
                SafeWriteStdout(string.Format(CultureInfo.InvariantCulture, "Real Weixin.dll scan OK: {0} hits in {1}", realSites.Count, dllPath));
            }

            SafeWriteStdout("ALL NATIVE SELF-TESTS PASSED!");
            return 0;
        }
    }
}
