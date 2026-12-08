# 美的取暖器本机桥接
#
# 只监听 127.0.0.1，给岛仔插件提供：
#   GET  /state      读取登录状态与取暖器状态
#   POST /control    下发 电源 / 模式 / 温度 / 摇头
#   POST /login      用美的账号密码登录，换取 token/key（仅存本机）
#   POST /logout     清除本机 token/key
#
# 账号密码只在登录时使用，不落盘；token/key 存在同目录 config.json。
# 局域网协议：M-Smart V3，TCP 6444。

param(
    [int]$Port = 8730,
    [switch]$LoginOnce
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$Root = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$ConfigPath = Join-Path $Root 'config.json'
$LogPath = Join-Path $Root 'bridge.log'
$StatusPath = Join-Path $Root 'login-status.json'

# ----------------------------------------------------------------- 工具函数
function Write-Log([string]$msg) {
    try {
        $line = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ' + $msg
        Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8
    } catch { }
}

function Get-Hex([byte[]]$bytes) {
    -join ($bytes | ForEach-Object { $_.ToString('x2') })
}

function Get-Bytes([string]$hex) {
    if ([string]::IsNullOrWhiteSpace($hex)) { return [byte[]]@() }
    $clean = ($hex -replace '[^0-9a-fA-F]', '')
    $out = New-Object byte[] ($clean.Length / 2)
    for ($i = 0; $i -lt $out.Length; $i++) {
        $out[$i] = [Convert]::ToByte($clean.Substring($i * 2, 2), 16)
    }
    return $out
}

function Get-Md5([byte[]]$data) {
    $md5 = [Security.Cryptography.MD5]::Create()
    return $md5.ComputeHash($data)
}

function Get-Sha256([byte[]]$data) {
    $sha = [Security.Cryptography.SHA256]::Create()
    return $sha.ComputeHash($data)
}

function Get-Hmac([byte[]]$key, [byte[]]$data) {
    $h = New-Object Security.Cryptography.HMACSHA256 (,$key)
    return $h.ComputeHash($data)
}

function Invoke-Aes([byte[]]$key, [byte[]]$data, [string]$mode, [bool]$encrypt, [byte[]]$iv = $null) {
    $aes = [Security.Cryptography.Aes]::Create()
    $aes.Key = $key
    if ($mode -eq 'CBC') {
        $aes.Mode = [Security.Cryptography.CipherMode]::CBC
        $aes.IV = if ($iv) { $iv } else { New-Object byte[] 16 }
        $aes.Padding = [Security.Cryptography.PaddingMode]::None
    } else {
        $aes.Mode = [Security.Cryptography.CipherMode]::ECB
        $aes.Padding = [Security.Cryptography.PaddingMode]::PKCS7
    }
    $t = if ($encrypt) { $aes.CreateEncryptor() } else { $aes.CreateDecryptor() }
    return [byte[]]$t.TransformFinalBlock($data, 0, $data.Length)
}

function Get-Xor([byte[]]$a, [byte[]]$b) {
    $n = [Math]::Min($a.Length, $b.Length)
    $out = New-Object byte[] $n
    for ($i = 0; $i -lt $n; $i++) { $out[$i] = $a[$i] -bxor $b[$i] }
    return [byte[]]$out
}

# 静态密钥（设备局域网协议固定值）
$SignKey = [Text.Encoding]::ASCII.GetBytes('xhdiwjnchekd4d512chdjx5d8e4c394D2D7S')
$EncKey = Get-Md5 $SignKey

# ----------------------------------------------------------------- 配置读写
function Get-Config {
    if (Test-Path -LiteralPath $ConfigPath) {
        try {
            $cfg = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
            $defaults = [ordered]@{
                ip = ''; port = 6444; deviceId = 0
                token = ''; key = ''; phone = ''
                accessToken = ''; applianceCode = 0
                lastAngle = 0; lastSwing = $false
            }
            
            foreach ($name in $defaults.Keys) {
                if (-not ($cfg.PSObject.Properties.Name -contains $name)) {
                    $cfg | Add-Member -NotePropertyName $name -NotePropertyValue $defaults[$name]
                }
            }
            return $cfg
        } catch { }
    }
    return [pscustomobject]@{
        ip = ''; port = 6444; deviceId = 0
        token = ''; key = ''; phone = ''
        accessToken = ''; applianceCode = 0
        lastAngle = 0; lastSwing = $false
    }
}

function Save-Config($cfg) {
    $cfg | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $ConfigPath -Encoding UTF8
}

# ----------------------------------------------------------------- 美的云登录
$Meiju = @{
    api      = 'https://mp-prod.smartmidea.net/mas/v5/app/proxy?alias='
    appId    = '900'
    appKey   = '46579c15'
    loginKey = 'ad0ee21d48a64bf49f4fb583ab76e799'
    iotKey   = 'prod_secret123@muc'
    hmacKey  = 'PROD_VnoClJI9aikS8dyy'
}

function Get-MeijuSign([string]$content) {
    $random = [string][DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $msg = [Text.Encoding]::ASCII.GetBytes($Meiju.iotKey + $content + $random)
    $sign = Get-Hex (Get-Hmac ([Text.Encoding]::ASCII.GetBytes($Meiju.hmacKey)) $msg)
    return @{ sign = $sign; random = $random }
}

function Invoke-MeijuPost([string]$alias, [hashtable]$body, [string]$accessToken = '') {
    $json = $body | ConvertTo-Json -Depth 8 -Compress
    $sig = Get-MeijuSign $json
    $headers = @{
        'content-type'  = 'application/json; charset=utf-8'
        'secretVersion' = '1'
        'sign'          = $sig.sign
        'random'        = $sig.random
    }
    if ($accessToken) { $headers['accessToken'] = $accessToken }
    $url = $Meiju.api + $alias
    try {
        $resp = Invoke-WebRequest -Uri $url -Method Post -Headers $headers -Body ([Text.Encoding]::UTF8.GetBytes($json)) -UseBasicParsing -TimeoutSec 20
        return $resp.Content | ConvertFrom-Json
    } catch {
        $detail = $_.Exception.Message
        if ($_.Exception.Response) {
            try {
                $reader = New-Object IO.StreamReader($_.Exception.Response.GetResponseStream())
                $detail = $reader.ReadToEnd()
            } catch { }
        }
        throw "美的云请求失败: $detail"
    }
}

function Invoke-MeijuLogin([string]$account, [string]$password) {
    $devBytes = New-Object byte[] 8; (New-Object Random).NextBytes($devBytes); $deviceId = Get-Hex $devBytes
    $stamp = (Get-Date).ToUniversalTime().ToString('yyyyMMddHHmmss')

    # 1. 取 loginId
    $r = Invoke-MeijuPost '/v1/user/login/id/get' @{
        appId = $Meiju.appId; src = $Meiju.appId; format = 2; clientType = 1
        language = 'zh_CN'; deviceId = $deviceId; stamp = $stamp
        reqId = [guid]::NewGuid().ToString('N'); loginAccount = $account
    }
    if ($r.code -ne 0) { throw "账号或密码不正确（code $($r.code)）" }
    $loginId = $r.data.loginId

    # 2. 登录换 accessToken
    $m1 = Get-Hex (Get-Md5 ([Text.Encoding]::ASCII.GetBytes($password)))
    $m2 = Get-Hex (Get-Md5 ([Text.Encoding]::ASCII.GetBytes($m1)))
    $iam = $m2
    $pwdHash = Get-Hex (Get-Sha256 ([Text.Encoding]::ASCII.GetBytes($loginId + (Get-Hex (Get-Sha256 ([Text.Encoding]::ASCII.GetBytes($password)))) + $Meiju.loginKey)))

    $iot = @{
        clientType = 1; deviceId = $deviceId; iampwd = $iam
        iotAppId = $Meiju.appId; loginAccount = $account
        password = $pwdHash; reqId = [guid]::NewGuid().ToString('N'); stamp = $stamp
    }
    $loginBody = @{
        iotData = $iot
        data = @{ appKey = $Meiju.appKey; deviceId = $deviceId; platform = 2 }
        timestamp = $stamp; stamp = $stamp
    }
    $r2 = Invoke-MeijuPost '/mj/user/login' $loginBody
    if ($r2.code -ne 0) { throw "登录失败（code $($r2.code): $($r2.msg)）" }
    $token = $r2.data.mdata.accessToken
    $uid = $r2.data.uid
    return @{ accessToken = $token; uid = $uid; deviceId = $deviceId }
}

function Get-MeijuHomes([string]$accessToken, [string]$deviceId) {
    $body = @{
        appId = $Meiju.appId; src = $Meiju.appId; format = 2; clientType = 1
        language = 'zh_CN'; deviceId = $deviceId; stamp = (Get-Date).ToUniversalTime().ToString('yyyyMMddHHmmss')
        reqId = [guid]::NewGuid().ToString('N')
    }
    $r = Invoke-MeijuPost '/v1/homegroup/list/get' $body $accessToken
    if ($r.code -ne 0) { return @() }
    return @($r.data.homeList | ForEach-Object { [string]$_.homegroupId })
}

function Get-MeijuTokens([string]$accessToken, [string]$deviceId, [long]$applianceId) {
    $homes = Get-MeijuHomes $accessToken $deviceId
    $found = New-Object System.Collections.Generic.List[object]
    $le = [BitConverter]::GetBytes($applianceId)[0..5]
    $be = [byte[]]@($le[5], $le[4], $le[3], $le[2], $le[1], $le[0])
    foreach ($pair in @(@{ m = 1; raw = $be }, @{ m = 2; raw = $le })) {
        $digest = Get-Sha256 ([byte[]]$pair.raw)
        $xor = New-Object byte[] 16
        for ($i = 0; $i -lt 16; $i++) { $xor[$i] = $digest[$i] -bxor $digest[$i + 16] }
        $udpid = Get-Hex $xor
        foreach ($homeId in $homes) {
            $body = @{
                appId = $Meiju.appId; src = $Meiju.appId; format = 2; clientType = 1
                language = 'zh_CN'; deviceId = $deviceId
                stamp = (Get-Date).ToUniversalTime().ToString('yyyyMMddHHmmss')
                reqId = [guid]::NewGuid().ToString('N')
                udpid = $udpid; homegroupId = $homeId
                applianceCodes = @([string]$applianceId)
            }
            try { $r = Invoke-MeijuPost '/v2/iot/secure/getToken' $body $accessToken } catch { continue }
            if ($r.code -ne 0) { continue }
            foreach ($item in @($r.data.tokenlist)) {
                if ($item.udpId -and ($item.udpId.ToLower() -eq $udpid.ToLower())) {
                    $found.Add(@{ token = $item.token.ToLower(); key = $item.key.ToLower(); udpid = $udpid; method = $pair.m })
                }
            }
        }
    }
    if ($found.Count -eq 0) { throw '没能从美的云取到这台设备的 token/key（设备可能不在这套账号/服务器下）' }
    return $found
}
# ----------------------------------------------------------------- 局域网发现
# 广播 UDP 6445 找取暖器，拿 IP 和 deviceId；这样配置里不必写死个人信息。
$DiscoveryRequest = [byte[]]@(
    0x5a,0x5a,0x01,0x11,0x48,0x00,0x92,0x00,
    0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0,
    0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0,
    0x7f,0x75,0xbd,0x6b,0x3e,0x4f,0x8b,0x76,0x2e,0x84,0x9c,0x6e,0x57,0x8d,0x65,0x90,
    0x03,0x6e,0x9d,0x43,0x42,0xa5,0x0f,0x1f,0x56,0x9e,0xb8,0xec,0x91,0x8e,0x92,0xe5
)

function Find-Device {
    $udp = New-Object Net.Sockets.UdpClient
    $udp.EnableBroadcast = $true
    $udp.Client.ReceiveTimeout = 2500
    try {
        foreach ($target in @([Net.IPAddress]::Broadcast, [Net.IPAddress]::Parse('255.255.255.255'))) {
            try { [void]$udp.Send($DiscoveryRequest, $DiscoveryRequest.Length, (New-Object Net.IPEndPoint($target, 6445))) } catch { }
        }
        $deadline = (Get-Date).AddSeconds(5)
        while ((Get-Date) -lt $deadline) {
            $ep = New-Object Net.IPEndPoint([Net.IPAddress]::Any, 0)
            try { $data = $udp.Receive([ref]$ep) } catch { break }
            try {
                $start = 8
                $len = $data[$start + 4] -bor ($data[$start + 5] -shl 8)
                $enc = [byte[]]$data[($start + 40)..($start + $len - 17)]
                $plain = [byte[]](Invoke-Aes $EncKey $enc 'ECB' $false)
                $deviceId = [BitConverter]::ToUInt64([byte[]]$data[($start + 20)..($start + 27)], 0)
                Write-Log "discovered $($ep.Address) deviceId=$deviceId"
                return @{ ip = $ep.Address.ToString(); deviceId = $deviceId }
            } catch { Write-Log "discovery decrypt failed: $($_.Exception.Message)" }
        }
    } finally { $udp.Close() }
    return $null
}
# ----------------------------------------------------------------- 设备协议
function New-DeviceFrame([byte]$protocolVersion, [byte]$messageType, [byte[]]$body) {
    $frame = New-Object System.Collections.Generic.List[byte]
    $frame.Add(0xAA)
    $frame.Add([byte](10 + $body.Length))
    $frame.Add(0xFB)
    $frame.Add(0x00); $frame.Add(0x00); $frame.Add(0x00); $frame.Add(0x00); $frame.Add(0x00)
    $frame.Add($protocolVersion)
    $frame.Add($messageType)
    $frame.AddRange([byte[]]$body)
    $sum = 0
    for ($i = 1; $i -lt $frame.Count; $i++) { $sum += $frame[$i] }
    $frame.Add([byte]((256 - ($sum -band 0xFF)) -band 0xFF))
    return $frame.ToArray()
}

function New-V2Packet([long]$deviceId, [byte[]]$frame) {
    $encrypted = [byte[]](Invoke-Aes $EncKey $frame 'ECB' $true)
    $length = 40 + $encrypted.Length + 16
    $now = Get-Date
    $ts = [byte[]]@(
        [byte][Math]::Floor($now.Millisecond / 10), [byte]$now.Second, [byte]$now.Minute,
        [byte]$now.Hour, [byte]$now.Day, [byte]$now.Month,
        [byte]($now.Year % 100), [byte][Math]::Floor($now.Year / 100)
    )
    $packet = New-Object System.Collections.Generic.List[byte]
    $packet.AddRange([byte[]]@(0x5A, 0x5A, 0x01, 0x11))
    $packet.Add([byte]($length -band 0xFF)); $packet.Add([byte](($length -shr 8) -band 0xFF))
    $packet.AddRange([byte[]]@(0x20, 0x00, 0x00, 0x00, 0x00, 0x00))
    $packet.AddRange([byte[]]$ts)
    $packet.AddRange([BitConverter]::GetBytes($deviceId))
    $packet.AddRange((New-Object byte[] 12))
    $packet.AddRange($encrypted)
    $signed = New-Object System.Collections.Generic.List[byte]
    $signed.AddRange($packet); $signed.AddRange([byte[]]$SignKey)
    $packet.AddRange([byte[]](Get-Md5 $signed.ToArray()))
    return $packet.ToArray()
}

function Read-DevicePacket($stream, [int]$timeoutMs = 4000, [int]$minBytes = 0) {
    $buffer = New-Object System.Collections.Generic.List[byte]
    $chunk = New-Object byte[] 512
    $deadline = (Get-Date).AddMilliseconds($timeoutMs)
    while ((Get-Date) -lt $deadline) {
        if ($buffer.Count -ge 6) {
            $len = ($buffer[2] -shl 8) -bor $buffer[3]
            $need = [Math]::Max($len + 8, $minBytes)
            if ($buffer.Count -ge $need) { break }
        }
        try {
            $stream.ReadTimeout = 400
            $n = $stream.Read($chunk, 0, $chunk.Length)
        } catch {
            # 读超时：继续等，直到截止时间（设备偶尔回包较慢）
            Start-Sleep -Milliseconds 30
            continue
        }
        if ($n -le 0) { break }
        for ($i = 0; $i -lt $n; $i++) { $buffer.Add($chunk[$i]) }
    }
    if ($buffer.Count -lt 8) { return $null }
    $total = [Math]::Max((($buffer[2] -shl 8) -bor $buffer[3]) + 8, $minBytes)
    if ($buffer.Count -lt $total) { return $null }
    return $buffer.GetRange(0, $total).ToArray()
}

function Connect-Device($cfg) {
    $client = New-Object Net.Sockets.TcpClient
    $client.Connect($cfg.ip, [int]$cfg.port)
    $stream = $client.GetStream()
    $token = Get-Bytes $cfg.token
    $key = Get-Bytes $cfg.key
    if ($token.Length -lt 32 -or $key.Length -ne 32) { throw '缺少 token/key，请先登录' }

    $packet = New-Object System.Collections.Generic.List[byte]
    $packet.AddRange([byte[]]@(0x83, 0x70))
    $packet.Add([byte]((($token.Length) -shr 8) -band 0xFF))
    $packet.Add([byte](($token.Length) -band 0xFF))
    $packet.Add(0x20); $packet.Add(0x00); $packet.Add(0x00); $packet.Add(0x00)
    $packet.AddRange([byte[]]$token)
    $stream.Write($packet.ToArray(), 0, $packet.Count)
    $stream.Flush()

    $resp = Read-DevicePacket $stream 4000 72
    Write-Log "handshake tokenLen=$($token.Length) replyLen=$(if ($resp) { $resp.Length } else { 0 })"
    if (-not $resp -or $resp.Length -lt 72) { throw '设备没有回应握手' }
    $part = [byte[]]$resp[8..39]
    $hash = [byte[]]$resp[40..71]
    $plain = [byte[]](Invoke-Aes $key $part 'CBC' $false)
    if ((Get-Hex (Get-Sha256 $plain)) -ne (Get-Hex $hash)) { throw 'token/key 被设备拒绝' }
    $localKey = Get-Xor $plain $key
    Start-Sleep -Milliseconds 250
    return @{ client = $client; stream = $stream; localKey = $localKey; packetId = 0 }
}

function Send-DeviceFrame($session, [long]$deviceId, [byte]$protocolVersion, [byte]$messageType, [byte[]]$body) {
    $frame = New-DeviceFrame $protocolVersion $messageType $body
    $payload = New-V2Packet $deviceId $frame
    $pad = (16 - (($payload.Length + 2) % 16)) % 16
    $length = $payload.Length + $pad + 32
    $header = [byte[]]@(0x83, 0x70, [byte](($length -shr 8) -band 0xFF), [byte]($length -band 0xFF), 0x20, [byte](($pad -shl 4) -bor 0x06))
    $plain = New-Object System.Collections.Generic.List[byte]
    $plain.Add([byte](($session.packetId -shr 8) -band 0xFF))
    $plain.Add([byte]($session.packetId -band 0xFF))
    $plain.AddRange([byte[]]$payload)
    if ($pad -gt 0) { $rnd = New-Object byte[] $pad; (New-Object Random).NextBytes($rnd); $plain.AddRange($rnd) }
    $body2 = $plain.ToArray()

    $signed = New-Object byte[] ($header.Length + $body2.Length)
    [Array]::Copy($header, 0, $signed, 0, $header.Length)
    [Array]::Copy($body2, 0, $signed, $header.Length, $body2.Length)
    $hash = Get-Sha256 $signed
    $encrypted = [byte[]](Invoke-Aes $session.localKey $body2 'CBC' $true)

    $out = New-Object System.Collections.Generic.List[byte]
    $out.AddRange([byte[]]$header); $out.AddRange($encrypted); $out.AddRange([byte[]]$hash)
    $session.stream.Write($out.ToArray(), 0, $out.Count)
    $session.stream.Flush()
    $session.packetId = ($session.packetId + 1) -band 0xFFF

    $resp = Read-DevicePacket $session.stream
    if (-not $resp) { throw '设备没有回应' }
    if ($resp[0] -ne 0x83 -or $resp[1] -ne 0x70) { throw '设备返回了非预期数据' }
    $pad2 = $resp[5] -shr 4
    $type2 = $resp[5] -band 0x0F
    if ($type2 -eq 0x0F) { throw '设备返回错误帧' }
    $cipher = [byte[]]$resp[6..($resp.Length - 33)]
    $hash2 = [byte[]]$resp[($resp.Length - 32)..($resp.Length - 1)]
    $plain2 = [byte[]](Invoke-Aes $session.localKey $cipher 'CBC' $false)
    $signed2 = New-Object byte[] (6 + $plain2.Length)
    [Array]::Copy($resp, 0, $signed2, 0, 6)
    [Array]::Copy($plain2, 0, $signed2, 6, $plain2.Length)
    if ((Get-Hex (Get-Sha256 $signed2)) -ne (Get-Hex $hash2)) { throw '响应签名不匹配' }
    $v2 = [byte[]]$plain2[2..($plain2.Length - 1 - $pad2)]

    # 解 5A5A 包
    $len2 = $v2[4] -bor ($v2[5] -shl 8)
    $signPart = New-Object byte[] ($len2 - 16 + $SignKey.Length)
    [Array]::Copy($v2, 0, $signPart, 0, $len2 - 16)
    [Array]::Copy($SignKey, 0, $signPart, $len2 - 16, $SignKey.Length)
    $expect = [byte[]]$v2[($len2 - 16)..($len2 - 1)]
    if ((Get-Hex (Get-Md5 $signPart)) -ne (Get-Hex $expect)) { throw '5A5A 校验失败' }
    return [byte[]](Invoke-Aes $EncKey ([byte[]]$v2[40..($len2 - 17)]) 'ECB' $false)
}

function Read-State($session, [long]$deviceId, [byte]$protocolVersion) {
    $frame = Send-DeviceFrame $session $deviceId $protocolVersion 0x03 ([byte[]]@())
    if ($frame[0] -ne 0xAA) { throw '不是 AA 帧' }
    $bodyLen = $frame[1] - 10
    $body = $frame[10..(9 + $bodyLen)]
    $value = (Get-Hex $body)
    return @{
        protocolVersion = $frame[8]
        body            = $body
        bodyHex         = $value
        power           = (($body[0] -band 0x03) -eq 1)
        mode            = $body[4]
        level           = if ($body[5] -eq 255) { 0 } else { $body[5] }
        target          = $body[6] - 41
        current         = if ($bodyLen -gt 13) { $body[13] - 41 } else { 0 }
        tilt            = $body[34] -ne 0
        tiltAngle       = [int]$body[42] + ([int]$body[43] -shl 8)
        tiltCurrent     = [int]$body[40]
        targetAngle     = [int]$body[42] + ([int]$body[43] -shl 8)
    }
}

function New-SetBody($power, $mode, $target, $angle) {
    $body = New-Object byte[] 52
    $body[18] = 0xFF; $body[22] = 5
    $body[42] = 0x00; $body[43] = 0x00; $body[50] = 0xFF; $body[51] = 0xFF
    if ($null -ne $power) { $body[0] = if ($power) { 1 } else { 2 } }
    if ($null -ne $mode) { $body[4] = [byte]$mode }
    if ($null -ne $target) { $body[6] = [byte]([int]$target + 41) }
    # 角度必须写实际值：写 0xFFFF 会让设备把百叶复位到 86°
    if ($null -ne $angle) {
        $body[42] = [byte]([int]$angle -band 0xFF)
        $body[43] = [byte](([int]$angle -shr 8) -band 0xFF)
    }
    return $body
}
# ----------------------------------------------------------------- 云端结构化控制
# 摆风只能走云端：局域网帧里的 [34]/[38]/[42] 设备一律不接受写入。
function Invoke-CloudControl($control) {
    $cfg = Get-Config
    if (-not $cfg.accessToken) { throw '登录已过期，请在插件里重新登录' }
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    $body = @{
        applianceCode = [string]$cfg.applianceCode
        command = @{ control = $control }
        reqId = [string]$now
        stamp = $now
    }
    $resp = Invoke-MeijuPost '/v1/device/lua/control' $body $cfg.accessToken
    if ($resp.code -ne 0) {
        if ("$($resp.code)" -eq '40002') { throw '登录已过期：摆风需要云端授权，请在插件里退出后重新登录' }
        throw "云端控制失败（code $($resp.code)）"
    }
    return $resp.data.status
}

# ----------------------------------------------------------------- 设备操作入口
function Get-DeviceState {
    $cfg = Get-Config
    if (-not $cfg.token) {
        $state = @{ ok = $true; loggedIn = $false }
        if (Test-Path -LiteralPath $StatusPath) {
            try {
                $st = Get-Content -LiteralPath $StatusPath -Raw -Encoding UTF8 | ConvertFrom-Json
                if ($st.ok -eq $true) { $state.pending = $false }
                elseif ($st.error) { $state.loginError = [string]$st.error }
                else { $state.pending = $true }
            } catch { }
        }
        return $state
    }
    $session = $null
    try {
        $session = Connect-Device $cfg
        $state = Read-State $session $cfg.deviceId 2
        $global:LastBody = $state.body
        return @{
            ok = $true; loggedIn = $true
            power = $state.power; mode = $state.mode; level = $state.level
            target = $state.target; current = $state.current
            tilt = $state.tilt; tiltAngle = $state.tiltAngle; tiltCurrent = $state.tiltCurrent
            body = $state.bodyHex
        }
    } catch {
        return @{ ok = $false; loggedIn = $true; error = $_.Exception.Message }
    } finally {
        if ($session) { $session.client.Close() }
    }
}

function Invoke-DeviceControl($payload) {
    $cfg = Get-Config
    if (-not $cfg.token) { return @{ ok = $false; error = '未登录' } }

    # 摆风开关只能走云端：局域网对 [34] 的写入不被采纳
    if ($null -ne $payload.swing) {
        $control = @{ lr_shake_switch = $(if ($payload.swing) { 'diy' } else { 'off' }) }
        if ($payload.swing) { $control['lr_diy_angle_up'] = 135; $control['lr_diy_angle_down'] = 0 }
        $status = Invoke-CloudControl $control
        if ($status) {
            $cfg.lastSwing = ($status.lr_shake_switch -ne 'off')
            Save-Config $cfg
            return @{
                ok = $true
                power = ($status.power -eq 'on')
                mode = switch ($status.mode) { 'fast_hot' { 8 } 'efficient' { 2 } 'sleep_well' { 17 } default { 17 } }
                target = [int]$status.temperature
                current = [int]$status.cur_temperature
                tilt = ($status.lr_shake_switch -ne 'off')
                tiltAngle = [int]$status.target_angle
                tiltCurrent = [int]$status.current_angle
            }
        }
    }

    $session = $null
    try {
        $session = Connect-Device $cfg
        $before = Read-State $session $cfg.deviceId 2

        # 角度规则：显式指定就用指定值；开机默认 0°；关机沿用当前角度（避免复位到 86°）
        if ($null -ne $payload.angle) { $angle = [int]$payload.angle }
        elseif ($payload.power -eq $true) { $angle = 0 }
        else { $angle = [int]$before.targetAngle }
        $body = New-SetBody $payload.power $payload.mode $payload.target $angle
        $null = Send-DeviceFrame $session $cfg.deviceId 2 0x02 $body
        Start-Sleep -Milliseconds 300
        $after = Read-State $session $cfg.deviceId 2

        $cfg.lastAngle = [int]$after.targetAngle
        Save-Config $cfg
        return @{
            ok = $true
            power = $after.power; mode = $after.mode; level = $after.level
            target = $after.target; current = $after.current
            tilt = $after.tilt; tiltAngle = $after.targetAngle; tiltCurrent = $after.tiltCurrent
        }
    } catch {
        return @{ ok = $false; error = $_.Exception.Message }
    } finally {
        if ($session) { $session.client.Close() }
    }
}
# ----------------------------------------------------------------- HTTP 服务
function Read-HttpRequest($stream) {
    $buffer = New-Object System.Collections.Generic.List[byte]
    $one = New-Object byte[] 1
    while ($true) {
        if ($stream.Read($one, 0, 1) -le 0) { return $null }
        $buffer.Add($one[0])
        if ($buffer.Count -ge 4) {
            $n = $buffer.Count
            if ($buffer[$n - 4] -eq 13 -and $buffer[$n - 3] -eq 10 -and $buffer[$n - 2] -eq 13 -and $buffer[$n - 1] -eq 10) { break }
        }
    }
    $head = [Text.Encoding]::ASCII.GetString($buffer.ToArray())
    $lines = $head -split "`r`n"
    $parts = $lines[0] -split ' '
    $method = $parts[0]; $path = $parts[1]
    $contentLength = 0
    foreach ($l in $lines) {
        if ($l -match '^(?i)content-length:\s*(\d+)') { $contentLength = [int]$Matches[1] }
    }
    $bodyText = ''
    if ($contentLength -gt 0) {
        $data = New-Object byte[] $contentLength
        $read = 0
        while ($read -lt $contentLength) {
            $n = $stream.Read($data, $read, $contentLength - $read)
            if ($n -le 0) { break }
            $read += $n
        }
        $bodyText = [Text.Encoding]::UTF8.GetString($data, 0, $read)
    }
    return @{ method = $method; path = $path; body = $bodyText }
}

function Write-HttpJson($stream, $object, [int]$status = 200) {
    $json = $object | ConvertTo-Json -Depth 6 -Compress
    $bytes = [Text.Encoding]::UTF8.GetBytes($json)
    $head = "HTTP/1.1 $status OK`r`nContent-Type: application/json; charset=utf-8`r`nContent-Length: $($bytes.Length)`r`nCache-Control: no-store`r`nConnection: close`r`n`r`n"
    $hb = [Text.Encoding]::ASCII.GetBytes($head)
    $stream.Write($hb, 0, $hb.Length)
    $stream.Write($bytes, 0, $bytes.Length)
    $stream.Flush()
}

function Invoke-Route($req) {
    $path = ($req.path -split '\?')[0]
    switch ($path) {
        '/state' {
            $r = Get-DeviceState
            $script:StateHits = 1 + [int]$script:StateHits
            if (($script:StateHits % 5) -eq 1) { Write-Log "state#$($script:StateHits) loggedIn=$($r.loggedIn) pending=$($r.pending)" }
            return $r
        }
        '/control' {
            $payload = $req.body | ConvertFrom-Json
            return Invoke-DeviceControl $payload
        }
        '/raw' {
            $payload = $req.body | ConvertFrom-Json
            $cfg = Get-Config
            $body = Get-Bytes $payload.body
            $session = $null
            try {
                $session = Connect-Device $cfg
                $before = Read-State $session $cfg.deviceId 2
                $null = Send-DeviceFrame $session $cfg.deviceId 2 0x02 $body
                Start-Sleep -Milliseconds 400
                $after = Read-State $session $cfg.deviceId 2
                return @{
                    ok = $true
                    before = $before.bodyHex; after = $after.bodyHex
                    power = $after.power; mode = $after.mode; target = $after.target
                    current = $after.current
                }
            } finally {
                if ($session) { $session.client.Close() }
            }
        }
        '/login' {
            $payload = $req.body | ConvertFrom-Json
            if (-not $payload.phone -or -not $payload.password) {
                return @{ ok = $false; error = '请填写账号和密码' }
            }
            Write-Log "login queued: $($payload.phone)"
            Remove-Item -LiteralPath $StatusPath -Force -ErrorAction SilentlyContinue
            $env:MIDEA_LOGIN_PHONE = $payload.phone
            $env:MIDEA_LOGIN_PASSWORD = $payload.password
            Start-Process powershell.exe -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden',
                '-File', "`"$PSCommandPath`"", '-LoginOnce' -WindowStyle Hidden | Out-Null
            $env:MIDEA_LOGIN_PHONE = $null
            $env:MIDEA_LOGIN_PASSWORD = $null
            return @{ ok = $true; pending = $true }
        }
        '/logout' {
            $cfg = Get-Config
            $cfg.token = ''; $cfg.key = ''; $cfg.phone = ''
            Save-Config $cfg
            return @{ ok = $true }
        }
        default { return @{ ok = $false; error = 'unknown route' } }
    }
}

function Start-Bridge {
    $bootCfg = Get-Config
    if (-not $bootCfg.ip -or $bootCfg.deviceId -eq 0 -or $bootCfg.applianceCode -eq 0) {
        Write-Log 'config incomplete, running discovery'
        $found = Find-Device
        if ($found) {
            $bootCfg.ip = $found.ip
            $bootCfg.deviceId = $found.deviceId
            $bootCfg.applianceCode = $found.deviceId
            Save-Config $bootCfg
            Write-Log "discovery saved: ip=$($bootCfg.ip) deviceId=$($bootCfg.deviceId)"
        } else {
            Write-Log 'discovery found nothing'
        }
    }
    $listener = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, $Port)
    $listener.Start()
    $cfg = Get-Config
    Write-Log "bridge listening on 127.0.0.1:$Port, device=$($cfg.ip):$($cfg.port), loggedIn=$([bool]$cfg.token)"
    Write-Host "桥接已启动：http://127.0.0.1:$Port  设备 $($cfg.ip):$($cfg.port)  登录状态：$(if ($cfg.token) { '已登录' } else { '未登录' })"
    while ($true) {
        $client = $listener.AcceptTcpClient()
        try {
            $stream = $client.GetStream()
            $req = Read-HttpRequest $stream
            if ($req) {
                try {
                    $result = Invoke-Route $req
                } catch {
                    $result = @{ ok = $false; error = $_.Exception.Message }
                }
                Write-HttpJson $stream $result
            }
        } catch {
            Write-Log "request error: $($_.Exception.Message)"
        } finally {
            $client.Close()
        }
    }
}

if ($LoginOnce) {
    $phone = $env:MIDEA_LOGIN_PHONE
    $password = $env:MIDEA_LOGIN_PASSWORD
    $result = @{ ok = $false; error = '未知错误' }
    try {
        Write-Log "login start: $phone"
        $cloud = Invoke-MeijuLogin $phone $password
        $cfg = Get-Config
        $tokens = Get-MeijuTokens $cloud.accessToken $cloud.deviceId $cfg.applianceCode
        $lastError = ''
        $done = $false
        foreach ($candidate in $tokens) {
            $cfg.token = $candidate.token; $cfg.key = $candidate.key
            try {
                $probe = Connect-Device $cfg
                $probe.client.Close()
                $cfg.phone = $phone
                $cfg.accessToken = $cloud.accessToken
                Save-Config $cfg
                $result = @{ ok = $true; phone = $phone }
                $done = $true
                Write-Log "login ok: $phone (method $($candidate.method))"
                break
            } catch {
                $lastError = $_.Exception.Message
                Write-Log "token method $($candidate.method) rejected: $lastError"
            }
        }
        if (-not $done) { $result = @{ ok = $false; error = "设备不认这组密钥：$lastError" } }
    } catch {
        $result = @{ ok = $false; error = $_.Exception.Message }
        Write-Log "login failed: $($_.Exception.Message)"
    }
    $result | ConvertTo-Json -Compress | Set-Content -LiteralPath $StatusPath -Encoding UTF8
    exit 0
}

Start-Bridge
