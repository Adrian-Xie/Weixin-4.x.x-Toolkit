<div align="center">

<h1>Weixin-4.x.x-Toolkit</h1>

<p>
  <b>PC 版微信 4.x 工具箱：无常驻旧版本兼容启动 & 精准屏蔽更新弹窗，支持一键无损还原</b>
</p>

<p>
  <a href="https://github.com/Adrian-Xie/Weixin-4.x.x-Toolkit/stargazers">
    <img src="https://img.shields.io/github/stars/Adrian-Xie/Weixin-4.x.x-Toolkit?style=flat-square&logo=github&color=07C160" alt="GitHub Stars" />
  </a>
  <img src="https://img.shields.io/badge/Platform-Windows%2010%20%2F%2011%20x64-0078D6?style=flat-square&logo=windows" alt="Windows 10/11 x64" />
  <img src="https://img.shields.io/badge/WeChat-PC%204.x-07C160?style=flat-square&logo=wechat" alt="WeChat PC 4.x" />
  <img src="https://img.shields.io/badge/Python-3.10%2B%20(零第三方依赖)-3776AB?style=flat-square&logo=python" alt="Python 3.10+" />
  <a href="LICENSE">
    <img src="https://img.shields.io/github/license/Adrian-Xie/Weixin-4.x.x-Toolkit?style=flat-square" alt="MIT License" />
  </a>
</p>

<p>
  <a href="#实测效果">实测效果</a> ·
  <a href="#核心优势对比">优势对比</a> ·
  <a href="#30-秒快速上手">快速上手</a> ·
  <a href="#原理与进阶指南">原理与进阶</a> ·
  <a href="#常见问题-faq">常见问题</a> ·
  <a href="#风险与免责声明">免责声明</a>
</p>

</div>

---

> [!TIP]
> **两个功能完全独立、互不捆绑**：只用“精准屏蔽更新弹窗”甚至**不需要安装 Python**；两个都用只需解压后双击 **`Weixin-4.x.x-Toolkit.bat`**，按数字键即可全自动搞定。

---

## 实测效果

<table>
  <tr>
    <td align="center" width="62%">
      <img src="docs/preview-ui.png" alt="微信 4.1.7.59 兼容登录成功界面" />
      <br />
      <sub><b>效果 1：</b>4.1.7.59 突破“版本过低”限制正常登录，桌面 / 任务栏 / 开始菜单图标一键直开</sub>
    </td>
    <td align="center" width="38%">
      <img src="docs/preview-no-update.png" alt="微信 4.1.7.59 检查更新显示已是最新版本" />
      <br />
      <sub><b>效果 2：</b>实测 4.1.7.59 点击“检查更新”显示已是最新版本，不再反复弹窗</sub>
    </td>
  </tr>
</table>

---

## 核心优势对比

PC 微信进入 4.x 架构后，想停留在顺手的旧版本会连踩两个痛点：一是登录提示 **“当前微信版本过低”**，二是传统禁更新脚本过几周就莫名其妙又弹窗——因为腾讯新增了 **`WeixinUpdateNew`**、**`CourgettePatch`** 以及专门下发弹窗策略包（`update.dat`）的 **`UpdateNotify`** 插件。

| 对比维度 | 网上闭源 `.exe` 拖拽工具 | 传统单目录禁更新脚本 | **Weixin-4.x.x-Toolkit** |
| :--- | :---: | :---: | :---: |
| **源码透明度** | 闭源黑箱（难辨是否含木马） | 半公开或硬编码路径 | **100% 纯文本开源可审计，零联网** |
| **操作体验** | 每次手动把微信拖进程序唤起 | 需手动找目录改权限 | **双击 `.bat` 数字菜单，自动升级三大快捷方式** |
| **后台资源占用** | 部分需常驻进程或注入 DLL | 无 | **平时 0 MB 内存、0% CPU（改完即退）** |
| **拦截 `UpdateNotify` / `WeixinUpdateNew`** | 不支持 | 普遍遗漏，过几周反弹弹窗 | **精准覆盖全部 5 个更新/弹窗目录 + 防火墙** |
| **防误伤正常插件（OCR / 小程序 / 播放器）** | — | 粗暴锁死整个目录易搞坏插件 | **精准放行已有正常插件，且不影响卸载** |
| **可逆性 / 一键还原** | 不支持 | 难还原原文件与原权限 | **原子备份原始 DACL 与原文件，一键还原** |

---

## 30 秒快速上手

