# WSM + macOS Tahoe 一键部署 (新手版)

在 Windows 11 上运行 macOS Tahoe 虚拟机，带 GPU 加速。基于 [HemantKArya/WSM](https://github.com/HemantKArya/WSM)、[aljus7/reims-vgpu](https://github.com/aljus7/reims-vgpu)、[tqmane/metal2vulkan](https://github.com/tqmane/metal2vulkan)，本目录补充了在 Intel Arc 核显（Core Ultra 9 285H 上验证）上跑通所需的补丁和一个交互式安装脚本。

## 你需要准备

| 项目 | 要求 |
|---|---|
| 系统 | Windows 11，已开启「Windows 虚拟机监控程序平台」 |
| 显卡 | 支持 Vulkan 1.3 的核显或独显，驱动保持最新 |
| 硬盘 | 至少 60 GB 空闲（底座约 17 GB，虚拟盘会随使用增长） |
| 内存 | 建议整机 16 GB 以上，给虚拟机 8 GB |
| WSL | 用于修补 OpenCore，没有的话先执行 `wsl --install` |
| macOS 文件 | Tahoe 安装器 ISO，或现成的 wsm 底座 `.qcow2`。本项目不提供 macOS 文件 |

## 三行命令

在普通 PowerShell 里执行（Windows PowerShell 5.1 或 PowerShell 7 都可以）：

```powershell
iwr -useb https://github.com/Therenery/WSM/releases/download/tahoe-oneclick-v1/install-tahoe.ps1 -OutFile install-tahoe.ps1
powershell -ExecutionPolicy Bypass -File .\install-tahoe.ps1
wsm gui start
```

第二行会一步步提问，直接回车就是默认值：

1. 检查电脑（Windows 版本、虚拟化、Vulkan、硬盘、WSL）
2. 下载并安装上游 WSM
3. 覆盖本项目补丁，下载文件会做 SHA256 校验
4. 选择底座：有 ISO 就自动构建，有 `.qcow2` 就导入
5. 选择内存、分辨率、是否开启 WebGL，自动生成 SMBIOS 并创建虚拟机
6. 修补 OpenCore（让 Apple ID 可登录，可选 WebGL 桥接）

其他写法：

```powershell
.\install-tahoe.ps1 -Yes        # 全部使用默认值
.\install-tahoe.ps1 -DryRun     # 只演示流程，不改动电脑
.\install-tahoe.ps1 -Root D:\wsm -NoPath   # 装到别的目录，不改 PATH
```

## 日常使用

```powershell
wsm gui start     # 启动桌面，进入后按 Ctrl+Alt+F 全屏
wsm stop          # 关机
wsm status        # 查看状态
wsm --help        # 全部命令
```

配置文件在 `%LOCALAPPDATA%\wsm\instances\default\manifest.toml`，改完重启即可生效，不需要重新编译：

```toml
ram_mib = 8192            # 内存
display = "1680x1050"     # 分辨率，宽度 2048 以上在 Intel 核显上容易触发驱动超时

[env]
REIMS_VGPU_PRESENT_MODE = "mailbox"      # 呈现模式，immediate 在 Intel 核显上会卡死
METAL2VULKAN_SKIP_INTERLEAVE = "1"       # 绕开 Intel Arc 的 MSAA 交错拷贝死锁
METAL2VULKAN_FAST_COLOR_WRITES = "0"     # 1 可减少着色器开销，但文字会偏糊
```

## 已知问题

- WebGL 需要 macOS 26.7.x，开启后桌面图标（App Store 等）偶有花点或发白，原因是 RGBA16Float 半精度混合在 Intel 核显上有精度差异。
- Intel Arc 上单次 GPU 任务超过 2 秒会触发 Windows 显卡超时（TDR），表现为虚拟机卡死。保持默认的 `1920x1080` 或 `1680x1050` 最稳。
- `immediate` 呈现模式和 `HW_RESOLVE` 都曾导致卡死或系统卷损坏，请保持默认。
- 更换头像需要在系统里重新设置，部分情况下 Apple 账户扩展会报 `Extension process exited`。

## 补丁内容

| 文件 | 作用 |
|---|---|
| `wsm.exe` / `wsmd.exe` | 内存上限可调（`WSM_GPU_MAX_RAM_MIB`），`manifest.toml` 支持 `[env]` 和 `分辨率@ppi` |
| `runtime/qemu/reims_vgpu_c.dll` | 平滑光标插值，`REIMS_VGPU_WINDOW_PPI`，`REIMS_VGPU_PRESENT_MODE`，不支持的纹理格式不再杀掉虚拟机 |
| `runtime/qemu/qemu-system-x86_64.exe` | 音频包装器，把 `dsound` 换成 `sdl` + `usb-audio` |
| `webgl/*.kext` | Lilu 1.7.2 与 ReimsMetalCompat，提供浏览器 WebGL |
| `kernel-patches.plist` | 两条 OpenCore 内核补丁，让 Apple ID 登录可用 |

对应源码分支：

- [Therenery/WSM `local/custom-gpu-ram`](https://github.com/Therenery/WSM/tree/local/custom-gpu-ram)
- [Therenery/metal2vulkan `intel-arc-140t-workaround`](https://github.com/Therenery/metal2vulkan/tree/intel-arc-140t-workaround)
- [Therenery/reims-vgpu `checkpoint-1`](https://github.com/Therenery/reims-vgpu/tree/checkpoint-1)

## 回滚

脚本不会删除任何已有文件。每个虚拟机的磁盘可以用 `qemu-img snapshot -c 名称 disk.qcow2` 建立检查点，用 `-a 名称` 回到检查点。

## 许可

脚本与补丁沿用各上游项目的许可证，QEMU 部分遵循 GPL。macOS 属于 Apple，请在符合 Apple 软件许可协议的前提下使用。
