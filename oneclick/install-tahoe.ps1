<#
.SYNOPSIS
  WSM + Tahoe 一键部署脚本 (新手版, 交互式)。

.DESCRIPTION
  在 Windows 11 上部署 macOS Tahoe 虚拟机 (WSM + reims-vgpu + metal2vulkan 补丁版)。
  步骤:
    1. 检查电脑 (Windows 版本, 虚拟化, 显卡驱动, 硬盘空间)
    2. 下载并安装上游 WSM (HemantKArya/WSM v0.1.0)
    3. 覆盖本项目的补丁文件 (Intel 核显防卡死, 8G 以上内存, 音频, 清晰光标, 参数热改)
    4. 导入或构建 macOS 底座 (macOS 安装器需要你自己准备, 本项目不提供)
    5. 创建虚拟机, 写入内存/分辨率/WebGL 等参数
    6. 修补 OpenCore (Apple ID 登录, 可选 WebGL 桥接)

  常用写法:
    交互式:      .\install-tahoe.ps1
    全默认:      .\install-tahoe.ps1 -Yes
    只看流程:    .\install-tahoe.ps1 -DryRun
    隔离测试:    .\install-tahoe.ps1 -Root D:\wsm-test -NoPath

  本脚本只改动 -Root 目录 (默认 %LOCALAPPDATA%\wsm) 与当前用户的 PATH / WSM_HOME。
