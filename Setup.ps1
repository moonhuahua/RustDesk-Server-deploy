[CmdletBinding()]
param(
    [ValidateSet('Prepare','Deploy','Check','Autostart','Validate')]
    [string]$Stage = 'Check',
    [string]$InstallRoot = 'C:\RustDesk-Server',
    [string]$Distro = 'Ubuntu-24.04',
    [string]$ServerHost = '',
    [string]$ProxyUrl = ''
)
$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSVersion.Major -le 5) { $env:PSModulePath=(Join-Path $PSHOME 'Modules')+';'+$env:PSModulePath }
$ProgressPreference = 'SilentlyContinue'
$env:WSL_UTF8 = '1'
$utf8 = New-Object Text.UTF8Encoding($false)
[Console]::OutputEncoding = $utf8
$OutputEncoding = $utf8
$taskName = 'RustDesk-WSL2-KeepAlive'
$wslExe = Join-Path $env:SystemRoot 'System32\wsl.exe'

function Write-Utf8([string]$Path,[string]$Text) {
    [IO.File]::WriteAllText($Path,$Text,(New-Object Text.UTF8Encoding($false)))
}
function Invoke-Wsl([string[]]$Arguments,[switch]$Quiet,[switch]$AllowExitCode) {
    $oldPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $result = & $script:wslExe @Arguments 2>&1
        $code = $LASTEXITCODE
    } finally { $ErrorActionPreference=$oldPreference }
    $text = ($result | ForEach-Object { [string]$_ }) -join "`n"
    $text = $text.Replace([string][char]0,'')
    if (!$Quiet -and $text) { Write-Host $text }
    if ($AllowExitCode) { return [pscustomobject]@{ ExitCode = $code; Output = $text.Trim() } }
    if ($code -ne 0) { throw "WSL 命令失败，退出码 $code。`n$text" }
    if ($Quiet) { return $text.Trim() }
}
function Test-PublicServerHost([string]$HostName) {
    if ($HostName -notmatch '^(?=.{1,253}$)[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?$' -or $HostName.Contains('..')) {
        throw '公网地址格式无效，请只填写公网 IPv4 或完整域名，不要加 http://、空格或端口。'
    }
    if ($HostName -match '^[0-9.]+$') {
        $ip = $null
        if (![Net.IPAddress]::TryParse($HostName, [ref]$ip) -or $ip.AddressFamily -ne [Net.Sockets.AddressFamily]::InterNetwork) {
            throw 'IPv4 地址格式无效，请核对后重新输入。'
        }
        $b = $ip.GetAddressBytes()
        $isNonPublic = (
            $b[0] -eq 0 -or
            $b[0] -eq 10 -or
            $b[0] -eq 127 -or
            ($b[0] -eq 100 -and $b[1] -ge 64 -and $b[1] -le 127) -or
            ($b[0] -eq 169 -and $b[1] -eq 254) -or
            ($b[0] -eq 172 -and $b[1] -ge 16 -and $b[1] -le 31) -or
            ($b[0] -eq 192 -and $b[1] -eq 0 -and $b[2] -eq 0) -or
            ($b[0] -eq 192 -and $b[1] -eq 0 -and $b[2] -eq 2) -or
            ($b[0] -eq 192 -and $b[1] -eq 168) -or
            ($b[0] -eq 198 -and ($b[1] -eq 18 -or $b[1] -eq 19)) -or
            ($b[0] -eq 198 -and $b[1] -eq 51 -and $b[2] -eq 100) -or
            ($b[0] -eq 203 -and $b[1] -eq 0 -and $b[2] -eq 113) -or
            $b[0] -ge 224
        )
        if ($isNonPublic) {
            throw '不能填写私网、保留或运营商内网（CGNAT 100.64.x.x）地址，请填写路由器 WAN 口的真公网 IPv4 或已解析的域名。'
        }
        return
    }
    $labels = $HostName.Split('.')
    if ($labels.Count -lt 2) {
        throw '请填写完整域名（例如 rd.example.com），不能填写单段主机名。'
    }
    foreach ($label in $labels) {
        if ($label -notmatch '^[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?$') {
            throw '域名格式无效，请检查是否包含非法字符或连续横杠。'
        }
    }
    if ($labels[$labels.Count - 1] -match '^[0-9]+$') {
        throw '域名顶级后缀不能全为数字，请核对后重新输入。'
    }
}
function Test-ProxyUrl([string]$Url) {
    if (!$Url) { return }
    if ($Url -notmatch '^https?://([A-Za-z0-9.-]+):([0-9]{1,5})/?$') {
        throw '代理格式应为 http://主机:端口（例如 http://127.0.0.1:7897），不包含账号密码。'
    }
    $portNum = [int]$Matches[2]
    if ($portNum -lt 1 -or $portNum -gt 65535) {
        throw '代理端口号必须在 1 到 65535 之间。'
    }
}
function Get-Distros {
    $registry = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss'
    if (Test-Path -LiteralPath $registry) {
        Get-ChildItem -LiteralPath $registry | ForEach-Object {
            (Get-ItemProperty -LiteralPath $_.PSPath).DistributionName
        }
    }
}
function Assert-Package {
    $manifestPath = Join-Path $PSScriptRoot 'manifest.json'
    if (!(Test-Path -LiteralPath $manifestPath)) { throw '缺少 manifest.json，请完整解压 ZIP 后重试。' }
    $manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($entry in $manifest.files) {
        if ($entry.path -match '(^[\\/]|\.\.|:)') { throw '清单含非法相对路径。' }
        $path = Join-Path $PSScriptRoot $entry.path
        if (!(Test-Path -LiteralPath $path -PathType Leaf)) { throw ('部署包缺少文件：'+$entry.path) }
        if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $entry.sha256) { throw ('文件校验不符：'+$entry.path) }
    }
}
function Get-IniValue([string]$Text,[string]$Section,[string]$Key) {
    $active = $false
    foreach ($line in ($Text -split '\r?\n')) {
        if ($line -match '^\s*\[([^\]]+)\]\s*(?:[#;].*)?$') { $active = $Matches[1] -ieq $Section; continue }
        if ($active -and $line -match ('^\s*'+[regex]::Escape($Key)+'\s*=\s*([^#;]*)')) { return $Matches[1].Trim() }
    }
    return ''
}
function Set-IniValue([string]$Text,[string]$Section,[string]$Key,[string]$Value) {
    $newline = if ($Text.Contains("`r`n")) { "`r`n" } else { "`n" }
    if (!$Text) { $newline = "`r`n" }
    $lines = New-Object 'Collections.Generic.List[string]'
    foreach ($line in ($Text -split '\r?\n')) { $lines.Add($line) }
    $sectionStart = -1; $sectionEnd = $lines.Count; $sectionCount = 0
    for ($index=0;$index -lt $lines.Count;$index++) {
        if ($lines[$index] -match '^\s*\[([^\]]+)\]\s*(?:[#;].*)?$') {
            if ($Matches[1] -ieq $Section) { $sectionStart=$index; $sectionCount++ }
            elseif ($sectionStart -ge 0 -and $sectionEnd -eq $lines.Count) { $sectionEnd=$index }
        }
    }
    if ($sectionCount -gt 1) { throw ('配置存在重复段落：'+$Section+'，请先人工核对。') }
    if ($sectionStart -lt 0) { $lines.Add('['+$Section+']'); $lines.Add($Key+'='+$Value) }
    else {
        $found = @()
        for ($index=$sectionStart+1;$index -lt $sectionEnd;$index++) {
            if ($lines[$index] -match ('^\s*'+[regex]::Escape($Key)+'\s*=')) { $found += $index }
        }
        if ($found.Count -gt 1) { throw ('配置存在重复字段：'+$Key) }
        if ($found.Count -eq 1) {
            $oldLine = $lines[$found[0]]
            $comment = if ($oldLine -match '([#;].*)$') { ' '+$Matches[1] } else { '' }
            $lines[$found[0]] = $Key+'='+$Value+$comment
        } else { $lines.Insert($sectionEnd,$Key+'='+$Value) }
    }
    return (($lines -join $newline).TrimEnd()+$newline)
}
function Copy-Runtime {
    New-Item -ItemType Directory -Path $InstallRoot -Force | Out-Null
    $owner = Join-Path $InstallRoot 'deployment-owner.txt'
    $fullInstall = [IO.Path]::GetFullPath($InstallRoot).TrimEnd('\','/')
    $fullScript = [IO.Path]::GetFullPath($PSScriptRoot).TrimEnd('\','/')
    if (!(Test-Path -LiteralPath $owner) -and $fullInstall -ine $fullScript -and (Get-ChildItem -LiteralPath $InstallRoot -Force | Measure-Object).Count -gt 0) {
        throw ('安装目录不是本教程创建的空目录，停止覆盖：'+$InstallRoot)
    }
    if (!(Test-Path -LiteralPath $owner)) { Write-Utf8 $owner 'RustDesk WSL2 tutorial package v1' }
    $backupDir = Join-Path $InstallRoot 'backups'
    New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
    $files = @((Get-Content -LiteralPath (Join-Path $PSScriptRoot 'manifest.json') -Raw -Encoding UTF8 | ConvertFrom-Json).files.path) + @('manifest.json')
    $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    foreach ($name in $files) {
        $from = Join-Path $PSScriptRoot $name; $to = Join-Path $InstallRoot $name
        if ([IO.Path]::GetFullPath($from).TrimEnd('\','/') -ieq [IO.Path]::GetFullPath($to).TrimEnd('\','/')) { continue }
        New-Item -ItemType Directory -Path (Split-Path -Path $to -Parent) -Force | Out-Null
        if (Test-Path -LiteralPath $to) {
            if ((Get-FileHash -LiteralPath $from).Hash -eq (Get-FileHash -LiteralPath $to).Hash) { continue }
            $safeName = ($name -replace '[\\/]', '_')
            Copy-Item -LiteralPath $to -Destination (Join-Path $backupDir ('runtime_'+$stamp+'_'+$safeName)) -Force
        }
        Copy-Item -LiteralPath $from -Destination $to -Force
    }
    $distroFile = Join-Path $InstallRoot 'distro.txt'
    if ((Test-Path -LiteralPath $distroFile) -and [IO.File]::ReadAllText($distroFile).Trim() -ne $Distro) {
        throw '安装目录已关联另一个发行版，不自动切换。请核对安装目录和 Distro 参数。'
    }
    Write-Utf8 $distroFile $Distro
}
function Install-Autostart {
    if (@(Get-Distros) -notcontains $Distro) { throw ('未找到发行版：'+$Distro) }
    $helper = Join-Path $InstallRoot 'WslKeepAlive.exe'
    if (!(Test-Path -LiteralPath $helper)) { throw '缺少无窗口保活程序，请先完成部署。' }
    $existing = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    $user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    if ($existing) {
        if ($existing.Actions.Count -ne 1 -or $existing.Actions[0].Execute -ine $helper) {
            throw '同名启动任务指向其他安装位置。本脚本保留原任务，请先核对，勿重复部署。'
        }
        $xmlPath = Join-Path $InstallRoot ('backups\task_'+(Get-Date -Format 'yyyyMMdd_HHmmss')+'.xml')
        [IO.File]::WriteAllText($xmlPath,(Export-ScheduledTask -TaskName $taskName),[Text.Encoding]::Unicode)
        Enable-ScheduledTask -TaskName $taskName | Out-Null
    } else {
        $action = New-ScheduledTaskAction -Execute $helper -WorkingDirectory $InstallRoot
        $trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
        $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
        $settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) -Hidden
        Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description 'Keep the current user Ubuntu distribution running after Windows sign-in; no console window.' | Out-Null
    }
    Start-ScheduledTask -TaskName $taskName
    Write-Host ('登录后无窗口自启已启用：'+$taskName)
}
function Get-WslNetworkingMode([string]$TargetDistro) {
    $res = Invoke-Wsl -Arguments @('-d',$TargetDistro,'-u','root','--exec','wslinfo','--networking-mode','-n') -Quiet -AllowExitCode
    if ($res.ExitCode -ne 0 -or !$res.Output) {
        $res = Invoke-Wsl -Arguments @('-d',$TargetDistro,'-u','root','--exec','wslinfo','--networking-mode') -Quiet -AllowExitCode
    }
    $lines = @($res.Output -split '\r?\n' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $modeLine = if ($lines.Count -gt 0) { $lines[$lines.Count - 1] } else { '' }
    return [pscustomobject]@{
        Mode   = $modeLine
        Raw    = $res.Output
        Code   = $res.ExitCode
    }
}
function Assert-WslMirrored([string]$TargetDistro,[switch]$AllowShutdownRetry) {
    $info = Get-WslNetworkingMode $TargetDistro
    if ($info.Mode -eq 'mirrored') { return $info }
    if ($AllowShutdownRetry -and $info.Raw -notmatch '不支持镜像网络模式|does not have the required features') {
        Write-Host '检测到 WSL 尚未应用镜像网络配置，正在执行 wsl --shutdown 重新加载 .wslconfig...' -ForegroundColor Yellow
        Invoke-Wsl -Arguments @('--shutdown') -Quiet -AllowExitCode | Out-Null
        Start-Sleep -Seconds 2
        $info = Get-WslNetworkingMode $TargetDistro
        if ($info.Mode -eq 'mirrored') { return $info }
    }
    $detail = if ($info.Raw) { "`nWSL 实际输出：`n" + $info.Raw } else { '' }
    throw ('镜像网络未生效（当前为 '+$(if($info.Mode){$info.Mode}else{'未知'})+'）。若刚修改配置，请保存工作并重启 Windows；若提示 Windows 版本没有所需功能，请先通过 Windows 更新将 Win11 升级至 22621.2359（2023-10 累积更新）或更高版本后再运行。' + $detail)
}
function Test-PortListMatch($ActualPorts,[string[]]$ExpectedPorts) {
    $actual = @($ActualPorts | ForEach-Object { [string]$_ -split '[, ]+' } | ForEach-Object { $_.Trim() } | Where-Object { $_ } | Sort-Object -Unique)
    $expected = @($ExpectedPorts | ForEach-Object { $_.Trim() } | Where-Object { $_ } | Sort-Object -Unique)
    return (($actual -join ',') -eq ($expected -join ','))
}
function Open-Ports {
    $creator = '{40E0AC32-46A5-438A-A0B2-2B479E8F2E90}'
    foreach ($spec in @(@{Name='RustDesk-Server-WSL2-TCP';Protocol='TCP';Ports=@('21115','21116','21117')},@{Name='RustDesk-Server-WSL2-UDP';Protocol='UDP';Ports=@('21116')})) {
        $win = @(Get-NetFirewallRule -Name $spec.Name -ErrorAction SilentlyContinue)
        if ($win.Count -eq 0) { $win = @(Get-NetFirewallRule -DisplayName $spec.Name -ErrorAction SilentlyContinue) }
        if ($win.Count -gt 0) {
            foreach ($r in $win) {
                $filter = $r | Get-NetFirewallPortFilter
                $winActionOk = ([string]$r.Action -eq 'Allow' -or [int]$r.Action -eq 2)
                $winDirOk = ([string]$r.Direction -eq 'Inbound' -or [int]$r.Direction -eq 1)
                if (!$winActionOk -or !$winDirOk -or [string]$filter.Protocol -ine $spec.Protocol -or !(Test-PortListMatch $filter.LocalPort $spec.Ports)) {
                    throw ('已有同名防火墙规则参数不同，未覆盖：'+$spec.Name)
                }
                if ([string]$r.Enabled -ne 'True' -and [int]$r.Enabled -ne 1) {
                    Enable-NetFirewallRule -InputObject $r -ErrorAction SilentlyContinue | Out-Null
                }
            }
        } else {
            New-NetFirewallRule -Name $spec.Name -DisplayName $spec.Name -Group 'RustDesk Server WSL2' -Direction Inbound -Action Allow -Protocol $spec.Protocol -LocalPort $spec.Ports -Profile Any | Out-Null
        }
        $hyperCmd = Get-Command Get-NetFirewallHyperVRule -ErrorAction SilentlyContinue
        if ($hyperCmd) {
            $hyper = @(Get-NetFirewallHyperVRule -Name $spec.Name -ErrorAction SilentlyContinue)
            if ($hyper.Count -eq 0) { $hyper = @(Get-NetFirewallHyperVRule | Where-Object { $_.Name -ieq $spec.Name -or $_.DisplayName -ieq $spec.Name }) }
            if ($hyper.Count -gt 0) {
                foreach ($h in $hyper) {
                    $hvActionOk = ([string]$h.Action -eq 'Allow' -or [int]$h.Action -eq 2)
                    $hvDirOk = ([string]$h.Direction -eq 'Inbound' -or [int]$h.Direction -eq 1)
                    $vmId = [string]$h.VMCreatorId
                    $hvCreatorOk = ($vmId -ieq $creator -or $vmId -ieq 'Any' -or [string]::IsNullOrWhiteSpace($vmId) -or $vmId -eq '{00000000-0000-0000-0000-000000000000}')
                    if (!$hvActionOk -or !$hvDirOk -or [string]$h.Protocol -ine $spec.Protocol -or !$hvCreatorOk -or !(Test-PortListMatch $h.LocalPorts $spec.Ports)) {
                        try {
                            Set-NetFirewallHyperVRule -Name $h.Name -Direction Inbound -VMCreatorId $creator -Protocol $spec.Protocol -LocalPorts $spec.Ports -Action Allow -Enabled True -ErrorAction Stop | Out-Null
                        } catch {
                            throw ('已有 Hyper-V 规则不同且无法自动更新，未覆盖：'+$spec.Name+'（当前 VMCreatorId='+$vmId+'，端口='+($h.LocalPorts -join ',')+'）')
                        }
                    } elseif ([string]$h.Enabled -ne 'True' -and [int]$h.Enabled -ne 1) {
                        try { Set-NetFirewallHyperVRule -Name $h.Name -Enabled True -ErrorAction Stop | Out-Null } catch { throw ('已有 Hyper-V 规则被禁用且无法自动启用，请核对：'+$spec.Name) }
                    }
                }
            } else {
                New-NetFirewallHyperVRule -Name $spec.Name -DisplayName $spec.Name -Direction Inbound -VMCreatorId $creator -Protocol $spec.Protocol -LocalPorts $spec.Ports -Action Allow | Out-Null
            }
        }
    }
}

try {
    if ($Distro -notmatch '^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$') { throw '发行版名称无效。' }
    if ($InstallRoot.Contains('"')) { throw '安装目录含非法字符。' }
    Assert-Package
    if ($Stage -eq 'Validate') { Write-Host '部署包所有文件 SHA256 校验通过；未更改本机。'; exit 0 }
    $principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    if (!$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        Write-Host '请右键相应 CMD 文件，选择“以管理员身份运行”。'
        exit 1
    }
    $osBuild = [Environment]::OSVersion.Version.Build
    $ubr = try { [int](Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue).UBR } catch { 0 }
    if ($osBuild -lt 22621 -or ![Environment]::Is64BitProcess -or $env:PROCESSOR_ARCHITECTURE -ne 'AMD64') {
        throw '本教程支持 Windows 11 22H2 及以上的 x64 电脑，请使用 64 位 PowerShell。'
    }
    if ($osBuild -eq 22621 -and $ubr -gt 0 -and $ubr -lt 2359) {
        throw ('当前 Windows 11 22H2 版本为 22621.'+$ubr+'，缺少 WSL2 镜像网络（mirrored）与 Hyper-V 防火墙支持。请先打开“设置 -> Windows 更新”安装最新累积更新（需升至 22621.2359 或 23H2/24H2 及以上），重启电脑后再运行 01。')
    }
    if ($Stage -eq 'Prepare') {
        Copy-Runtime
        $rebootNeeded = $false
        foreach ($featureName in 'VirtualMachinePlatform','Microsoft-Windows-Subsystem-Linux') {
            $feature = Get-WindowsOptionalFeature -Online -FeatureName $featureName
            if ([string]$feature.State -ne 'Enabled') {
                $enabled = Enable-WindowsOptionalFeature -Online -FeatureName $featureName -All -NoRestart
                $rebootNeeded = $true
            }
        }
        $wslVersionText = try { Invoke-Wsl -Arguments @('--version') -Quiet } catch { '' }
        $firstWslLine = if ($wslVersionText) { ($wslVersionText -split '\r?\n' | Where-Object { $_.Trim() } | Select-Object -First 1) } else { '' }
        $versionFound = if ($firstWslLine) { [regex]::Match([string]$firstWslLine,'\d+\.\d+\.\d+(?:\.\d+)?') } else { $null }
        if (!$versionFound -or !$versionFound.Success -or [version]$versionFound.Value -lt [version]'3.0.5') {
            if (@(Get-Distros).Count -gt 0) {
                $running = try { Invoke-Wsl -Arguments @('--list','--running','--quiet') -Quiet } catch { '' }
                $vmRunning = Get-Process -Name vmmemWSL -ErrorAction SilentlyContinue
                if (([string]$running).Trim() -or $vmRunning) { throw '需要更新 WSL，但已有发行版运行。请保存工作，手动执行 wsl --shutdown 后重跑 01；脚本不自动中断已有 WSL。' }
            }
            $cache = Join-Path $InstallRoot 'cache'; New-Item -ItemType Directory -Path $cache -Force | Out-Null
            $msi = Join-Path $cache 'wsl.3.0.5.0.x64.msi'
            if (!(Test-Path -LiteralPath $msi)) {
                $msiPart = $msi + '.downloading'
                if (Test-Path -LiteralPath $msiPart) { Remove-Item -LiteralPath $msiPart -Force }
                Write-Host '正在下载微软正式版 WSL 3.0.5（约 368 MB），请等待。'
                [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
                try {
                    Invoke-WebRequest -UseBasicParsing -Uri 'https://github.com/microsoft/WSL/releases/download/3.0.5/wsl.3.0.5.0.x64.msi' -OutFile $msiPart
                    Move-Item -LiteralPath $msiPart -Destination $msi -Force
                } catch {
                    if (Test-Path -LiteralPath $msiPart) { Remove-Item -LiteralPath $msiPart -Force -ErrorAction SilentlyContinue }
                    throw
                }
            }
            if ((Get-FileHash -LiteralPath $msi -Algorithm SHA256).Hash -ne '2313EFC5873E3F8552F42E77F950FABD913C0289078FA89D2100F3421A525EAA') { throw 'WSL 安装包 SHA256 不符，请保留文件核查，不继续安装。' }
            $signature = Get-AuthenticodeSignature -LiteralPath $msi
            if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch 'Microsoft Corporation') { throw 'WSL 安装包微软数字签名校验失败。' }
            $msiArgs = @('/i',('"'+$msi+'"'),'/qn','/norestart','/L*v',('"'+(Join-Path $cache 'wsl-install.log')+'"'))
            $installer = Start-Process -FilePath 'msiexec.exe' -ArgumentList $msiArgs -WindowStyle Hidden -PassThru -Wait
            if ($installer.ExitCode -notin 0,3010) { throw ('WSL 安装失败：'+$installer.ExitCode) }
            if ($installer.ExitCode -eq 3010) { $rebootNeeded=$true }
        }
        $wslConfig = Join-Path $env:USERPROFILE '.wslconfig'
        $text = if (Test-Path -LiteralPath $wslConfig) { [IO.File]::ReadAllText($wslConfig) } else { '' }
        $newText = $text
        foreach ($setting in @(@('wsl2','networkingMode','mirrored'),@('wsl2','dnsTunneling','true'),@('wsl2','firewall','true'),@('experimental','hostAddressLoopback','true'))) { $newText=Set-IniValue $newText $setting[0] $setting[1] $setting[2] }
        $ignored = Get-IniValue $newText 'experimental' 'ignoredPorts'
        if ($ignored -and $ignored -notmatch '^[0-9, ]+$') { throw '现有 ignoredPorts 无法安全合并，请人工核对。' }
        $ports = @($ignored.Split(',') | ForEach-Object {$_.Trim()} | Where-Object {$_})
        if ($ports -notcontains '21118') { $ports += '21118' }
        $newText=Set-IniValue $newText 'experimental' 'ignoredPorts' ($ports -join ',')
        if ($newText -ne $text) {
            $configEncoding=New-Object Text.UTF8Encoding($false)
            if (Test-Path -LiteralPath $wslConfig) {
                Copy-Item -LiteralPath $wslConfig -Destination (Join-Path $InstallRoot ('backups\wslconfig_'+(Get-Date -Format 'yyyyMMdd_HHmmss')+'.bak'))
                $configBytes=[IO.File]::ReadAllBytes($wslConfig)
                if ($configBytes.Length -ge 3 -and $configBytes[0] -eq 239 -and $configBytes[1] -eq 187 -and $configBytes[2] -eq 191) { $configEncoding=New-Object Text.UTF8Encoding($true) }
                elseif ($configBytes.Length -ge 2 -and $configBytes[0] -eq 255 -and $configBytes[1] -eq 254) { $configEncoding=[Text.Encoding]::Unicode }
                elseif ($configBytes.Length -ge 2 -and $configBytes[0] -eq 254 -and $configBytes[1] -eq 255) { $configEncoding=[Text.Encoding]::BigEndianUnicode }
            }
            [IO.File]::WriteAllText($wslConfig,$newText,$configEncoding)
            $rebootNeeded=$true
        }
        if ($rebootNeeded) { Write-Host '准备完成。请保存工作并手动重启 Windows，然后再运行一次 01。'; exit 3010 }
        if (@(Get-Distros) -notcontains $Distro) {
            Invoke-Wsl -Arguments @('--set-default-version','2')
            Invoke-Wsl -Arguments @('--install','-d',$Distro,'--no-launch')
        }
        Write-Host ('WSL 准备完成。请运行 wsl -d '+$Distro+'，首次按提示建立 Linux 用户，然后运行 02。')
        exit 0
    }
    if (!(Test-Path -LiteralPath (Join-Path $InstallRoot 'deployment-owner.txt'))) { throw ('请先运行 01。未找到教程安装目录：'+$InstallRoot) }
    if (@(Get-Distros) -notcontains $Distro) { throw ('请先运行 01 并初始化 '+$Distro) }
    if ($Stage -eq 'Autostart') { Install-Autostart; exit 0 }
    if ($Stage -eq 'Check') {
        Write-Host '=== WSL 网络（应为 mirrored） ==='
        $checkedInfo=Get-WslNetworkingMode $Distro
        Write-Host $checkedInfo.Mode
        if ($checkedInfo.Mode -ne 'mirrored') {
            $detail = if ($checkedInfo.Raw) { "`n" + $checkedInfo.Raw } else { '' }
            throw ('镜像网络未就绪。' + $detail)
        }
        Write-Host '=== 容器状态（hbbs/hbbr 应均为 Up） ==='
        Invoke-Wsl -Arguments @('-d',$Distro,'-u','root','--exec','docker','compose','--project-directory','/opt/docker/rustdesk-server','ps')
        Write-Host '=== 登录自启任务（应为 Running） ==='
        $checkedTask=Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
        if (!$checkedTask) { throw ('未找到自启任务：'+$taskName+'，请先运行 04。') }
        $checkedTask | Select-Object TaskName,State | Format-Table -AutoSize
        if ([string]$checkedTask.State -ne 'Running') { throw '保活任务没有运行，请先运行 04。' }
        $runningStates=Invoke-Wsl -Arguments @('-d',$Distro,'-u','root','--exec','docker','inspect','rustdesk-hbbs','rustdesk-hbbr','--format','{{.State.Running}}') -Quiet
        if (@($runningStates -split '\r?\n' | Where-Object {$_ -eq 'true'}).Count -ne 2) { throw '两个容器未同时运行，请检查容器日志。' }
        Write-Host '=== 防火墙规则（应均为 True） ==='
        foreach ($ruleName in 'RustDesk-Server-WSL2-TCP','RustDesk-Server-WSL2-UDP') {
            $winRules = @(Get-NetFirewallRule -Name $ruleName -ErrorAction SilentlyContinue)
            if ($winRules.Count -eq 0) { $winRules = @(Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue) }
            $hvRules = @(Get-NetFirewallHyperVRule -Name $ruleName -ErrorAction SilentlyContinue)
            if ($hvRules.Count -eq 0) { $hvRules = @(Get-NetFirewallHyperVRule -ErrorAction SilentlyContinue | Where-Object { $_.Name -ieq $ruleName -or $_.DisplayName -ieq $ruleName }) }
            $winOk = ($winRules.Count -gt 0 -and @($winRules | Where-Object { ([string]$_.Enabled -eq 'True' -or [int]$_.Enabled -eq 1) -and ([string]$_.Action -eq 'Allow' -or [int]$_.Action -eq 2) }).Count -gt 0)
            $hvOk = ($hvRules.Count -gt 0 -and @($hvRules | Where-Object { ([string]$_.Enabled -eq 'True' -or [int]$_.Enabled -eq 1) -and ([string]$_.Action -eq 'Allow' -or [int]$_.Action -eq 2) }).Count -gt 0)
            Write-Host ($ruleName+': Windows='+$winOk+', HyperV='+$hvOk)
            if (!$winOk -or !$hvOk) { throw ('防火墙规则缺失或被禁用：'+$ruleName+'，请核对或重跑 02。') }
        }
        Write-Host '=== 本机 TCP 检查 ==='
        foreach ($port in 21115,21116,21117) { $tcp=New-Object Net.Sockets.TcpClient; try { $pending=$tcp.ConnectAsync('127.0.0.1',$port); $connected=$pending.Wait(3000) -and $tcp.Connected; Write-Host ($port.ToString()+': '+$connected); if(!$connected){throw ('TCP '+$port+' 未就绪。')} } finally {$tcp.Dispose()} }
        Write-Host '=== WSL UDP 21116 监听检查 ==='
        $udpOk = Invoke-Wsl -Arguments @('-d',$Distro,'-u','root','--exec','python3','-c',"from pathlib import Path; found=any(line.split()[1].endswith(':527C') for p in ('/proc/net/udp','/proc/net/udp6') if Path(p).exists() for line in Path(p).read_text().splitlines()[1:]); print('True' if found else 'False')") -Quiet
        Write-Host ('UDP 21116: '+$udpOk)
        if ($udpOk -ne 'True') { throw 'UDP 21116 未处于监听状态，请检查 hbbs 容器日志。' }
        $cfgFile = Join-Path $InstallRoot 'setup-config.json'
        if (Test-Path -LiteralPath $cfgFile) {
            $savedCfg = Get-Content -LiteralPath $cfgFile -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($savedCfg.server_host) { Write-Host ('当前配置的公网地址：'+$savedCfg.server_host) }
        }
        $lanIps = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' -and $_.InterfaceAlias -notmatch 'vEthernet|WSL|Loopback' } | Select-Object -ExpandProperty IPAddress)
        if ($lanIps.Count -gt 0) { Write-Host ('本机参考 LAN IPv4（供核对路由器端口转发）：'+($lanIps -join ', ')) }
        Write-Host '本机检查不能代替手机流量等真正的外网远控测试。'
        exit 0
    }
    Copy-Runtime
    Assert-WslMirrored -TargetDistro $Distro -AllowShutdownRetry | Out-Null
    if (!$ServerHost) { $ServerHost=(Read-Host '请输入该服务器路由器的 WAN 公网 IPv4 或已解析好的域名（不要端口）').Trim() }
    Test-PublicServerHost $ServerHost
    if (!$ProxyUrl) { $ProxyUrl=(Read-Host '下载安装 Docker 如需 HTTP 代理，填如 http://127.0.0.1:7897；不需要直接回车').Trim() }
    Test-ProxyUrl $ProxyUrl
    $runtimeManifest=Get-Content -LiteralPath (Join-Path $InstallRoot 'payload\image-provenance.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $archive=Join-Path $InstallRoot 'payload\rustdesk-server-1.1.16-linux-amd64.tar'
    if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $runtimeManifest.archive_sha256) { throw '运行目录中的镜像归档校验不符。' }
    $config=[ordered]@{server_host=$ServerHost;proxy=$ProxyUrl;archive_sha256=$runtimeManifest.archive_sha256}
    $configPath=Join-Path $InstallRoot 'setup-config.json'
    if (Test-Path -LiteralPath $configPath) { Copy-Item -LiteralPath $configPath -Destination (Join-Path $InstallRoot ('backups\setup_'+(Get-Date -Format 'yyyyMMdd_HHmmss')+'.json')) }
    Write-Utf8 $configPath ($config | ConvertTo-Json)
    $linuxScript=Invoke-Wsl -Arguments @('-d',$Distro,'-u','root','--exec','wslpath','-a','-u',(Join-Path $InstallRoot 'linux-install.sh')) -Quiet
    $linuxRes=Invoke-Wsl -Arguments @('-d',$Distro,'-u','root','--exec','bash',$linuxScript) -AllowExitCode
    if ($linuxRes.ExitCode -eq 42) {
        Write-Host '已在 Ubuntu 中启用 systemd。请先保存其他 WSL 窗口工作，在 PowerShell 执行 wsl --shutdown，然后重新以管理员身份运行 02_部署服务器.cmd。' -ForegroundColor Yellow
        exit 42
    }
    if ($linuxRes.ExitCode -ne 0) { throw ('Linux 部署阶段失败，退出码 '+$linuxRes.ExitCode+'。') }
    Open-Ports
    Install-Autostart
    $publicKey=Invoke-Wsl -Arguments @('-d',$Distro,'-u','root','--exec','cat','/opt/docker/rustdesk-server/data/id_ed25519.pub') -Quiet
    if ([Convert]::FromBase64String($publicKey).Length -ne 32) { throw '服务器公钥读取失败。' }
    $client=[ordered]@{host=($ServerHost+':21116');relay=($ServerHost+':21117');api='';key=$publicKey}
    $base64=[Convert]::ToBase64String($utf8.GetBytes(($client | ConvertTo-Json -Compress))).Replace('+','-').Replace('/','_').TrimEnd('=')
    $chars=$base64.ToCharArray(); [array]::Reverse($chars)
    Write-Utf8 (Join-Path $InstallRoot 'client-config.txt') (-join $chars)
    Write-Utf8 (Join-Path $InstallRoot 'server-public-key.txt') $publicKey
    Write-Host "`n服务器已启动，登录自启与无窗口保活已配置。"
    Write-Host ('ID 服务器：'+$client.host); Write-Host ('中继服务器：'+$client.relay); Write-Host ('Key：'+$publicKey)
    Write-Host ('客户端导入文件：'+(Join-Path $InstallRoot 'client-config.txt'))
    Write-Host '请在路由器映射 TCP 21115/21116/21117 和 UDP 21116 到本机固定 LAN IPv4，再按教程验证。'
    Write-Host '本脚本没有替你设远控密码、自动登录 Windows 或更改睡眠策略。'
} catch {
    Write-Host ('失败：'+$_.Exception.Message) -ForegroundColor Red
    Write-Host '已保留现有文件；不要反复卸载 WSL 或删除 data。根据报错处理后再运行。'
    exit 1
}