### 环境要求
- **系统**：Windows 10 / 11（64 位）
- **微信**：PC 版微信 **4.x**（`Weixin.exe` / `Weixin.dll` 架构；不支持 3.9.x）
- **运行环境**：
  - 仅用 **屏蔽更新弹窗**：**无需安装任何额外软件**，Windows 自带 PowerShell 即可。
  - 使用 **低版本兼容启动**：需安装 **64 位 Python 3.10+**（安装时勾选 `Add Python to PATH`，**无需 `pip install` 任何第三方库**）。

### 三步使用
1. 点击仓库右上角绿色按钮 **`Code` → `Download ZIP`**，下载并解压到一个**固定目录**（例如 `D:\Tools\Weixin-4.x.x-Toolkit`，后续快捷方式会调用此目录，请勿移动或删除）。
2. 双击根目录下的 **`Weixin-4.x.x-Toolkit.bat`**，打开中文交互菜单：
   ```text
   [1] 一键配置低版本兼容启动（改桌面/任务栏/开始菜单图标 + 立即启动）
   [2] 一键精准屏蔽微信自动更新与弹窗（自动备份基线，不影响正常插件）
   [3] 懒人全套：先屏蔽更新弹窗，再配置快捷方式并兼容启动微信
   [4] 查看当前微信版本、快捷方式与防更新状态（只读，不改动系统）
   --------------------------------------------------------
   [5] 一键恢复微信更新功能（按基线恢复原权限、原文件并删防火墙规则）
   [6] 一键还原桌面 / 任务栏 / 开始菜单回官方原版快捷方式
   [0] 退出
   ```
3. 按需输入数字回车即可：
   - 想要全套一步到位：输入 **`3`** 回车；
   - 只想屏蔽更新弹窗：输入 **`2`** 回车；
   - 日后想恢复原状：输入 **`5`** 恢复更新、输入 **`6`** 还原原版快捷方式。

> [!NOTE]
> - 涉及修改系统快捷方式、NTFS 权限与防火墙规则时，会自动弹出 **Windows 管理员（UAC）确认框**，点击“是”即可。
> - 建议同时在微信 **设置 → 通用设置** 中关闭自带的“自动更新”。

---

## 原理与进阶指南

<details>
<summary><b>点击展开：核心实现原理（为什么 0 后台占用、不破坏微信签名？）</b></summary>
<br />

1. **低版本兼容启动（`scripts/weixin_launcher.py`）**：
   - 自动读取 `HKCU\Software\Tencent\Weixin\Version` 与当前加载的 `Weixin.dll` 文件版本号交叉校验；
   - 解析 64 位 PE 文件的 `.text` 节区，精准定位版本号立即数指令并缓存精确 RVA 至 `runtime/rva_cache.json`（首次 ~150ms，后续命中缓存仅需几毫秒）；
   - 启动 `Weixin.exe` → 待 `Weixin.dll` 载入后短暂挂起进程 → 校验全部完整指令上下文 → `VirtualProtectEx` 分页改写为目标版本号（默认 `4.2.1.9` = `0xF2542109`）并回读核验 → `FlushInstructionCache` → 恢复进程后**启动器立刻退出**；
   - 写入、回读或刷缓存任一步异常均自动逆序回滚全部字节，**全程不修改硬盘上的官方微信文件**，也不在进程中留存任何第三方 DLL。
2. **精准防更新与防弹窗（`scripts/toggle_update.ps1`）**：
   - 操作前在**不改动源 ACL** 的前提下，只读备份各目标原始 DACL（SDDL）与原文件至 `backups/update_backup/`；
   - 清空并锁定 `%APPDATA%\Tencent\xwechat` 下的 5 个更新相关目录：`update`、`XPlugin\Plugins\UpdateNotify`、`WeixinUpdate`、`WeixinUpdateNew`、`CourgettePatch`；
   - 仅禁止安装目录内的 `WeixinUpdate.exe` 执行并添加 Windows 防火墙出站拦截规则（不锁整个安装目录）；
   - 可选强化层 `-LockNewPlugins`：仅对 `XPlugin\Plugins` 根目录自身禁止新建未知顶级子目录（**不继承**到已有插件内部），保留 OCR、小程序、视频播放等已有插件正常读写。

</details>

<details>
<summary><b>点击展开：未来官方上调最低版本门槛时，如何 1 行更新伪装版本号？</b></summary>
<br />

打开 [`scripts/weixin_launcher.py`](scripts/weixin_launcher.py)，找到顶部第 39 行：

```python
DEFAULT_TARGET_VERSION_HEX = 0xF2542109  # 对应 4.2.1.9
```

将其替换为届时官方最新可登录的微信 4.x 十六进制版本号并保存即可，桌面 / 任务栏 / 开始菜单快捷方式会自动同步生效。

在任意装有最新版官方微信 4.x 的电脑上运行下面一行 PowerShell 即可直接获取精确十六进制值：

