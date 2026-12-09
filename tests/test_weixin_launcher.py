"""
weixin_launcher.py 本地安全自动化测试（含 Codex 审查回归测试）：
1. 真实 PE 节区解析与本机已装 Weixin.dll 只读扫描验证（绝不触碰正在运行的微信）；
2. 在本测试进程内通过 VirtualAlloc 分配 PAGE_EXECUTE_READ 模拟 .text 内存页，真实验证：
   - 正常跨只读可执行页改写 + 页属性自动恢复 + 幂等重入；
   - 跨 4KB 页边界写入分别保存并恢复两页原保护属性；
   - 上下文不匹配时 0 字节写入直接中止；
   - 缓存中 rva != ctx_rva + imm_rel_offset 被篡改时直接拒绝写入；
   - 第 2 处写入前失败自动回滚第 1 处；
   - 第 2 处真实写入后回读失败，连同第 2 处与第 1 处一起完整回滚。
"""

import ctypes
from ctypes import wintypes
import logging
from pathlib import Path
import struct
import sys
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "scripts"))
import weixin_launcher as wl

MEM_COMMIT = 0x1000
MEM_RESERVE = 0x2000
MEM_RELEASE = 0x8000
PAGE_READWRITE = 0x04
PAGE_EXECUTE_READ = 0x20
PAGE_READONLY = 0x02

kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
kernel32.VirtualAlloc.argtypes = [
    ctypes.c_void_p,
    ctypes.c_size_t,
    wintypes.DWORD,
    wintypes.DWORD,
]
kernel32.VirtualAlloc.restype = ctypes.c_void_p
kernel32.VirtualFree.argtypes = [ctypes.c_void_p, ctypes.c_size_t, wintypes.DWORD]
kernel32.VirtualFree.restype = wintypes.BOOL
kernel32.VirtualProtect.argtypes = [
    ctypes.c_void_p,
    ctypes.c_size_t,
    wintypes.DWORD,
    ctypes.POINTER(wintypes.DWORD),
]
kernel32.VirtualProtect.restype = wintypes.BOOL
kernel32.GetCurrentProcess.argtypes = []
kernel32.GetCurrentProcess.restype = wintypes.HANDLE


class MEMORY_BASIC_INFORMATION(ctypes.Structure):
    _fields_ = [
        ("BaseAddress", ctypes.c_void_p),
        ("AllocationBase", ctypes.c_void_p),
        ("AllocationProtect", wintypes.DWORD),
        ("PartitionId", wintypes.WORD),
        ("RegionSize", ctypes.c_size_t),
        ("State", wintypes.DWORD),
        ("Protect", wintypes.DWORD),
        ("Type", wintypes.DWORD),
    ]


kernel32.VirtualQuery.argtypes = [
    ctypes.c_void_p,
    ctypes.POINTER(MEMORY_BASIC_INFORMATION),
    ctypes.c_size_t,
]
kernel32.VirtualQuery.restype = ctypes.c_size_t


