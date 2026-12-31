# Octet

Octet 是一个用 SwiftUI 和 AppKit 编写的 macOS 菜单栏应用。它通过系统自带的 OpenSSH 监控一台远程服务器，每 5 秒读取一次加速卡状态。远端只需要 POSIX sh 和已有的厂商管理工具。

## 开始使用

1. 在 macOS 13 或更高版本上打开 `dist/Octet.app`。Octet 只在菜单栏显示八个圆点，Dock 中没有图标。再次打开应用也可以唤出面板。
2. 点击圆点，搜索 SSH 别名、主机名或用户，选择一个目标。首次连接前，请在终端确认主机指纹并确保密钥或 ssh-agent 支持无交互登录。
3. 点击物理卡行查看逻辑设备、进程名、PID 和占用显存。悬停可查看完整进程名。曲线保留最近 24 次有效采样。
4. 点击顶部主机名切换服务器。右下角齿轮菜单可以进入设置、断开连接或退出。⌘R 刷新，⌘, 打开设置，⌘Q 退出。

首次启动不会自动连接。下次启动会恢复仍在配置中的上次目标，主动断开后不会恢复。打开目标列表时重新读取 ~/.ssh/config，支持 Include、通配文件路径和同一 Host 后的多个别名。只枚举具体别名，过滤通配符和否定模式。搜索使用显式填写的 HostName 和 User，实际地址、跳板和证书等由系统 SSH 解析。

## 读懂状态

圆点按从左到右、从上到下排列。卡号在 0–7 时按卡号定位，缺位留灰。存在更大编号时按物理卡号升序显示前八张，面板列出全部设备。

| 颜色 | 含义 |
| --- | --- |
| 绿色 | 采集成功，未发现占用信号 |
| 红色 | 任一逻辑设备有进程、计算利用率大于零，或显存占用超过保留量估计值 |
| 灰色 | 无对应设备、尚未连接、采集失败或缺少足够的状态信息 |

保留量按 1 GiB 和逻辑设备总显存的 5% 中较大者估算，避免将驱动或固件基础开销计为任务。即使利用率为零，有进程仍显示红色。该经验值可能不适用于所有固件或权限受限的容器。颜色无法证明资源已被调度系统分配或释放。

物理卡显存为各逻辑设备之和，计算利用率为算术平均，进程数按 PID 去重。任一逻辑设备缺少对应指标时，聚合值显示为破折号。显存以二进制单位展示。

## 采集方式与映射

| 架构 | 指令 | 映射 |
| --- | --- | --- |
| Ascend | npu-smi info、npu-smi info -m | 物理 NPU 和 Chip 对应 Chip Logic ID，按物理 NPU 聚合。映射缓存 60 秒。取 HBM 列，忽略 MCU。 |
| NVIDIA | nvidia-smi --query-gpu、-L、--query-compute-apps | 按 GPU UUID 匹配计算进程，将可识别的 MIG UUID 关联到父卡。物理卡显存只统计一次。 |
| Kunlunxin | xpu-smi | 读取显存和 XPU-Util，忽略 L3 行。按 PCI 槽位归并可识别的 P800 VF。 |

多种驱动并存时，自动模式按表中顺序检查工具，再检测自定义架构。可在「设置 → 服务器」为目标指定架构。不同驱动、容器可见性和权限可能影响进程列表、MIG 归属和利用率。NVIDIA 内置采集只查询计算进程。

同一页可以覆盖逻辑设备到物理卡的映射。每行填写物理卡号和以逗号分隔的逻辑设备号，例如将 4 个逻辑设备聚合为两张卡。

~~~text
0: 0,1
1: 2,3
~~~

未列出的设备保留原映射，留空恢复自动映射。逻辑设备编号以展开行显示的编号为准。

## 添加架构与监测指令

在「设置 → 自定义架构」点击加号，输入名称与返回下列格式的 shell 指令。使用英文竖线分隔字段，每行一条，数值不带单位。显存和利用率未知时填减号。逻辑设备号必须唯一，进程行关联同一个编号。可省略无进程设备的 P 行。

