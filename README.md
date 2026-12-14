<div align="center">

<h1>Weixin-4.x.x-Toolkit</h1>

<p>
  <b>解除电脑版微信 4.x 旧版本登录限制（解决提示“当前版本过低，请更新到最新版重试”）& 精准屏蔽微信自动更新与弹窗</b>
</p>

<p>
  <a href="https://github.com/Adrian-Xie/Weixin-4.x.x-Toolkit/releases/latest">
    <img src="https://img.shields.io/github/v/release/Adrian-Xie/Weixin-4.x.x-Toolkit?style=flat-square&color=07C160" alt="Latest Release" />
  </a>
  <a href="https://github.com/Adrian-Xie/Weixin-4.x.x-Toolkit/releases">
    <img src="https://img.shields.io/github/downloads/Adrian-Xie/Weixin-4.x.x-Toolkit/total?style=flat-square&color=0078D6" alt="Downloads" />
  </a>
  <a href="https://github.com/Adrian-Xie/Weixin-4.x.x-Toolkit/stargazers">
    <img src="https://img.shields.io/github/stars/Adrian-Xie/Weixin-4.x.x-Toolkit?style=flat-square&logo=github&color=07C160" alt="GitHub Stars" />
  </a>
  <img src="https://img.shields.io/badge/Platform-Windows%2010%20%2F%2011%20x64-0078D6?style=flat-square&logo=windows" alt="Windows 10/11 x64" />
  <img src="https://img.shields.io/badge/WeChat-PC%204.x-07C160?style=flat-square&logo=wechat" alt="WeChat PC 4.x" />
  <a href="LICENSE">
    <img src="https://img.shields.io/github/license/Adrian-Xie/Weixin-4.x.x-Toolkit?style=flat-square" alt="MIT License" />
  </a>
</p>

<p>
  <a href="#它能帮你解决什么问题">解决什么问题</a> ·
  <a href="#实测效果">实测效果</a> ·
  <a href="#为什么选这个工具">方案对比</a> ·
  <a href="#30-秒快速上手">怎么使用</a> ·
  <a href="#原理与进阶指南">原理与进阶</a> ·
  <a href="#常见问题-faq">常见问题</a> ·
  <a href="#风险与免责声明">免责声明</a>
</p>

</div>

---

## 它能帮你解决什么问题

如果你把 Windows 电脑版微信降级到了旧版 4.x（例如 `4.1.7.59` 等版本），通常会立刻遇到下面两个最烦人的问题——本工具就是专门解决这两件事的：

1. **解除微信旧版本登录限制**：降级后点击登录，微信弹窗提示 **“当前版本过低，请更新到最新版重试”** 导致无法登录。本工具通过运行时自动修改内存版本号跳过限制，并直接改好你的**桌面、任务栏、开始菜单微信图标**，以后直接双击就能正常登录，不用每次手动拖拽唤起，且**改完立刻退出、平时 0 内存占用**。
2. **禁止微信电脑版自动更新与烦人弹窗**：在微信设置里关了自动更新，依然反复弹出更新提示，甚至过几周就悄悄自动升回最新版。本工具会精准封堵微信 4.x 全部 5 个更新/弹窗目录（包括新版新增的 `UpdateNotify` 弹窗包和 `WeixinUpdateNew` 更新器）并配合防火墙拦截，**不影响 OCR 识图、小程序、视频播放等正常功能，也支持随时一键还原**。

> [!TIP]
> **两个功能完全独立、可分开使用**：如果你只需要“禁止微信自动更新与弹窗”，甚至**不需要安装 Python**；下载解压后直接双击 **`Weixin-4.x.x-Toolkit.bat`**，按菜单数字键即可全自动完成。

---

## 实测效果

<table>
  <tr>
    <td align="center" width="62%">
      <img src="docs/preview-ui.png" alt="微信 4.1.7.59 解除低版本登录限制成功界面" />
      <br />
      <sub><b>效果 1：</b>4.1.7.59 成功跳过“当前版本过低，请更新到最新版重试”正常登录，桌面 / 任务栏 / 开始菜单图标直接双击打开</sub>
    </td>
    <td align="center" width="38%">
      <img src="docs/preview-no-update.png" alt="微信 4.1.7.59 检查更新显示当前版本已经是最新版本" />
      <br />
      <sub><b>效果 2：</b>4.1.7.59 点击“检查更新”显示“当前版本已经是最新版本”，不再反复弹窗</sub>
    </td>
  </tr>
