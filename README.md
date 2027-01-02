<h1 align="center">
  <img src="docs/images/octet.png" width="84" height="84" alt=""><br>
  Octet
</h1>

<p align="center">
  从 macOS 菜单栏看哪张远程加速卡空闲，点开查看显存、计算利用率和进程。<br>
  Spot idle remote accelerators from the macOS menu bar. Click for memory usage, utilization, and processes.
</p>

<p align="center">
  <a href="#简体中文"><strong>简体中文</strong></a>　·　<a href="#english"><strong>English</strong></a>
</p>

![左侧是八张昆仑芯 P800 的状态总览，右侧展开了昇腾 910C 的 0 号卡。Eight Kunlunxin P800 cards on the left and two logical devices with Python processes on Ascend 910C card 0 on the right.](docs/images/overview.png)

<p align="center"><sub>浅色模式下的 P800 总览与深色模式下的 910C 进程详情，均使用模拟数据。<br>
P800 overview in light mode and 910C process details in dark mode, both using sample data.</sub></p>

## 简体中文

[开始使用](#开始使用) · [读懂状态](#读懂状态) · [设备映射](#采集方式与映射) · [自定义架构](#添加架构与监测指令) · [SSH 排查](#ssh-与故障处理) · [从源码构建](#构建与验证) · [English ↓](#english)

### 开始使用

Octet 是一款用 SwiftUI 和 AppKit 编写的原生菜单栏应用，支持 macOS 13 及以上版本。它通过系统自带的 OpenSSH 复用连接，每次只监控一台服务器。每 5 秒尝试采集一次，上一轮未结束时跳过。远端只需 POSIX `sh` 和已有的厂商管理工具。

1. 如果刚克隆仓库，请先[从源码构建](#构建与验证)。打开 `Octet.app`，在**菜单栏**找到两排共八个圆点。Dock 中没有图标，再次打开应用也可以唤出面板。
2. 点击圆点，**搜索并选择服务器**。可以输入 SSH 别名、主机名或用户。首次连接前，请在终端核对主机指纹，并确认密钥或 `ssh-agent` 支持无交互登录。
3. 点击物理卡所在行，**展开进程详情**。面板会列出逻辑设备、进程名、PID 和显存用量。悬停可查看完整进程名。曲线保留最近 24 次有效采样。
4. 点击左上角的主机名**切换服务器**。右下角的齿轮菜单可打开设置、断开连接或退出。

<kbd>⌘ R</kbd> 刷新　 <kbd>⌘ ,</kbd> 打开设置　 <kbd>⌘ Q</kbd> 退出

首次启动不会自动连接。下次启动会恢复仍在配置中的上次目标，主动断开后不会恢复。

底栏的「更新于」记录最近一次成功解析数据的本地时间。「耗时」从发起刷新算到解析完成，包含本轮新建 SSH 会话的时间。下一轮采集时保留原时间并显示「正在采集…」。失败时显示「上次失败」和重试状态。

### 读懂状态

**一个圆点对应一张物理卡。** 当卡号都在 0–7 范围内时，上排从左到右是 0–3，下排是 4–7，缺位留灰。存在更大编号时，菜单栏按物理卡号升序显示前八张，面板仍会列出全部设备。

| 状态 | 判断依据 |
| --- | --- |
| 🟢 空闲 | 采集成功，未发现占用信号 |
| 🔴 占用 | 任一逻辑设备有进程、计算利用率大于零，或显存占用超过保留量估计值 |
| ⚪ 未知（灰色） | 无对应设备、尚未连接、采集失败、设备异常或状态信息不足 |

昇腾卡的健康状态优先于占用情况。任一芯片报告 `Warning`、`Alarm`、`Critical` 或 `Unknown` 时，该卡显示灰色「设备异常」。即使型号为空，仍保留卡号。展开可查看各芯片的状态和可用数据。其他卡照常显示。

设备健康时，即使计算利用率为零，有进程的卡仍显示红色。为减少驱动和固件开销引起的误判，Octet 取 1 GiB 和逻辑设备总显存的 5% 中较大者作为保留量估计值。该经验值可能不适用于所有固件或权限受限的容器。资源分配情况请以调度系统为准。

#### 双芯卡怎么看

以上方深色面板中的 **0 号卡** 为例，两个逻辑设备分别用了 43 和 29 GiB 显存，合计 **72 GiB**。计算利用率取 82% 和 58% 的平均值，得到 **70%**。两个设备共用菜单栏左上角的一个圆点。

![逻辑设备 0 和 1 汇总为物理卡 0，显存为 72 / 128 GiB，计算利用率为 70%。右侧标出八个圆点的卡号，其中 0、3、6 号卡占用。](docs/images/mapping.svg)

进程数按 PID 去重。任一逻辑设备缺少某项指标时，对应的汇总值显示为破折号。显存以二进制单位展示。

### 采集方式与映射

| 架构 | 指令 | 映射 |
| --- | --- | --- |
| Ascend | `npu-smi info`、`npu-smi info -m` | 通过 NPU 和 Chip 找到 Chip Logic ID，按物理 NPU 聚合。映射缓存 60 秒。取 HBM 列，忽略 MCU。 |
| NVIDIA | `nvidia-smi` 的 `--query-gpu`、`-L`、`--query-compute-apps` | 按 GPU UUID 匹配计算进程，将可识别的 MIG UUID 关联到父卡。物理卡显存只统计一次。 |
| Kunlunxin | `xpu-smi` | 读取显存和 XPU-Util，忽略 L3 行。按 PCI 槽位归并可识别的 P800 VF。 |

多种驱动并存时，自动模式按表中顺序检查工具，再检测自定义架构。可在「设置 → 服务器」为目标指定架构。不同驱动、容器可见性和权限可能影响进程列表、MIG 归属和利用率。NVIDIA 内置采集只查询计算进程。

同一页可以覆盖逻辑设备到物理卡的映射。每行填写物理卡号和以逗号分隔的逻辑设备号，例如将 4 个逻辑设备聚合为两张卡。

~~~text
0: 0,1
1: 2,3
~~~

未列出的设备保留原映射，留空恢复自动映射。逻辑设备编号以展开行显示的编号为准。

### 添加架构与监测指令

在「设置 → 自定义架构」点击加号，输入名称与返回下列格式的 shell 指令。使用英文竖线分隔字段，每行一条，数值不带单位。显存和利用率未知时填 `-`。每个逻辑设备对应一行 `D`，编号必须唯一。每个进程对应一行 `P`，填写所属逻辑设备的编号。没有进程时省略 `P` 行。

~~~text
D|物理卡号|逻辑设备号|型号|已用MiB|总MiB|利用率百分数
P|逻辑设备号|PID|进程名|已用MiB
~~~

以下是验证格式的固定示例，实际使用时应替换为读取设备数据的指令，例如用 awk 转换厂商工具的输出。

~~~sh
printf '%s\n' 'D|0|0|Example|4096|65536|35' 'P|0|1234|python|4096'
~~~

默认需要在「服务器」页手动选用。填写「自动检测程序」后，自动模式在内置工具未成功时通过 `command -v` 检测该程序，匹配后会执行对应指令。

> 仅填写可信的只读指令。配置保存在本机 `UserDefaults` 中，未加密，请勿填写密码、令牌或私钥。

### SSH 与故障处理

| 遇到的问题 | 排查方法 |
| --- | --- |
| 找不到服务器 | 检查 `~/.ssh/config` 是否有具体的 `Host` 别名，重新打开目标列表。通配符和否定模式不会单独列出。 |
| SSH 连接失败 | 查看面板提示，并在终端用 `ssh -o BatchMode=yes` 加相同别名测试登录。 |
| SSH 已连接但采集超时 | 在远端给监测指令计时，例如 `time npu-smi info`。如有异常卡，请检查其健康状态。 |
| 找不到监测工具 | 非交互 shell 的 `PATH` 可能与终端不同。确认远端工具路径，或在自定义指令中使用绝对路径。 |

每次打开目标列表时，Octet 会重新读取配置，支持 `Include`、通配文件路径和同一 `Host` 后的多个别名。搜索会匹配显式填写的 `HostName` 和 `User`，实际地址、跳板和证书由系统 SSH 解析。

Octet 为当前目标保持一个独立的 SSH 进程和一个非交互式 `sh -s` 会话。每次刷新都通过同一通道发送采集指令，省去反复启动远端会话的等待。各次指令在独立的 `sh -c` 中执行，标准输入接到 `/dev/null`。它启用 `BatchMode=yes`，严格校验主机密钥，禁止额外的转发和 `LocalCommand`，不会改写 SSH 配置、复用终端的控制套接字或安装远端代理。

建立 SSH 会话并等待 shell 就绪最多用 30 秒（其中 OpenSSH 的 `ConnectTimeout` 为 8 秒）。就绪后每次采集单独限时 45 秒，标准输出和错误输出各限 2 MiB。上一轮尚未结束时跳过定时刷新。失败时显示未知并继续重试。通道断开或超时后，下次刷新会重建会话。监测指令报错或返回格式异常时，仍沿用已就绪的会话。切换目标、休眠和退出会关闭当前会话。

### 构建与验证

需要 macOS 与 Xcode 16 的 Swift 工具链或兼容版本。打开 `Package.swift` 可在 Xcode 中开发。项目无第三方依赖。

~~~sh
swift test
./Scripts/build.sh
open dist/Octet.app
~~~

构建脚本针对本机架构生成 `dist/Octet.app` 和 `dist/Octet.zip`。应用仅使用本地 ad-hoc 签名，未经 Apple 公证。脚本先在临时目录中签名并验证应用，再生成压缩包，以免同步目录追加的 Finder 扩展属性影响严格验证。

离线测试覆盖 SSH 配置、系统 OpenSSH 参数检查、模拟驱动检测、物理卡映射、进程匹配、指令错误、超时和取消。可使用调试版渲染模拟数据的界面，预览模式不连接远端。

~~~sh
swift run Octet --render-preview .build/previews
~~~

### 参考资料

- 菜单栏与弹出面板采用 AppKit 系统组件。参见 [Apple 菜单栏指南](https://developer.apple.com/design/human-interface-guidelines/the-menu-bar)、[Popover 指南](https://developer.apple.com/design/human-interface-guidelines/popovers)。
- SSH 会话和连接选项参见 OpenSSH 的 [ssh](https://man.openbsd.org/ssh.1) 和 [ssh_config](https://man.openbsd.org/ssh_config.5) 手册。
- NVIDIA 设备及计算进程查询参见 [NVIDIA System Management Interface](https://docs.nvidia.com/deploy/nvidia-smi/) 和 [MIG 设备枚举](https://docs.nvidia.com/datacenter/tesla/mig-user-guide/mig-device-names.html)。
- Ascend 字段与映射参见 [华为 npu-smi 基本信息](https://www.hiascend.com/doc_center/source/zh/Atlas%20300I%20Duo%20Inference%20Card/Atlas%20300I%20Duo%20Inference%20Card/apn_016.html) 和 [逻辑设备编号说明](https://www.hiascend.com/en-sg/document/detail/en/mindcluster/2610/toolbox/toolboxug/toolboxug_0213.html)。
- 昆仑芯格式以 P800 实机输出为基础，另对照了 [PaddlePaddle 的 P800 示例](https://github.com/PaddlePaddle/Paddle/issues/75481) 和 [HAMi 的 VF 示例](https://github.com/Project-HAMi/HAMi/issues/1548)。

---

## English

[Quick start](#quick-start) · [Reading the dots](#reading-the-dots) · [Device mapping](#hardware-detection-and-device-mapping) · [Custom hardware](#custom-hardware-and-commands) · [SSH troubleshooting](#ssh-troubleshooting) · [Build from source](#build-and-test) · [简体中文 ↑](#简体中文)

### Quick start

Octet is a native menu bar app for macOS 13 or later, built with SwiftUI and AppKit. It monitors one server at a time over a shared OpenSSH connection. Every five seconds it starts a poll unless the previous one is still running. The server only needs a POSIX `sh` shell and the vendor’s management tools.

1. If you just cloned the repository, [build the app first](#build-and-test). Open `Octet.app` and look for **two rows of four dots** in the menu bar. Octet has no Dock icon. Opening the app again brings up the panel.
2. Click the dots to **choose a server**. Search by SSH alias, hostname, or username. Before connecting for the first time, verify the host fingerprint in Terminal and check that your key or `ssh-agent` supports noninteractive login.
3. Click a card row to **inspect its processes**. The panel lists logical devices, process names, PIDs, and memory usage. Hover over a process name to see it in full. The chart shows the last 24 valid samples.
4. Click the hostname at the top left to **switch servers**. Use the gear menu at the bottom right to open Settings (设置), disconnect (断开连接), or quit (退出 Octet).

<kbd>⌘ R</kbd> Refresh　 <kbd>⌘ ,</kbd> Settings　 <kbd>⌘ Q</kbd> Quit

On first launch, Octet waits for you to choose a server. On subsequent launches, it reconnects to your last server if the alias still exists in your SSH config. Disconnecting clears that selection.

The footer shows the local time when Octet finished parsing the latest successful result (更新于). The elapsed time (耗时) includes SSH startup when a new connection is needed. During the next poll, the timestamp stays visible alongside the progress message (正在采集…). If the poll fails, the footer shows the failure time and retry status.

### Reading the dots

**Each dot represents one physical card.** For card IDs 0–7, the top row shows cards 0–3 and the bottom row shows cards 4–7, from left to right. Missing slots stay gray. If any ID exceeds 7, the menu bar shows the first eight cards in ascending ID order. The panel lists all cards.

| Status | What it means |
| --- | --- |
| 🟢 Idle (空闲) | Octet collected enough data and found no signs of activity. |
| 🔴 Busy (占用) | At least one logical device has a running process, reports nonzero compute utilization, or exceeds the memory threshold. |
| ⚪ Unknown (未知, gray) | The slot is empty, the server is disconnected, the query failed, the device reports a health issue, or the data is incomplete. |

On Ascend, health takes precedence over activity. If any chip reports `Warning`, `Alarm`, `Critical`, or `Unknown`, its card appears gray with a health warning (设备异常). Octet keeps the card ID even if the model is blank. Expand the row to see each chip’s status and available data. Other cards keep their own status.

A running process keeps a healthy card red even at 0% compute utilization. To account for driver and firmware overhead, Octet sets the memory threshold to the greater of 1 GiB or 5% of each logical device’s total memory. Firmware differences and limited visibility inside containers can affect the result. Check your scheduler before assuming an idle card is available to reserve.

#### How a dual-chip card appears

In the [dark preview](docs/images/overview.png), the two logical devices on **card 0** use 43 GiB and 29 GiB of memory, for a total of **72 GiB**. Their compute utilization averages **70%** across the two devices (82% and 58%). Both contribute to the same dot at the top left.

![Devices 0 and 1 share physical card 0, which uses 72 of 128 GiB at 70% average utilization. The grid labels all eight menu bar positions, with cards 0, 3, and 6 busy.](docs/images/mapping-en.svg)

Octet counts each PID once per physical card. If a logical device lacks a metric, the panel shows a dash for that card’s aggregate value. Memory values use binary units.

### Hardware detection and device mapping

| Hardware | Commands | How Octet maps devices |
| --- | --- | --- |
| Ascend | `npu-smi info`, `npu-smi info -m` | Looks up the Chip Logic ID for each NPU and chip pair, then groups by physical NPU. Caches the mapping for 60 seconds, reads HBM usage, and skips MCUs. |
| NVIDIA | `nvidia-smi` with `--query-gpu`, `-L`, and `--query-compute-apps` | Matches compute processes by GPU UUID, maps recognized MIG UUIDs to their parent cards, and counts physical memory once. |
| Kunlunxin | `xpu-smi` | Reads device memory and XPU-Util, skips L3 cache usage, and groups recognized P800 virtual functions by PCI slot. |

Automatic detection tries the built-in tools in the order shown above, then checks custom entries with automatic detection enabled. To select a specific architecture for a host, open **Settings → Servers** (设置 → 服务器) and choose **Hardware architecture** (硬件架构). Driver versions, permissions, and container visibility can affect process lists, MIG associations, and utilization readings. The NVIDIA query covers compute processes only.

To override the mapping, use **Physical cards and logical devices** (物理卡与逻辑设备映射) on the same tab. Enter one physical card ID per line, followed by a colon and a comma-separated list of logical device IDs. This example groups four devices into two cards.

~~~text
0: 0,1
1: 2,3
~~~

Use the logical IDs shown in the expanded card rows. Unlisted devices keep their automatic mappings. Clear the field to restore automatic mapping for all devices.

### Custom hardware and commands

Open **Settings → Custom hardware** (设置 → 自定义架构), click **+**, and enter a name and a shell command. The command must write one record per line to standard output. Separate fields with `|` and omit units from numeric values. Use `-` for unknown memory or utilization.

Write one `D` record per logical device with a unique ID. Add one `P` record per process using its device’s ID. Devices with no processes need only a `D` record.

~~~text
D|physical card ID|logical device ID|model|used MiB|total MiB|utilization percent
P|logical device ID|PID|process name|used MiB
~~~

Use this command to test the format with fixed values. For live monitoring, replace it with a command that reads device metrics, for example a vendor tool piped through `awk`.

~~~sh
printf '%s\n' 'D|0|0|Example|4096|65536|35' 'P|0|1234|python|4096'
~~~

To use the command on a specific host, select the new entry under **Servers** (服务器). To enable automatic detection, fill in **Detection executable** (自动检测程序). If the built-in tools fail, Octet checks for that executable with `command -v` and runs the corresponding command when it finds a match. Click **Save** (保存) to apply your changes.

> Use only trusted, read-only commands. Octet stores configuration locally in `UserDefaults` without encryption. Keep passwords, tokens, and private keys out of these fields.

### SSH troubleshooting

| Symptom | What to check |
| --- | --- |
| A server is missing | Check for a concrete `Host` alias in `~/.ssh/config` and reopen the server list. Wildcards and negated patterns do not appear as separate entries. |
| SSH fails to connect | Read the message in the panel, then test the same alias in Terminal with `ssh -o BatchMode=yes` followed by the alias. |
| A query times out after SSH connects | Time the command on the server, for example with `time npu-smi info`. Check the health of any affected cards. |
| A tool is missing | The remote noninteractive shell may have a different `PATH`. Check the executable’s location or use an absolute path in a custom command. |

Octet rereads the config whenever you open the server list. It supports `Include`, file globs, and multiple aliases on a single `Host` line. Search uses explicit `HostName` and `User` values. The system SSH client resolves the destination, jump hosts, and certificates.

Octet keeps one dedicated SSH process and a noninteractive `sh -s` session open for the selected host. Polls reuse that channel to avoid repeating session startup. Each probe runs in a separate `sh -c` with standard input connected to `/dev/null`. Octet uses `BatchMode=yes`, requires a trusted host key, and disables forwarding and `LocalCommand`. It leaves your SSH config and terminal control sockets alone and installs no remote agent.

Octet allows up to 30 seconds for SSH and the remote shell to become ready, including an 8-second OpenSSH `ConnectTimeout`. Each subsequent probe has a separate 45-second timeout. Standard output and standard error each have a 2 MiB limit. Octet skips scheduled polls while a request is running. On failure it shows unknown status and retries. It opens a fresh session on the next poll after a disconnect or timeout, and keeps the session for command or parsing errors. Switching hosts, putting the Mac to sleep, or quitting closes the current session.

### Build and test

Use macOS with the Swift toolchain from Xcode 16 or a compatible version. Open `Package.swift` in Xcode to work on the project. Octet has no third-party dependencies.

~~~sh
swift test
./Scripts/build.sh
open dist/Octet.app
~~~

The build script produces `dist/Octet.app` and `dist/Octet.zip` for your Mac’s architecture. The app uses a local ad hoc signature and has no Apple notarization. The script signs and verifies the app in a temporary directory before packaging it so Finder metadata from synced folders cannot interfere with strict signature verification.

Offline tests cover SSH configuration, OpenSSH options, simulated hardware detection, card mapping, process matching, command failures, timeouts, and cancellation. To render previews with sample data and no remote connection, run the debug build in preview mode.

~~~sh
swift run Octet --render-preview .build/previews
~~~

### References

- Apple’s design guidance for [the menu bar](https://developer.apple.com/design/human-interface-guidelines/the-menu-bar) and [popovers](https://developer.apple.com/design/human-interface-guidelines/popovers).
- OpenSSH sessions and configuration in [ssh](https://man.openbsd.org/ssh.1) and [ssh_config](https://man.openbsd.org/ssh_config.5).
- NVIDIA’s [System Management Interface](https://docs.nvidia.com/deploy/nvidia-smi/) and [MIG device enumeration](https://docs.nvidia.com/datacenter/tesla/mig-user-guide/mig-device-names.html).
- Huawei’s [npu-smi output fields (Chinese)](https://www.hiascend.com/doc_center/source/zh/Atlas%20300I%20Duo%20Inference%20Card/Atlas%20300I%20Duo%20Inference%20Card/apn_016.html) and [logical device IDs](https://www.hiascend.com/en-sg/document/detail/en/mindcluster/2610/toolbox/toolboxug/toolboxug_0213.html).
- Kunlunxin parsing draws on live P800 output and examples from [PaddlePaddle](https://github.com/PaddlePaddle/Paddle/issues/75481) and [HAMi](https://github.com/Project-HAMi/HAMi/issues/1548).

[简体中文 ↑](#简体中文) · [English ↑](#english)
