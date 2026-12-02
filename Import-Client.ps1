[CmdletBinding()]
param(
    [string]$ConfigPath='',
    [string]$RustDeskExe=''
)
$ErrorActionPreference='Stop'
if($PSVersionTable.PSVersion.Major -le 5) { $env:PSModulePath=(Join-Path $PSHOME 'Modules')+';'+$env:PSModulePath }
$utf8 = New-Object Text.UTF8Encoding($false)
[Console]::OutputEncoding = $utf8
$OutputEncoding = $utf8
try {
    $principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    if (!$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        Write-Host '请右键 05_导入客户端.cmd，选择“以管理员身份运行”。'
        exit 1
    }
    if (!$ConfigPath) {
        $localCfg = Join-Path $PSScriptRoot 'client-config.txt'
        $serverCfg = 'C:\RustDesk-Server\client-config.txt'
        if (Test-Path -LiteralPath $localCfg) { $ConfigPath = $localCfg }
        elseif (Test-Path -LiteralPath $serverCfg) {
            $ConfigPath = $serverCfg
            Write-Host ('当前目录未放 client-config.txt，已自动使用服务器生成的配置：'+$serverCfg)
        } else { $ConfigPath = $localCfg }
    }
    if (!(Test-Path -LiteralPath $ConfigPath)) { throw '未找到 client-config.txt。请从新服务器 C:\RustDesk-Server 复制该文件到本目录，不要复制私钥。' }
    $value=(Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8).Trim()
    $characters=$value.ToCharArray(); [array]::Reverse($characters)
    $encoded=(-join $characters).Replace('-','+').Replace('_','/')
    while($encoded.Length % 4) { $encoded+='=' }
    $config=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($encoded)) | ConvertFrom-Json
    if (!$config.host -or !$config.relay -or [Convert]::FromBase64String($config.key).Length -ne 32) { throw '客户端配置内容无效。' }
    $candidates = New-Object 'Collections.Generic.List[string]'
    if ($RustDeskExe) { $candidates.Add($RustDeskExe) }
    $svcReg = 'HKLM:\SYSTEM\CurrentControlSet\Services\RustDesk'
    if (Test-Path -LiteralPath $svcReg) {
        $img = [string](Get-ItemProperty -LiteralPath $svcReg -ErrorAction SilentlyContinue).ImagePath
        if ($img -match '^\s*"([^"]+)"') { $candidates.Add($Matches[1]) }
        elseif ($img -match '^\s*([^\s]+)') { $candidates.Add($Matches[1]) }
    }
    $candidates.Add((Join-Path $env:ProgramFiles 'RustDesk\RustDesk.exe'))
    if (${env:ProgramFiles(x86)}) { $candidates.Add((Join-Path ${env:ProgramFiles(x86)} 'RustDesk\RustDesk.exe')) }
    $candidates.Add((Join-Path $env:LOCALAPPDATA 'RustDesk\RustDesk.exe'))
    $exe = $candidates | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Leaf) } | Select-Object -First 1
    if (!$exe) { throw '未找到已安装的 RustDesk 客户端，请先安装官方客户端，或通过 -RustDeskExe 指定程序路径后重试。' }
    $backup=Join-Path $env:LOCALAPPDATA ('RustDesk-ConfigBackups\'+(Get-Date -Format 'yyyyMMdd_HHmmss'))
    New-Item -ItemType Directory -Path $backup -Force | Out-Null
    $paths=@((Join-Path $env:APPDATA 'RustDesk\config\RustDesk2.toml'),(Join-Path $env:SystemRoot 'ServiceProfiles\LocalService\AppData\Roaming\RustDesk\config\RustDesk2.toml'))
    for($index=0;$index -lt $paths.Count;$index++) { if(Test-Path -LiteralPath $paths[$index]) { Copy-Item -LiteralPath $paths[$index] -Destination (Join-Path $backup ('RustDesk2_'+$index+'.toml')) } }
    $process=Start-Process -FilePath $exe -ArgumentList @('--config',$value) -WindowStyle Hidden -Wait -PassThru
    if($process.ExitCode -ne 0) { throw ('客户端配置导入失败：'+$process.ExitCode) }
    Write-Host ('已导入 ID 服务器 '+$config.host+' 和中继 '+$config.relay)
    Write-Host '请回到客户端确认绿色“就绪”（若未立即生效，请完全退出右下角托盘里的 RustDesk 后重新打开），再输入目标电脑 ID 连接。此步骤不设置访问密码。'
} catch { Write-Host ('失败：'+$_.Exception.Message) -ForegroundColor Red; exit 1 }