</table>

---

## 为什么选这个工具

| 对比维度 | 网上闭源 `.exe` 拖拽工具 | 传统单目录禁更新脚本 | **Weixin-4.x.x-Toolkit** |
| :--- | :---: | :---: | :---: |
| **源码是否透明安全** | 闭源黑箱（难辨是否含木马） | 半公开或写死个人路径 | **100% 纯文本开源可查，零联网** |
| **日常打开方不方便** | 每次手动把微信拖进工具里唤起 | 需手动找隐藏目录改权限 | **双击 `.bat` 菜单一键配好桌面/任务栏/开始菜单图标** |
| **平时占不占内存** | 部分需常驻后台或注入 DLL | 不占 | **平时 0 MB 内存、0% CPU（拉起改完立刻退出）** |
| **能不能防住新弹窗（`UpdateNotify` / `WeixinUpdateNew`）** | 不支持 | 普遍漏掉新目录，过几周又弹窗 | **完整覆盖全部 5 个更新/弹窗目录 + 防火墙拦截** |
| **会不会搞坏微信正常功能** | — | 粗暴锁整个目录易搞坏 OCR/小程序 | **只锁更新组件，放行正常插件，不影响卸载** |
| **想反悔能不能还原** | 不支持 | 难还原原文件与原权限 | **修改前自动备份原始权限与原文件，随时一键恢复** |

---

## 30 秒快速上手

### 环境要求
- **系统**：Windows 10 / 11（64 位）
- **微信**：Windows 电脑版微信 **4.x**（`Weixin.exe` / `Weixin.dll` 架构；不支持 3.9.x）
- **运行环境**：
  - 仅使用 **屏蔽微信自动更新与弹窗**：**不需要安装任何额外软件**，Windows 自带 PowerShell 即可运行。
  - 使用 **解除微信旧版本登录限制**：需安装 **64 位 Python 3.10+**（安装时勾选 `Add Python to PATH`，**不需要 `pip install` 任何第三方库**）。