#>
[CmdletBinding()]
param(
    [string]$Root = (Join-Path $env:LOCALAPPDATA 'wsm'),
    [string]$Name = 'default',
    [string]$PatchRepo = 'Therenery/WSM',
    [string]$PatchTag = 'tahoe-oneclick-v1',
    [string]$UpstreamUrl = 'https://github.com/HemantKArya/WSM/releases/download/v0.1.0/wsm-setup.zip',
    [string]$LocalUpstreamZip,
    [string]$LocalPatchZip,
    [switch]$Yes,
    [switch]$DryRun,
    [switch]$NoPath,
    [switch]$SkipBase
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$Work = Join-Path $env:TEMP ('wsm-oneclick-' + [guid]::NewGuid().ToString('N').Substring(0, 8))

function Say($m)  { Write-Host "[wsm] $m" -ForegroundColor Cyan }
function Ok($m)   { Write-Host "[ok ] $m" -ForegroundColor Green }
function Warn($m) { Write-Host "[注意] $m" -ForegroundColor Yellow }
function Fail($m) { Write-Host "[失败] $m" -ForegroundColor Red; throw $m }

function Ask([string]$prompt, [string]$default) {
    if ($Yes) { return $default }
    $v = Read-Host "$prompt [默认 $default]"
    if ([string]::IsNullOrWhiteSpace($v)) { return $default }
    return $v.Trim()
}

function Choose([string]$prompt, [string[]]$options, [int]$defaultIndex) {
    Write-Host $prompt
    for ($i = 0; $i -lt $options.Count; $i++) { Write-Host ("  {0}) {1}" -f ($i + 1), $options[$i]) }
    if ($Yes) { return $defaultIndex }
    $v = Read-Host ("输入编号 [默认 {0}]" -f ($defaultIndex + 1))
    if ([string]::IsNullOrWhiteSpace($v)) { return $defaultIndex }
    $n = 0
    if ([int]::TryParse($v, [ref]$n) -and $n -ge 1 -and $n -le $options.Count) { return $n - 1 }
    return $defaultIndex
}

function Download([string]$url, [string]$out) {
    if ($DryRun) { Say "(演练) 下载 $url"; return }
    Say "下载 $url"
    Invoke-WebRequest -Uri $url -OutFile $out -UseBasicParsing
}

function Test-Sha256([string]$file, [string]$expected) {
    if ($DryRun) { return }
    $h = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLower()
    if ($h -ne $expected.ToLower()) { Fail "校验失败: $file (期望 $expected, 实际 $h)" }
}

function Set-ManifestKey([string]$text, [string]$key, [string]$value) {
    $pattern = '(?m)^' + [regex]::Escape($key) + '\s*=.*$'
    if ($text -match $pattern) { return [regex]::Replace($text, $pattern, "$key = $value") }
    return $text
}

# ------------------------------------------------------------------ 1. 检查电脑
Say '第 1 步: 检查电脑'
$os = [Environment]::OSVersion.Version
if ($os.Build -lt 22000) { Warn "当前 Windows 版本 $($os.Build) 低于 Windows 11 (22000), 可能无法运行" } else { Ok "Windows 构建号 $($os.Build)" }

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$whpx = $null
if ($isAdmin) {
    try { $whpx = (Get-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform).State } catch { }
}
if ($whpx -eq 'Enabled') { Ok 'Windows 虚拟机监控程序平台 (WHPX) 已开启' }
elseif ($whpx) { Warn "WHPX 状态是 $whpx。请用管理员 PowerShell 执行: Enable-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform  然后重启" }
else { Warn '没有管理员权限, 无法检测 WHPX。若后面启动失败, 请在 "启用或关闭 Windows 功能" 中勾选 "Windows 虚拟机监控程序平台" 并重启' }

if (Test-Path "$env:WINDIR\System32\vulkan-1.dll") { Ok '检测到 Vulkan 运行库' } else { Warn '没有找到 vulkan-1.dll, 请更新显卡驱动' }
$gpus = Get-CimInstance Win32_VideoController | Select-Object -ExpandProperty Name
Say ('显卡: ' + ($gpus -join ' / '))

$rootDrive = [IO.Path]::GetPathRoot([IO.Path]::GetFullPath($Root))
$free = [math]::Round((Get-PSDrive ($rootDrive.Substring(0, 1))).Free / 1GB, 1)
if ($free -lt 60) { Warn "$rootDrive 剩余 $free GB, 建议至少 60 GB (底座约 17 GB, 虚拟盘会随使用增长)" } else { Ok "$rootDrive 剩余 $free GB" }

$wslOk = $false
try { $null = & wsl.exe --status 2>&1; if ($LASTEXITCODE -eq 0) { $wslOk = $true } } catch { }
if ($wslOk) { Ok '检测到 WSL (用于修补 OpenCore)' } else { Warn '没有检测到 WSL。第 6 步需要 WSL, 可用 "wsl --install" 安装后重新运行本脚本' }

# ------------------------------------------------------------------ 2. 上游 WSM
Say '第 2 步: 安装上游 WSM'
New-Item -ItemType Directory -Force -Path $Work | Out-Null
$upZip = Join-Path $Work 'wsm-setup.zip'
if ($LocalUpstreamZip) { $upZip = $LocalUpstreamZip } else { Download $UpstreamUrl $upZip }
if ($DryRun) { Say "(演练) 解压并运行上游 install.ps1 -> $Root" }
else {
    $upDir = Join-Path $Work 'upstream'
    Expand-Archive -LiteralPath $upZip -DestinationPath $upDir -Force
    $upParams = @{ Root = $Root }
    if ($NoPath) { $upParams['NoPath'] = $true }
    & (Join-Path $upDir 'install.ps1') @upParams
}

# ------------------------------------------------------------------ 3. 补丁
Say '第 3 步: 覆盖补丁文件'
$patchZip = Join-Path $Work 'tahoe-patch.zip'
if ($LocalPatchZip) { $patchZip = $LocalPatchZip }
else {
    $base = "https://github.com/$PatchRepo/releases/download/$PatchTag"
    Download "$base/tahoe-patch.zip" $patchZip
    $shaFile = Join-Path $Work 'tahoe-patch.sha256'
    Download "$base/tahoe-patch.sha256" $shaFile
    if (-not $DryRun) { Test-Sha256 $patchZip ((Get-Content -LiteralPath $shaFile -Raw).Trim().Split(' ')[0]) }
}
$patchDir = Join-Path $Work 'patch'
if ($DryRun) { Say "(演练) 解压补丁并复制到 $Root" }
else {
    Expand-Archive -LiteralPath $patchZip -DestinationPath $patchDir -Force
    foreach ($f in @('wsm.exe', 'wsmd.exe', 'libcrypto-3-x64__.dll', 'libssl-3-x64__.dll', 'zlib1__.dll', 'libgcc_s_seh-1.dll', 'libwinpthread-1.dll')) {
        Copy-Item -LiteralPath (Join-Path $patchDir $f) -Destination (Join-Path $Root $f) -Force
    }
    $q = Join-Path $Root 'runtime\qemu'
    New-Item -ItemType Directory -Force -Path $q | Out-Null
    $realExe = Join-Path $q 'qemu-system-x86_64.real.exe'
    if (-not (Test-Path $realExe)) { Copy-Item -LiteralPath (Join-Path $q 'qemu-system-x86_64.exe') -Destination $realExe -Force }
    Copy-Item -LiteralPath (Join-Path $patchDir 'runtime\qemu\reims_vgpu_c.dll') -Destination $q -Force
    Copy-Item -LiteralPath (Join-Path $patchDir 'runtime\qemu\qemu-system-x86_64.exe') -Destination $q -Force
    Ok "补丁已写入 $Root"
}

$env:WSM_HOME = $Root
if (-not $NoPath -and -not $DryRun) { [Environment]::SetEnvironmentVariable('WSM_HOME', $Root, 'User') }
$wsm = Join-Path $Root 'wsm.exe'

# ------------------------------------------------------------------ 4. 底座
$baseChoice = 2
if (-not $SkipBase) {
    Say '第 4 步: macOS 底座'
    Write-Host '本项目不提供 macOS 文件。请自行准备 Tahoe 安装器 ISO, 或他人导出的 wsm 底座文件 (.qcow2)。'
    $baseChoice = Choose '请选择:' @('我有 Tahoe 安装器 ISO (自动构建底座, 需要较长时间)', '我有 wsm 底座文件 (.qcow2, 直接导入)', '稍后自己处理') 2
    if ($baseChoice -eq 0) {
        $iso = Ask 'ISO 文件完整路径' ''
        if (-not (Test-Path -LiteralPath $iso)) { Fail "找不到文件: $iso" }
        if ($DryRun) { Say "(演练) wsm base build --iso `"$iso`"" } else { & $wsm base build --iso $iso; if ($LASTEXITCODE -ne 0) { Fail 'base build 失败' } }
    }
    elseif ($baseChoice -eq 1) {
        $img = Ask '底座文件完整路径' ''
        if (-not (Test-Path -LiteralPath $img)) { Fail "找不到文件: $img" }
        $sha = Ask '该文件的 SHA256 (不知道可留空)' ''
        $a = @('base', 'import', $img); if ($sha) { $a += @('--sha256', $sha) }
        if ($DryRun) { Say "(演练) wsm $($a -join ' ')" } else { & $wsm @a; if ($LASTEXITCODE -ne 0) { Fail 'base import 失败' } }
    }
    else { Warn '已跳过底座。之后请运行 wsm base build --iso <ISO> 或 wsm base import <文件>, 再重新运行本脚本' }
}
if ($baseChoice -eq 2) { Say '没有底座, 到此结束。补丁已安装, 底座准备好后重新运行本脚本即可。'; return }

# ------------------------------------------------------------------ 5. 创建虚拟机
Say '第 5 步: 创建虚拟机'
$ramGB = [int](Ask '内存 GB (4 / 8 / 16, 8 以上需要本项目补丁)' '8')
$resIdx = Choose '分辨率:' @('1920x1080 (16:9, 最稳)', '1680x1050 (16:10, 铺满多数笔记本)', '1440x900 (16:10, 最流畅但偏糊)') 0
$res = @('1920x1080', '1680x1050', '1440x900')[$resIdx]
$webIdx = Choose '浏览器 WebGL:' @('开启 (WebGL 可用, 桌面图标偶有花点)', '关闭 (图标干净, 网页 3D 不可用)') 0
$webgl = ($webIdx -eq 0)
$vcpus = [math]::Min(8, [math]::Max(2, [int]([Environment]::ProcessorCount / 2)))

if ($DryRun) { Say "(演练) wsm create --gpu --name $Name --ram $($ramGB * 1024) --vcpus $vcpus" }
else {
    $env:WSM_GPU_MAX_RAM_MIB = '16384'
    & $wsm create --gpu --name $Name --ram ($ramGB * 1024) --vcpus $vcpus
    if ($LASTEXITCODE -ne 0) { Fail 'wsm create 失败' }
}

# SMBIOS: 序列号用 OpenCorePkg 的 macserial 生成, 失败时回退到随机值
$serial = ''; $mlb = ''
if (-not $DryRun) {
    try {
        $rel = Invoke-RestMethod 'https://api.github.com/repos/acidanthera/OpenCorePkg/releases/latest' -Headers @{ 'User-Agent' = 'wsm-oneclick' }
        $asset = $rel.assets | Where-Object { $_.name -like '*RELEASE.zip' } | Select-Object -First 1
        $ocz = Join-Path $Work 'oc.zip'
        Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $ocz -UseBasicParsing
        Expand-Archive -LiteralPath $ocz -DestinationPath (Join-Path $Work 'oc') -Force
        $ms = Get-ChildItem (Join-Path $Work 'oc') -Recurse -Filter 'macserial.exe' | Select-Object -First 1
        $line = & $ms.FullName -m iMac20,1 -n 1 | Select-Object -First 1
        $parts = $line -split '\|'
        $serial = $parts[0].Trim(); $mlb = $parts[1].Trim()
    } catch { Warn "macserial 获取失败 ($($_.Exception.Message)), 使用随机序列号" }
}
if (-not $serial) {
    $chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ0123456789'
    $serial = 'C02' + (-join (1..9 | ForEach-Object { $chars[(Get-Random -Maximum $chars.Length)] }))
    $mlb = 'C02' + (-join (1..14 | ForEach-Object { $chars[(Get-Random -Maximum $chars.Length)] }))
}
$uuid = [guid]::NewGuid().ToString().ToUpper()
$mac = '00:23:12:{0:X2}:{1:X2}:{2:X2}' -f (Get-Random -Maximum 256), (Get-Random -Maximum 256), (Get-Random -Maximum 256)

$manifestPath = Join-Path $Root "instances\$Name\manifest.toml"
if ($DryRun) { Say "(演练) 写入 $manifestPath : 内存 $ramGB GB, 分辨率 $res, WebGL=$webgl, SMBIOS iMac20,1" }
else {
    $t = Get-Content -LiteralPath $manifestPath -Raw
    $t = Set-ManifestKey $t 'display' "`"$res`""
    $t = Set-ManifestKey $t 'smbios_serial' "`"$serial`""
    $t = Set-ManifestKey $t 'smbios_uuid' "`"$uuid`""
    $t = Set-ManifestKey $t 'smbios_mlb' "`"$mlb`""
    $t = Set-ManifestKey $t 'mac' "`"$mac`""
    if ($t -notmatch '(?m)^\[env\]') {
        $t = $t.TrimEnd() + "`r`n`r`n[env]`r`nREIMS_VGPU_PRESENT_MODE = `"mailbox`"`r`nMETAL2VULKAN_SKIP_INTERLEAVE = `"1`"`r`n"
    }
    [IO.File]::WriteAllText($manifestPath, $t, (New-Object Text.UTF8Encoding($false)))
    Ok "已写入 $manifestPath"
}

# ------------------------------------------------------------------ 6. OpenCore
$what = 'Apple ID 登录'; if ($webgl) { $what += ' + WebGL' }
Say "第 6 步: 修补 OpenCore ($what)"
if (-not $wslOk) { Warn '没有 WSL, 已跳过 OpenCore 修补。Apple ID 登录与 WebGL 将不可用。安装 WSL 后重新运行本脚本即可补做。' }
elseif ($DryRun) { Say '(演练) 在 WSL 中挂载 opencore.img 并运行 patch-opencore.py' }
else {
    $ocImg = Join-Path $Root "instances\$Name\opencore.img"
    $fs = [IO.File]::OpenRead($ocImg); $mbr = New-Object byte[] 512; [void]$fs.Read($mbr, 0, 512); $fs.Close()
    $lba = [BitConverter]::ToUInt32($mbr, 446 + 8)
    $offset = [int64]$lba * 512
    $wImg = (& wsl.exe wslpath -a $ocImg).Trim()
    $wPatch = (& wsl.exe wslpath -a $patchDir).Trim()
    $webArg = ''; if ($webgl) { $webArg = "--webgl '$wPatch/webgl'" }
    $rom = ($mac -replace ':', '')
    $sh = @"
set -e
mkdir -p /mnt/wsm-oc
mount -o loop,offset=$offset '$wImg' /mnt/wsm-oc
trap 'umount /mnt/wsm-oc' EXIT
python3 '$wPatch/patch-opencore.py' /mnt/wsm-oc --serial '$serial' --mlb '$mlb' --uuid '$uuid' --rom $rom --patches '$wPatch/kernel-patches.plist' $webArg
"@
    $sh = $sh -replace "`r", ''
    $sh | & wsl.exe -u root bash -s
    if ($LASTEXITCODE -ne 0) { Fail 'OpenCore 修补失败' }
    Ok 'OpenCore 修补完成'
}

# ------------------------------------------------------------------ 完成
Write-Host ''
Ok '部署完成。'
Write-Host '启动桌面:  wsm gui start         (进入后按 Ctrl+Alt+F 全屏)'
Write-Host '关机:      wsm stop'
Write-Host "改配置:    编辑 $manifestPath  (内存, 分辨率, [env] 参数, 改完重启即可生效)"
if ($NoPath) { Write-Host "注意: 未写入 PATH, 请使用完整路径 $wsm 或先执行 `$env:WSM_HOME='$Root'" }
else { Write-Host '提示: 请重新打开 PowerShell 窗口, 让 wsm 命令生效。' }
if (-not $DryRun) { Remove-Item -LiteralPath $Work -Recurse -Force -ErrorAction SilentlyContinue }