~~~text
D|物理卡号|逻辑设备号|型号|已用MiB|总MiB|利用率百分数
P|逻辑设备号|PID|进程名|已用MiB
~~~

以下是验证格式的固定示例，实际使用时应替换为读取设备数据的指令，例如用 awk 转换厂商工具的输出。

~~~sh
printf '%s\n' 'D|0|0|Example|4096|65536|35' 'P|0|1234|python|4096'
~~~

默认需要在「服务器」页手动选用。填写「自动检测程序」后，自动模式在内置工具未成功时通过 command -v 检测该程序，匹配后会执行对应指令。仅填写可信的只读指令。配置保存在本机 UserDefaults 中，未加密，请勿填写密码、令牌或私钥。

## SSH 与故障处理

- 使用独立的短路径私有控制套接字，启用 ControlMaster=auto、ControlPersist=20s 和 BatchMode=yes。严格校验已知主机密钥。禁止额外的转发和 LocalCommand。不会修改用户 SSH 配置或在远端安装代理。
- 单次请求超时为 15 秒，标准输出和错误输出各限 2 MiB。上一次请求未结束时跳过下一次定时触发。失败后清空状态，继续重试。切换目标、休眠和退出会关闭上一个会话。
- 远端非交互 shell 的 PATH 可能与终端不同。若工具未识别，可在远端确认实际路径，或在设置中指定使用绝对路径的自定义采集指令。
- 所有状态都来自远端最新一次采样。连接失败时检查面板中的提示，并在终端用 ssh -o BatchMode=yes 及相同别名核实登录是否成功。

## 构建与验证

需要 macOS 与 Xcode 16 的 Swift 工具链或兼容版本。打开 Package.swift 可在 Xcode 中开发。项目无第三方依赖。

~~~sh
swift test
./Scripts/build.sh
open dist/Octet.app
~~~

构建脚本针对本机架构生成 dist/Octet.app 和 dist/Octet.zip。应用经本地 ad-hoc 签名，未使用 Developer ID 公证。压缩包在临时目录签名并验证后生成，可避免同步目录追加的 Finder 扩展属性影响严格验证。

离线测试覆盖 SSH 配置、系统 OpenSSH 参数检查、模拟驱动检测、物理卡映射、进程匹配、指令错误、超时和取消。可使用调试版渲染模拟数据的界面，预览模式不连接远端。

~~~sh
swift run Octet --render-preview .build/previews
~~~

## 参考资料

- 菜单栏与弹出面板采用 AppKit 系统组件。参见 [Apple 菜单栏指南](https://developer.apple.com/design/human-interface-guidelines/the-menu-bar)、[Popover 指南](https://developer.apple.com/design/human-interface-guidelines/popovers)。
- 连接复用与配置语法参见 [OpenSSH ssh_config](https://man.openbsd.org/ssh_config)。
- NVIDIA 设备及计算进程查询参见 [NVIDIA System Management Interface](https://docs.nvidia.com/deploy/nvidia-smi/) 和 [MIG 设备枚举](https://docs.nvidia.com/datacenter/tesla/mig-user-guide/mig-device-names.html)。
- Ascend 字段与映射参见 [华为 npu-smi 基本信息](https://www.hiascend.com/doc_center/source/zh/Atlas%20300I%20Duo%20Inference%20Card/Atlas%20300I%20Duo%20Inference%20Card/apn_016.html) 和 [逻辑设备编号说明](https://www.hiascend.com/en-sg/document/detail/en/mindcluster/2610/toolbox/toolboxug/toolboxug_0213.html)。
- 昆仑芯格式以 P800 实机输出为基础，另对照了 [PaddlePaddle 的 P800 示例](https://github.com/PaddlePaddle/Paddle/issues/75481) 和 [HAMi 的 VF 示例](https://github.com/Project-HAMi/HAMi/issues/1548)。