### 三步搞定
1. 前往右侧 **[Releases 页面](https://github.com/Adrian-Xie/Weixin-4.x.x-Toolkit/releases/latest)**，下载最新发行压缩包（如 `Weixin-4.x.x-Toolkit-v1.0.0.zip`），解压到一个**固定文件夹**（例如 `D:\Tools\Weixin-4.x.x-Toolkit`，以后微信图标会调用里面的脚本，**请勿移动或删除这个文件夹**）。
2. 双击根目录下的 **`Weixin-4.x.x-Toolkit.bat`**，会弹出中文数字菜单：
   ```text
   [1] 解除微信旧版本登录限制（自动改好桌面/任务栏/开始菜单图标并立即启动）
   [2] 屏蔽微信自动更新与弹窗（自动备份原始权限与文件，不影响正常功能）
   [3] 懒人全套：先屏蔽更新弹窗，再解除低版本登录限制（推荐）
   [4] 查看当前微信版本、图标指向与屏蔽更新状态（只读，不改动电脑）
   --------------------------------------------------------
   [5] 一键恢复微信更新功能（按备份还原原权限、原文件并删除防火墙规则）
   [6] 一键还原桌面 / 任务栏 / 开始菜单回微信官方原版图标
   [0] 退出
   ```
3. 按需输入数字回车即可：
   - 既要解除“当前版本过低”限制，又要禁止自动更新：直接输入 **`3`** 回车；
   - 只想屏蔽微信自动更新弹窗：输入 **`2`** 回车；
   - 只想解除旧版本登录限制：输入 **`1`** 回车；
   - 以后想恢复原状：输入 **`5`** 恢复更新、输入 **`6`** 还原原版图标。

> [!NOTE]
> - 涉及修改系统快捷方式、目录权限与防火墙规则时，会弹出 **Windows 管理员（UAC）确认框**，点击“是”即可。
> - 建议同时在微信 **设置 → 通用设置** 中关闭自带的“自动更新”。

---

## 原理与进阶指南

<details>
<summary><b>点击展开：底层实现原理（为什么不占内存、不破坏微信原文件？）</b></summary>
<br />

1. **解除旧版本登录限制（`scripts/weixin_launcher.py`）**：
   - 自动读取注册表 `HKCU\Software\Tencent\Weixin\Version` 并与当前安装的 `Weixin.dll` 文件版本号交叉校验；
   - 解析 64 位 PE 文件的 `.text` 代码段，精准找到版本号立即数位置并缓存偏移到 `runtime/rva_cache.json`（首次约 150ms，后续仅需几毫秒）；
   - 双击微信图标时拉起原版 `Weixin.exe` → 待 `Weixin.dll` 载入内存后短暂挂起进程 → 校验全部完整指令上下文 → 分页改写内存中的版本号（默认伪装为 `4.2.1.9` = `0xF2542109`）并回读核验 → 刷新指令缓存 → 恢复微信运行后**启动器立刻彻底退出**；
   - 写入、回读或刷新缓存任一步失败均自动逆序回滚，**绝不改动硬盘上的微信官方程序**，也不往微信里注入任何常驻 DLL。
2. **精准禁止自动更新与弹窗（`scripts/toggle_update.ps1`）**：
   - 操作前在**不改动源权限**的前提下，只读备份各目标原始 DACL 与原文件至 `backups/update_backup/`；
   - 清空并锁定 `%APPDATA%\Tencent\xwechat` 下全部 5 个更新/弹窗目录：`update`、`XPlugin\Plugins\UpdateNotify`、`WeixinUpdate`、`WeixinUpdateNew`、`CourgettePatch`；
   - 禁止安装目录内的 `WeixinUpdate.exe` 执行并添加 Windows 防火墙出站拦截规则（不锁整个微信安装目录，不影响以后卸载）；
   - 可选强化层 `-LockNewPlugins`：仅禁止 `XPlugin\Plugins` 根目录本身新建未知顶级插件文件夹（**不继承**到已有插件内部），防止腾讯日后再新增未知更新插件名。

</details>

<details>
<summary><b>点击展开：以后官方再次提高最低版本要求，如何 1 行修改伪装版本号？</b></summary>
<br />

打开 [`scripts/weixin_launcher.py`](scripts/weixin_launcher.py)，找到顶部第 39 行：

```python
DEFAULT_TARGET_VERSION_HEX = 0xF2542109  # 对应 4.2.1.9
```

把 `0xF2542109` 改成届时官方允许登录的新版微信 4.x 十六进制版本号并保存即可，桌面 / 任务栏 / 开始菜单图标会自动同步生效。

在任意装有最新版官方微信 4.x 的电脑上，打开 PowerShell 运行下面一行即可直接查到精确十六进制版本号：

```powershell
'0x{0:X8}' -f ([uint32](Get-ItemProperty 'HKCU:\Software\Tencent\Weixin').Version)
```

</details>

<details>
<summary><b>点击展开：关于杀毒软件误报 & 为什么不直接提供 .exe？</b></summary>
<br />

- 涉及跨进程读写内存的程序一旦打包成未签名 `.exe`，极易被 Windows Defender / 360 / 火绒拦截；同时网上大量假冒“微信低版本登录工具 / 微信防撤回”的闭源 `.exe` 曾被曝夹带“银狐”远控木马。
- 本项目刻意采用**纯文本 Python + PowerShell 源码**交付，每行代码公开可读，你可以亲自确认**零联网、零暗门、零后台常驻**。如杀软误报，将解压文件夹加入白名单即可。

</details>

<details>
<summary><b>点击展开：项目文件结构与开发者测试命令</b></summary>
<br />

```text
Weixin-4.x.x-Toolkit/
├── Weixin-4.x.x-Toolkit.bat       # 主入口：双击打开中文操作菜单
├── scripts/
│   ├── menu.ps1                   # 交互菜单与 UAC 提权调度（自动透传当前登录用户路径）
│   ├── weixin_launcher.py         # 解除 4.x 旧版本登录限制启动器（64 位 Python 零依赖）
│   ├── toggle_update.ps1          # 精准禁止更新弹窗与一键恢复脚本
│   └── manage_shortcuts.ps1       # 桌面/任务栏/开始菜单微信图标自动替换与还原
├── tests/
│   └── test_weixin_launcher.py    # 10 项单元测试（PE 解析、跨页保护、上下文校验、失败回滚）
├── docs/                          # 实测效果图
├── LICENSE                        # MIT License
└── .gitignore                     # 自动忽略 runtime/、backups/ 等本地运行产物
```

运行 10 项单元测试（纯本地模拟内存页测试，不触碰运行中的微信）：

```powershell
python -m unittest discover -s tests -v
```

常用只读排查命令：

```powershell
# 只读扫描本机 Weixin.dll 版本号位置（不改内存）
python scripts\weixin_launcher.py --scan

# 只读查看当前屏蔽更新状态
powershell -ExecutionPolicy Bypass -File scripts\toggle_update.ps1 -Mode Status
```

</details>

---

## 常见问题 FAQ

- **Q：启用了合并任务栏，为什么之前点任务栏微信会多出一个新图标/新窗口，或者登录一次后任务栏图标失效了？**
  - A：本工具已在 Windows 10/11 64 位微信 4.x 场景下针对性修复了这两个坑点：① 给桌面/任务栏/开始菜单快捷方式统一写入与原版 `Weixin.exe` 匹配的 `AppUserModelID`（若原版带显式 AppID 则优先沿用，否则按安装路径推算）并尝试刷新任务栏固定缓存，使固定图标与运行窗口合并；② 给任务栏 `微信.lnk` 加只读保护，防止微信登录时自动把启动参数覆写为 `--scene=taskbarpins` 冲掉兼容启动器。如果你从旧版工具升级，重新执行一次菜单 `[1]` 即可自动修复；若个别系统或第三方任务栏工具未即时刷新，重启资源管理器即可。**注意不要**对着正在运行的微信窗口右键“固定到任务栏”，否则 Windows 会重新固定指向原版 `Weixin.exe` 的快捷方式（导致冷启动报版本过低）。
- **Q：支持微信 3.9.x 吗？**
  - A：不支持。3.9.x 使用 `WeChat.exe` / `WeChatWin.dll` 与完全不同的版本编码，本工具专为 **电脑版微信 4.x（`Weixin.exe`）** 设计。
- **Q：屏蔽更新后，以后想主动升级或卸载微信怎么办？**
  - A：双击 `Weixin-4.x.x-Toolkit.bat` 依次选 **`[5]`**（恢复更新功能）和 **`[6]`**（还原原版微信图标）即可恢复原状，不影响正常升级或卸载。
- **Q：开启强化层（禁止在 `XPlugin\Plugins` 根目录新建未知目录）有副作用吗？**
  - A：已有的 OCR 识图、小程序、视频播放等常用插件不受影响；但如果未来微信推出需要新建顶级文件夹的全新功能插件，可能会下载失败，届时选 `[5]` 临时恢复即可。

---

## 风险与免责声明

> [!WARNING]
> 1. **无法承诺永久不失效 / 永不弹窗**：本工具可精准封堵已知的本地更新器与 `UpdateNotify` 弹窗数据，大幅降低复发概率；但若未来微信通过主进程聊天长连接直接下发内嵌弹窗，或服务端彻底关闭旧版登录协议，纯本地手段无法突破服务端限制。
> 2. **账号风控风险**：修改运行中客户端的内存版本号属于非官方启动方式，可能违反微信软件许可及服务协议，存在无法量化的账号风控（警告、限制登录等）风险。
> 3. **免责条款**：本项目基于 [MIT License](LICENSE) 开源，仅用于个人技术研究、兼容性测试与系统权限管理学习。**使用本工具产生的任何后果由使用者自行承担。**

---

<div align="center">
  <sub>如果这个工具帮你解决了“当前版本过低”和反复弹窗更新的烦恼，欢迎点一颗 <b>Star</b> 支持一下。</sub>
</div>