```powershell
'0x{0:X8}' -f ([uint32](Get-ItemProperty 'HKCU:\Software\Tencent\Weixin').Version)
```

</details>

<details>
<summary><b>点击展开：关于杀毒软件误报 & 为什么不直接发闭源 .exe？</b></summary>
<br />

- 涉及跨进程内存读写（`WriteProcessMemory` / `VirtualProtectEx`）的程序，打包成未签名 `.exe` 极易被 Windows Defender / 360 / 火绒拦截；同时近年来“银狐”等木马频繁伪装成闭源“微信防撤回/低版本登录工具.exe”传播。
- 因此本仓库刻意保持**纯文本脚本源码交付**，所有代码清晰可读，你可以逐行检查确认**零联网上传、零后台驻留、零后门**。若安全软件提示拦截，将解压目录加入信任白名单即可。

</details>

<details>
<summary><b>点击展开：项目目录结构与开发者命令行 / 单元测试</b></summary>
<br />

```text
Weixin-4.x.x-Toolkit/
├── Weixin-4.x.x-Toolkit.bat       # 主入口：双击打开中文交互菜单
├── scripts/
│   ├── menu.ps1                   # 交互菜单与 UAC 提权调度（自动透传当前登录用户路径）
│   ├── weixin_launcher.py         # 64 位无常驻兼容启动器（零第三方依赖）
│   ├── toggle_update.ps1          # 精准防更新/防弹窗与基线一键还原
│   └── manage_shortcuts.ps1       # 桌面/任务栏/开始菜单微信快捷方式自动升级与还原
├── tests/
│   └── test_weixin_launcher.py    # 10 项单元测试（PE 解析、跨页保护、上下文拦截、全量回滚）
├── docs/                          # 实测效果图
├── LICENSE                        # MIT License
└── .gitignore                     # 自动忽略 runtime/、backups/ 等本地运行产物
```

运行 10 项单元测试（纯本地模拟只读可执行内存页，不触碰运行中的微信）：

```powershell
python -m unittest discover -s tests -v
```

常用只读排查命令：

```powershell
# 只读扫描当前本机 Weixin.dll 的 .text 版本号命中情况（不改内存）
python scripts\weixin_launcher.py --scan

# 只读查看当前防更新权限与防火墙状态
powershell -ExecutionPolicy Bypass -File scripts\toggle_update.ps1 -Mode Status
```

</details>

---

## 常见问题 FAQ

- **Q：改完快捷方式后，为什么桌面点可以，任务栏点一下还是提示版本过低？**
  - A：Windows 10/11 任务栏有时会缓存旧快捷方式，重启一下资源管理器或重启电脑即可刷新缓存。另外请**不要**对正在运行的微信窗口右键重新“固定到任务栏”，否则 Windows 会新建指向原版 `Weixin.exe` 的快捷方式。
- **Q：支持微信 3.9.x 吗？**
  - A：不支持。3.9.x 使用 `WeChat.exe` / `WeChatWin.dll` 与完全不同的版本编码，本工具专为 **PC 微信 4.x（`Weixin.exe`）** 设计。
- **Q：屏蔽更新后，以后想主动升级或卸载微信怎么办？**
  - A：随时双击 `Weixin-4.x.x-Toolkit.bat` 依次选 **`[5]`**（恢复更新）和 **`[6]`**（还原快捷方式）即可恢复原状，不影响任何正常卸载或升级。
- **Q：开启了强化层（`-LockNewPlugins`）会有什么副作用吗？**
  - A：已有的 10 余个常用插件（OCR、小程序、视频播放等）目录不受影响；但如果未来微信推出需要新建顶级文件夹的全新功能插件，可能会下载失败，届时选 `[5]` 临时恢复即可。

---

## 风险与免责声明

> [!WARNING]
> 1. **无法承诺永久不失效 / 永不弹窗**：本工具可精准封堵已知的本地更新器与 `UpdateNotify` 弹窗数据，大幅降低复发概率；但若未来微信通过主进程聊天长连接直接下发内嵌弹窗，或服务端彻底关闭旧版登录协议，纯本地手段无法突破服务端策略。
> 2. **账号风控风险**：修改运行中客户端的内存版本号属于非官方启动方式，可能违反微信软件许可及服务协议，存在无法量化的账号风控（警告、限制登录等）风险。
> 3. **免责条款**：本项目基于 [MIT License](LICENSE) 开源，仅用于个人技术研究、兼容性测试与系统权限管理学习。**使用本工具产生的任何后果由使用者自行承担。**

---

<div align="center">
  <sub>如果这个小工具帮你省去了反复弹窗和降级折腾的烦恼，欢迎点一颗 <b>Star</b> 支持一下。</sub>
</div>