class TestWeixinLauncher(unittest.TestCase):
    def setUp(self) -> None:
        self.logger = logging.getLogger("test_wl")
        self.logger.handlers.clear()
        self.logger.addHandler(logging.NullHandler())

    def test_decode_version_hex(self) -> None:
        self.assertEqual(wl.decode_weixin4_version_hex(0xF2541F09), (4, 1, 15, 9))
        self.assertEqual(wl.decode_weixin4_version_hex(0xF254173B), (4, 1, 7, 59))
        self.assertIsNone(wl.decode_weixin4_version_hex(0x63090A1B))

    def test_real_disk_weixin_dll_readonly_scan(self) -> None:
        install_dir, reg_ver = wl.read_weixin_registry()
        if not install_dir or reg_ver is None:
            self.skipTest("本机未检测到微信 4.x 注册表项，跳过真实磁盘扫描测试")
        dll_path = wl.find_disk_weixin_dll(Path(install_dir), reg_ver)
        sites, unclassified = wl.scan_text_for_version(dll_path, reg_ver)
        self.assertGreaterEqual(len(sites), 1)
        self.assertEqual(len(unclassified), 0)
        file_ver, _ = wl.verify_version_consistency(dll_path, reg_ver, True, self.logger)
        self.assertIsNotNone(file_ver)
        decoded = wl.decode_weixin4_version_hex(reg_ver)
        if decoded is not None and file_ver is not None and file_ver[2] < 16:
            self.assertEqual(file_ver, decoded)

    def test_version_consistency_rejects_mismatch(self) -> None:
        install_dir, reg_ver = wl.read_weixin_registry()
        if not install_dir or reg_ver is None:
            self.skipTest("本机未检测到微信 4.x 注册表项")
        dll_path = wl.find_disk_weixin_dll(Path(install_dir), reg_ver)
        wrong_ver = 0xF2541001 if reg_ver != 0xF2541001 else 0xF2541002
        with self.assertRaises(RuntimeError):
            wl.verify_version_consistency(dll_path, wrong_ver, True, self.logger)

    def _alloc_rx_buffer(self, content: bytes, size: int = 4096) -> tuple[int, int]:
        addr = kernel32.VirtualAlloc(None, size, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE)
        self.assertTrue(addr)
        ctypes.memmove(addr, content, len(content))
        old_prot = wintypes.DWORD(0)
        ok = kernel32.VirtualProtect(addr, size, PAGE_EXECUTE_READ, ctypes.byref(old_prot))
        self.assertTrue(ok)
        return addr, size

    def _query_protect(self, addr: int) -> int:
        mbi = MEMORY_BASIC_INFORMATION()
        ret = kernel32.VirtualQuery(addr, ctypes.byref(mbi), ctypes.sizeof(mbi))
        self.assertGreater(ret, 0)
        return int(mbi.Protect)

    def test_patch_rx_memory_idempotent_and_restore_protect(self) -> None:
        old_ver = 0xF254173B
        new_ver = 0xF2541F09
        old_b = struct.pack("<I", old_ver)
        new_b = struct.pack("<I", new_ver)

        buf = bytearray(b"\x90" * 128)
        buf[0x0C:0x1A] = b"\x48\x89\xf1\x41\xb8" + old_b + b"\xe8\x11\x22\x33"
        buf[0x3C:0x48] = b"\x90\x90\x90\xba" + old_b + b"\xc3\x90\x90\x90"

        addr, size = self._alloc_rx_buffer(bytes(buf))
        try:
            sites = [
                wl.PatchSite(0, 0x11, 0x11, 0x0D, 4, bytes(buf[0x0D:0x19]).hex(), "41b8"),
                wl.PatchSite(1, 0x40, 0x40, 0x3C, 4, bytes(buf[0x3C:0x48]).hex(), "ba"),
            ]
            h_self = kernel32.GetCurrentProcess()
            patched, already = wl.patch_memory_targets(
                h_self, addr, size, sites, old_ver, new_ver, self.logger, suspend_process=False
            )
            self.assertEqual((patched, already), (2, 0))
            self.assertEqual(wl.read_process_bytes(h_self, addr + 0x11, 4), new_b)
            self.assertEqual(wl.read_process_bytes(h_self, addr + 0x40, 4), new_b)
            self.assertEqual(self._query_protect(addr), PAGE_EXECUTE_READ)

            patched2, already2 = wl.patch_memory_targets(
                h_self, addr, size, sites, old_ver, new_ver, self.logger, suspend_process=False
            )
            self.assertEqual((patched2, already2), (0, 2))
        finally:
            kernel32.VirtualFree(addr, 0, MEM_RELEASE)

    def test_cross_page_write_restores_distinct_page_protections(self) -> None:
        old_ver = 0xF254173B
        new_ver = 0xF2541F09
        old_b = struct.pack("<I", old_ver)
        new_b = struct.pack("<I", new_ver)

        # 分配两页（8192 字节），第 1 页设为 RX，第 2 页设为 RO，让 4 字节立即数横跨 4094..4098 边界
        size = 8192
        buf = bytearray(b"\x90" * size)
        imm_off = 4094
        buf[imm_off - 4 : imm_off + 8] = b"\x90\x90\x90\xba" + old_b + b"\xc3\x90\x90\x90"

        addr = kernel32.VirtualAlloc(None, size, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE)
        self.assertTrue(addr)
        try:
            ctypes.memmove(addr, bytes(buf), size)
            old_p = wintypes.DWORD(0)
            self.assertTrue(kernel32.VirtualProtect(addr, 4096, PAGE_EXECUTE_READ, ctypes.byref(old_p)))
            self.assertTrue(kernel32.VirtualProtect(addr + 4096, 4096, PAGE_READONLY, ctypes.byref(old_p)))

            site = wl.PatchSite(
                0,
                imm_off,
                imm_off,
                imm_off - 4,
                4,
                bytes(buf[imm_off - 4 : imm_off + 8]).hex(),
                "ba",
            )
            h_self = kernel32.GetCurrentProcess()
            patched, already = wl.patch_memory_targets(
                h_self, addr, size, [site], old_ver, new_ver, self.logger, suspend_process=False
            )
            self.assertEqual((patched, already), (1, 0))
            self.assertEqual(wl.read_process_bytes(h_self, addr + imm_off, 4), new_b)
            # 两页必须各自恢复为原来的不同保护属性
            self.assertEqual(self._query_protect(addr), PAGE_EXECUTE_READ)
            self.assertEqual(self._query_protect(addr + 4096), PAGE_READONLY)
        finally:
            kernel32.VirtualFree(addr, 0, MEM_RELEASE)

    def test_corrupted_rva_in_site_is_rejected_without_write(self) -> None:
        old_ver = 0xF254173B
        new_ver = 0xF2541F09
        old_b = struct.pack("<I", old_ver)

        buf = bytearray(b"\x90" * 128)
        buf[0x0C:0x18] = b"\x90\x90\x90\xba" + old_b + b"\xc3\x90\x90\x90"
        addr, size = self._alloc_rx_buffer(bytes(buf))
        try:
            # 故意篡改 rva 使其不等于 ctx_rva + imm_rel_offset (0x0C + 4 = 0x10)
            tampered = wl.PatchSite(0, 0x10, 0x50, 0x0C, 4, bytes(buf[0x0C:0x18]).hex(), "ba")
            h_self = kernel32.GetCurrentProcess()
            with self.assertRaises(ValueError):
                wl.patch_memory_targets(
                    h_self, addr, size, [tampered], old_ver, new_ver, self.logger, suspend_process=False
                )
            self.assertEqual(wl.read_process_bytes(h_self, addr + 0x10, 4), old_b)
            self.assertEqual(wl.read_process_bytes(h_self, addr + 0x50, 4), b"\x90\x90\x90\x90")
        finally:
            kernel32.VirtualFree(addr, 0, MEM_RELEASE)

    def test_context_mismatch_aborts_without_modifying_any_byte(self) -> None:
        old_ver = 0xF254173B
        new_ver = 0xF2541F09
        old_b = struct.pack("<I", old_ver)

        buf = bytearray(b"\x90" * 128)
        buf[0x0C:0x18] = b"\x90\x90\x90\xba" + old_b + b"\xc3\x90\x90\x90"
        buf[0x3C:0x48] = b"\x90\x90\x90\xba" + old_b + b"\xCC\x90\x90\x90"

        addr, size = self._alloc_rx_buffer(bytes(buf))
        try:
            wrong_ctx1 = b"\x90\x90\x90\xba" + old_b + b"\xc3\x90\x90\x90"
            sites = [
                wl.PatchSite(0, 0x10, 0x10, 0x0C, 4, bytes(buf[0x0C:0x18]).hex(), "ba"),
                wl.PatchSite(1, 0x40, 0x40, 0x3C, 4, wrong_ctx1.hex(), "ba"),
            ]
            h_self = kernel32.GetCurrentProcess()
            with self.assertRaises(RuntimeError):
                wl.patch_memory_targets(
                    h_self, addr, size, sites, old_ver, new_ver, self.logger, suspend_process=False
                )
            self.assertEqual(wl.read_process_bytes(h_self, addr + 0x10, 4), old_b)
        finally:
            kernel32.VirtualFree(addr, 0, MEM_RELEASE)

    def test_midway_write_failure_rolls_back_previous_writes(self) -> None:
        old_ver = 0xF254173B
        new_ver = 0xF2541F09
        old_b = struct.pack("<I", old_ver)

        buf = bytearray(b"\x90" * 128)
        buf[0x0C:0x18] = b"\x90\x90\x90\xba" + old_b + b"\xc3\x90\x90\x90"
        buf[0x3C:0x48] = b"\x90\x90\x90\xba" + old_b + b"\xc3\x90\x90\x90"

        addr, size = self._alloc_rx_buffer(bytes(buf))
        try:
            sites = [
                wl.PatchSite(0, 0x10, 0x10, 0x0C, 4, bytes(buf[0x0C:0x18]).hex(), "ba"),
                wl.PatchSite(1, 0x40, 0x40, 0x3C, 4, bytes(buf[0x3C:0x48]).hex(), "ba"),
            ]
            h_self = kernel32.GetCurrentProcess()
            real_write = wl.write_protected_bytes
            call_count = {"n": 0}

            def flaky_write(h, target_addr, payload):
                call_count["n"] += 1
                if call_count["n"] == 2:
                    raise OSError("模拟第 2 处写入失败")
                return real_write(h, target_addr, payload)

            with mock.patch.object(wl, "write_protected_bytes", side_effect=flaky_write):
                with self.assertRaises(OSError):
                    wl.patch_memory_targets(
                        h_self, addr, size, sites, old_ver, new_ver, self.logger, suspend_process=False
                    )
            self.assertEqual(wl.read_process_bytes(h_self, addr + 0x10, 4), old_b)
            self.assertEqual(wl.read_process_bytes(h_self, addr + 0x40, 4), old_b)
        finally:
            kernel32.VirtualFree(addr, 0, MEM_RELEASE)

    def test_midway_readback_failure_rolls_back_current_and_previous_writes(self) -> None:
        """Codex 审查回归测试：第 2 处已真实写入，但紧随其后的回读失败时必须连同第 2 处一并回滚。"""
        old_ver = 0xF254173B
        new_ver = 0xF2541F09
        old_b = struct.pack("<I", old_ver)

        buf = bytearray(b"\x90" * 128)
        buf[0x0C:0x18] = b"\x90\x90\x90\xba" + old_b + b"\xc3\x90\x90\x90"
        buf[0x3C:0x48] = b"\x90\x90\x90\xba" + old_b + b"\xc3\x90\x90\x90"

        addr, size = self._alloc_rx_buffer(bytes(buf))
        try:
            sites = [
                wl.PatchSite(0, 0x10, 0x10, 0x0C, 4, bytes(buf[0x0C:0x18]).hex(), "ba"),
                wl.PatchSite(1, 0x40, 0x40, 0x3C, 4, bytes(buf[0x3C:0x48]).hex(), "ba"),
            ]
            h_self = kernel32.GetCurrentProcess()
            real_read = wl.read_process_bytes
            read_calls = {"n": 0}

            def flaky_read(h, target_addr, sz):
                read_calls["n"] += 1
                # 第 1,2 次是阶段 A 上下文校验；第 3 次是 site 0 写后回读；第 4 次是 site 1 写后回读
                if read_calls["n"] == 4:
                    return b"\xDE\xAD\xBE\xEF"  # 模拟第 2 处已写入但回读校验不一致
                return real_read(h, target_addr, sz)

            with mock.patch.object(wl, "read_process_bytes", side_effect=flaky_read):
                with self.assertRaises(RuntimeError):
                    wl.patch_memory_targets(
                        h_self, addr, size, sites, old_ver, new_ver, self.logger, suspend_process=False
                    )
            # 确认第 0 处和第 1 处（当前出错点）都已完整回滚回 old_b
            self.assertEqual(real_read(h_self, addr + 0x10, 4), old_b)
            self.assertEqual(real_read(h_self, addr + 0x40, 4), old_b)
        finally:
            kernel32.VirtualFree(addr, 0, MEM_RELEASE)

    def test_flush_cache_failure_rolls_back_all_writes(self) -> None:
        """Codex 复审回归测试：FlushInstructionCache 失败时也必须完整回滚全部已写地址。"""
        old_ver = 0xF254173B
        new_ver = 0xF2541F09
        old_b = struct.pack("<I", old_ver)

        buf = bytearray(b"\x90" * 128)
        buf[0x0C:0x18] = b"\x90\x90\x90\xba" + old_b + b"\xc3\x90\x90\x90"
        buf[0x3C:0x48] = b"\x90\x90\x90\xba" + old_b + b"\xc3\x90\x90\x90"

        addr, size = self._alloc_rx_buffer(bytes(buf))
        try:
            sites = [
                wl.PatchSite(0, 0x10, 0x10, 0x0C, 4, bytes(buf[0x0C:0x18]).hex(), "ba"),
                wl.PatchSite(1, 0x40, 0x40, 0x3C, 4, bytes(buf[0x3C:0x48]).hex(), "ba"),
            ]
            h_self = kernel32.GetCurrentProcess()
            # 第一次 FlushInstructionCache 返回 0（失败触发回滚），第二次回滚后的 Flush 返回 1
            with mock.patch.object(wl.kernel32, "FlushInstructionCache", side_effect=[0, 1]):
                with self.assertRaises(OSError):
                    wl.patch_memory_targets(
                        h_self, addr, size, sites, old_ver, new_ver, self.logger, suspend_process=False
                    )
            self.assertEqual(wl.read_process_bytes(h_self, addr + 0x10, 4), old_b)
            self.assertEqual(wl.read_process_bytes(h_self, addr + 0x40, 4), old_b)
        finally:
            kernel32.VirtualFree(addr, 0, MEM_RELEASE)


if __name__ == "__main__":
    unittest.main(verbosity=2)
