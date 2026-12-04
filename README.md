# Windows C 盘清理工具 —— C盘爆满 / 磁盘空间不足 / 临时文件清理

一套**只读扫描 + 风险分级**的 Windows 系统盘空间回收工具。纯 PowerShell，免安装、零依赖、不驻留后台。

解决的是最常见的一个问题：**C 盘满了，但不知道空间去哪了，也不敢乱删。**

> 核心原则：**先测量，再分级，只删白名单**。凡是删了需要重新下载、重装、或者根本找不回来的东西，这个工具一律不自动删。

**[↓ 下载最新版 zip](https://github.com/aizhawai/windows-disk-cleanup/releases/latest)** —— 解压即用，无需安装、无需联网。

---

## 你可能在搜这些

按你遇到的症状直接跳转，不用从头读：

| 你搜的问题 | 对应内容 |
|---|---|
| C盘满了怎么清理 / C盘爆满怎么办 | [六阶段清理流程](docs/标准流程.md) |
| C盘空间不足 / 系统盘飘红 / 只剩几个 G | [先跑一次只读体检](#快速开始)，看空间到底被谁吃了 |
| 临时文件太大 / %TEMP% 能删吗 | [风险分级 · L1](docs/风险分级.md) |
| Windows 更新缓存能删吗 | [常见问题 Q3](docs/常见问题.md) |
| WinSxS 太大能不能删 | [常见问题 Q4](docs/常见问题.md) |
| hiberfil.sys / pagefile.sys 是什么 | [常见问题 Q5、Q6](docs/常见问题.md) |
| Windows.old 怎么删 | [常见问题 Q7](docs/常见问题.md) |
| 清理软件不敢用 / 怕误删 | [安全设计](#安全设计) —— 本工具不碰个人文件 |
| 清理完空间没变多 | [常见问题 Q9](docs/常见问题.md) |

同一个工具的其它叫法：C盘清理工具、C盘瘦身、C盘空间不足修复、磁盘清理、系统盘垃圾清理、Windows 临时文件清理、C盘扩容前的空间回收。

---

![界面截图](docs/img/gui.png)

## 特性

| 能力 | 说明 |
|---|---|
| **只读扫描** | `Scan-Disk.ps1` 全盘计量，产出 Markdown / JSON / CSV 三份报告，**不删任何东西** |
| **逐层钻取** | `Drill-Disk.ps1` 从顶层目录一直钻到具体文件，定位真正的空间黑洞 |
| **风险分级** | 每个清理点标注 L1（低风险）/ L2（中风险）/ L3（个人数据），附官方处置命令 |
| **勾选式清理** | `Clean-GUI.ps1` 图形界面，逐项勾选要清的内容，每项显示实时体积 |
| **白名单删除** | 只处理明确的缓存/临时目录，个人文件夹永不进入清理列表 |
| **全程留痕** | 每次操作写日志，前后剩余空间可对照 |

## 什么情况适合用

- C 盘剩余空间跌破 10%，系统开始提示"磁盘空间不足"
- Windows 更新反复失败（空间不够装补丁）
- 装不下新软件，但又不知道哪个目录能删
- 用了某些"一键优化"工具后不放心，想看清到底什么占了空间
- 想把 C 盘恢复到健康水位，并且**不想重装系统**

## 快速开始

### 方式一：图形界面（推荐）

1. 从 [Releases](https://github.com/aizhawai/windows-disk-cleanup/releases/latest) 下载 `windows-disk-cleanup-v1.0.0.zip`，解压到任意目录（**不要**放在 C 盘根目录）
2. 双击 **`3-勾选清理.bat`**
3. 等统计完成（首次 1~2 分钟，`组件存储` 那项要遍历十几万个文件，界面会显示进度）
4. 勾选想清理的项目 → 点「开始清理（仅 L1）」→ 确认

### 方式二：先体检，不动手

双击 **`1-扫描.bat`**，跑完自动打开报告目录。看懂了再决定清什么。

### 方式三：命令行（适合脚本化）

```powershell
# 只读体检
powershell -NoProfile -ExecutionPolicy Bypass -File .\Scan-Disk.ps1 -Drive C:

# 钻取某个目录
powershell -NoProfile -ExecutionPolicy Bypass -File .\Drill-Disk.ps1 -Path C:\Users -Top 15

# 演练（不删）
powershell -NoProfile -ExecutionPolicy Bypass -File .\Clear-Disk.ps1

# 执行低风险清理
powershell -NoProfile -ExecutionPolicy Bypass -File .\Clear-Disk.ps1 -Category safe -Execute
```

> 如果双击 .bat 报「禁止运行脚本」，在 PowerShell 里执行一次：
> `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`
> .bat 内部已经带了 `-ExecutionPolicy Bypass`，一般不需要这一步。

---

## 清理项分级

| 级别 | 含义 | 工具行为 |
|---|---|---|
| **L1 低风险** | 纯缓存、临时文件，删掉会自动重建 | 可勾选，**执行删除** |
| **L2 中风险** | 有代价的操作（失去休眠、无法卸载更新…） | 只列体积 + 给出官方命令，**永不自动执行** |
| **L3 个人数据** | 桌面、文档、下载、图片 | 不进入列表，**完全不经手** |

完整清单见 **[docs/风险分级.md](docs/风险分级.md)**。

L1 覆盖：用户/系统临时文件、回收站、Windows 更新缓存、传递优化缓存、浏览器缓存、崩溃转储、错误报告、缩略图缓存、INetCache、Prefetch、商店应用临时状态、第三方工具日志、开发工具缓存。

L2 覆盖：Windows.old、WinSxS 组件存储、休眠文件、页面文件、系统还原点、Windows 日志、WSL/Docker 虚拟磁盘。

---

## 安全设计

**工具不会碰的东西**

- 桌面、文档、下载、图片、任何个人文件
- `C:\Windows\WinSxS`、`C:\Windows\Installer`、`DriverStore`、`System32`
- `pagefile.sys`、`hiberfil.sys`（要改只能走系统设置，工具只给命令）
- 浏览器密码、Cookie、书签、历史记录（只清 Cache/Code Cache/GPUCache）
- 任何第三方软件的配置、会话、数据库

**删除行为的三道闸**

1. **白名单**：路径必须命中内置清单，不在清单里的一律跳过
2. **年龄闸**：临时文件默认只删 24 小时未修改的（`-MinAgeHours` 可调）
3. **占用跳过**：被进程占用的文件跳过并计数，不强删、不解锁、不提权

**L2 只给命令不执行**——因为它需要人来判断代价，工具不替你做决定。

---

## 目录结构

```
windows-disk-cleanup/
├── 1-扫描.bat               双击：只读体检
├── 2-清理.bat               双击：固定清单清理（需输入 YES）
├── 3-勾选清理.bat           双击：图形界面，逐项勾选
├── Scan-Disk.ps1           全盘扫描，输出三份报告
├── Drill-Disk.ps1          目录钻取，定位元凶
├── Clear-Disk.ps1          命令行清理器，默认演练
├── Clean-GUI.ps1           勾选式清理器本体
└── docs/
    ├── 标准流程.md          六阶段作业流程（推荐先读）
    ├── 风险分级.md          L1/L2/L3 完整清单与官方命令
    ├── 常见问题.md          14 个高频问题逐条解答
    └── 验证与脱敏.md        测试方法与数据脱敏流程
```

---

## 系统要求

| 项目 | 要求 |
|---|---|
| 系统 | Windows 10 / 11（Windows Server 2016+ 也可） |
| PowerShell | 5.1（系统自带）或 7.x |
| 权限 | 普通用户可读扫描；清理 `C:\Windows\Temp` 等路径需要管理员 |
| 依赖 | 无。不需要 .NET SDK、不需要 Python、不需要联网 |

---

## 常见问题

详见 **[docs/常见问题.md](docs/常见问题.md)**，这里只列最常问的：

**Q：C 盘满了，第一步该做什么？**
先扫描，别先删。双击 `1-扫描.bat`，看清是哪个目录占的，再决定动哪里。

**Q：会误删我的东西吗？**
不会。工作目录、桌面、文档、下载都不在清理范围内。唯一有"不可恢复"性质的是**回收站**（L1，默认勾选但会二次确认），清空前请自行确认里面没有要找回的文件。

**Q：为什么清理完空间没增加多少？**
正常。C 盘的"隐形占用"主要在 L2（WinSxS、休眠文件、页面文件）和大文件，L1 只是解决"可安全回收"的那部分。

**Q：杀毒软件报毒？**
纯 PowerShell 脚本，没有编译产物、没有网络请求。部分杀软对"批量删除文件"的行为敏感，属于行为误报，可加信任或直接查看源码。

**Q：浏览器缓存清不掉？**
浏览器正在运行时缓存文件被占用。关闭浏览器后重新统计再清一次即可。

---

## 文档

- [标准作业流程](docs/标准流程.md) —— 从体检到防复发的完整六阶段
- [风险分级说明](docs/风险分级.md) —— 每个清理项为什么是 L1/L2、对应什么官方命令
- [常见问题](docs/常见问题.md) —— 14 个高频问题，含 WinSxS / hiberfil / Windows.old
- [验证与脱敏](docs/验证与脱敏.md) —— 工具怎么测的、发布前怎么脱敏

## 许可

[MIT](LICENSE)

---

<sub>关键词：C盘清理、C盘爆满、C盘空间不足、C盘瘦身、磁盘空间清理、临时文件清理、系统盘清理、Windows更新缓存、WinSxS清理、hiberfil.sys、pagefile.sys、Windows.old、回收站清理、电脑清理工具、Windows cleanup、disk cleanup、free up disk space</sub>