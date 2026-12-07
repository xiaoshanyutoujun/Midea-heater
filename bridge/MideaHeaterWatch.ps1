# 美的取暖器桥接看护
#
# 逻辑：只有「岛仔正在运行」且「取暖器插件已启用」时才启动桥接；
# 插件被禁用或岛仔退出时，桥接随之停止。看护本身只做一次文件/端口检查，
# 不联网、不开窗口、不占托盘。

$ErrorActionPreference = 'SilentlyContinue'

$Root = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$BridgeScript = Join-Path $Root 'MideaHeaterBridge.ps1'
$LogPath = Join-Path $Root 'watch.log'
$PluginRecord = Join-Path $env:APPDATA 'Daozai\local-plugins\local-renly.midea-heater.json'
$Port = 8730

function Write-Log([string]$msg) {
    try {
        $line = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ' + $msg
        Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8
        if ((Get-Item $LogPath).Length -gt 512KB) { Set-Content -LiteralPath $LogPath -Value '' -Encoding UTF8 }
    } catch { }
}

function Test-PortListening {
    return [bool](Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue)
}

function Stop-Bridge {
    $line = netstat -ano | Select-String ":$Port\s+.*LISTENING" | Select-Object -First 1
    if ($line) {
        $procId = (($line -split '\s+') | Where-Object { $_ -ne '' })[-1]
        taskkill /PID $procId /F 2>&1 | Out-Null
        Write-Log "停止桥接 pid=$procId"
    }
}

function Start-Bridge {
    # 用 ProcessStartInfo + CreateNoWindow，避免 Windows Terminal 弹出窗口
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'
    $psi.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $BridgeScript + '"'
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    [void][System.Diagnostics.Process]::Start($psi)
    Write-Log '启动桥接'
}

function Test-PluginEnabled {
    if (-not (Test-Path -LiteralPath $PluginRecord)) { return $false }
    try {
        $record = Get-Content -LiteralPath $PluginRecord -Raw -Encoding UTF8 | ConvertFrom-Json
        return ($record.enabled -eq $true)
    } catch { return $false }
}

Write-Log '看护启动'
while ($true) {
    try {
        $daozai = [bool](Get-Process daozai -ErrorAction SilentlyContinue)
        $enabled = Test-PluginEnabled
        $listening = Test-PortListening
        $shouldRun = $daozai -and $enabled

        if ($shouldRun -and -not $listening) { Start-Bridge }
        elseif (-not $shouldRun -and $listening) { Stop-Bridge }
    } catch {
        Write-Log ('循环异常: ' + $_.Exception.Message)
    }
    Start-Sleep -Seconds 5
}
