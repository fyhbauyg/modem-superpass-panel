param(
    [switch]$AutoRun,
    [switch]$CleanupOnly
)

$ErrorActionPreference = 'Stop'
$script:PanelDir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$script:ConfigPath = Join-Path $script:PanelDir 'modem-panel-config.json'
$script:HelperExe = Join-Path $script:PanelDir 'modem-superpass.exe'
if (-not (Test-Path -LiteralPath $script:HelperExe)) {
    $helperAlt = Join-Path $script:PanelDir 'build\modem-superpass.exe'
    if (Test-Path -LiteralPath $helperAlt) { $script:HelperExe = $helperAlt }
}
$script:AutofillExe = Join-Path $script:PanelDir 'modem-autofill.exe'
if (-not (Test-Path -LiteralPath $script:AutofillExe)) {
    $autofillAlt = Join-Path $script:PanelDir 'build\modem-autofill.exe'
    if (Test-Path -LiteralPath $autofillAlt) { $script:AutofillExe = $autofillAlt }
}
$script:Config = @{
    mac=''; ip=''; ifIndex=0; localIps=@(); neighborIps=@()
    inManagement=$false; baselineCaptured=$false; baselineDhcp=$true
    baselineAddresses=@(); baselineGateway=''; baselineGatewayMetric=0
    baselineMetric4=0; baselineDns4=@()
}
$script:LogBox = $null
$script:MacBox = $null
$script:IpBox = $null
$script:AdapterCombo = $null
$script:AdapterList = @()
$script:AccountBox = $null
$script:PasswordBox = $null
$script:StatusLabel = $null
$script:UI = $false
$script:LastResult = $null

if (Test-Path -LiteralPath $script:ConfigPath) {
    try {
        $c = Get-Content -LiteralPath $script:ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($c.mac) { $script:Config.mac = [string]$c.mac }
        if ($c.ip) { $script:Config.ip = [string]$c.ip }
        if ($c.ifIndex) { $script:Config.ifIndex = [int]$c.ifIndex }
        if ($c.localIps) { $script:Config.localIps = @($c.localIps | ForEach-Object { [string]$_ }) }
        if ($c.neighborIps) { $script:Config.neighborIps = @($c.neighborIps | ForEach-Object { [string]$_ }) }
        if ($c.inManagement -eq $true) { $script:Config.inManagement = $true }
        if ($c.baselineCaptured -eq $true) { $script:Config.baselineCaptured = $true }
        if ($null -ne $c.baselineDhcp) { $script:Config.baselineDhcp = [bool]$c.baselineDhcp }
        if ($c.baselineAddresses) { $script:Config.baselineAddresses = @($c.baselineAddresses | ForEach-Object { [string]$_ }) }
        if ($c.baselineGateway) { $script:Config.baselineGateway = [string]$c.baselineGateway }
        if ($c.baselineGatewayMetric) { $script:Config.baselineGatewayMetric = [int]$c.baselineGatewayMetric }
        if ($c.baselineMetric4) { $script:Config.baselineMetric4 = [int]$c.baselineMetric4 }
        if ($c.baselineDns4) { $script:Config.baselineDns4 = @($c.baselineDns4 | ForEach-Object { [string]$_ }) }
    } catch { }
}

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p = New-Object Security.Principal.WindowsPrincipal($id)
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

if (-not (Test-Admin)) {
    if ($AutoRun -or $CleanupOnly) {
        Write-Error '需要管理员权限运行。'
        exit 1
    }
    $exe = (Get-Process -Id $PID).Path
    Start-Process -FilePath $exe -Verb RunAs -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-File', $PSCommandPath) | Out-Null
    exit 0
}

function Write-PanelLog {
    param([string]$Message)
    $line = '[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $Message
    if ($script:UI -and $script:LogBox) {
        $script:LogBox.AppendText($line + [Environment]::NewLine)
        $script:LogBox.SelectionStart = $script:LogBox.TextLength
        $script:LogBox.ScrollToCaret()
        [System.Windows.Forms.Application]::DoEvents()
    } else {
        Write-Host $line
    }
}

function Save-PanelConfig {
    try {
        ($script:Config | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath $script:ConfigPath -Encoding UTF8
    } catch { }
}

function ConvertTo-MacHyphen {
    param([string]$Raw)
    if ([string]::IsNullOrWhiteSpace($Raw)) { return $null }
    $hex = ($Raw -replace '[^0-9A-Fa-f]', '').ToUpper()
    if ($hex.Length -ne 12) { return $null }
    $parts = @()
    for ($i = 0; $i -lt 12; $i += 2) { $parts += $hex.Substring($i, 2) }
    return ($parts -join '-')
}

function Get-DirectAdapter {
    $exclude = 'Wi-?Fi|Wireless|WLAN|Bluetooth|Tunnel|VPN|Loopback|vEthernet|Hyper-V|TAP|TUN|Wintun|Radmin|Virtual|Npcap'
    $list = @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object {
        $_.Status -eq 'Up' -and $_.AdminStatus -eq 'Up' -and
        $_.Name -notmatch 'WLAN|Wi-?Fi' -and $_.InterfaceDescription -notmatch $exclude
    })
    $pref = $list | Where-Object { $_.Name -eq '以太网' } | Select-Object -First 1
    if (-not $pref) { $pref = $list | Where-Object { $_.InterfaceDescription -match 'Ethernet|GbE|Realtek|Intel|PCIe' } | Select-Object -First 1 }
    if (-not $pref) { $pref = $list | Select-Object -First 1 }
    return $pref
}

function Get-ActiveAdapters {
    $exclude = 'Tunnel|VPN|Loopback|vEthernet|Hyper-V|TAP|TUN|Wintun|Radmin|Virtual|Bluetooth|Npcap|Pseudo'
    return @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object {
        $_.Status -eq 'Up' -and $_.AdminStatus -eq 'Up' -and
        $_.Name -notmatch 'Loopback|Tunnel' -and
        $_.InterfaceDescription -notmatch $exclude
    } | Sort-Object @{ Expression = { if ($_.Name -eq '以太网') { 0 } elseif ($_.InterfaceDescription -match 'Ethernet|GbE|Realtek') { 1 } else { 2 } } }, Name)
}

function Get-SelectedAdapter {
    if ($script:UI -and $script:AdapterCombo -and $script:AdapterList.Count -gt 0) {
        $idx = [int]$script:AdapterCombo.SelectedIndex
        if ($idx -ge 0 -and $idx -lt $script:AdapterList.Count) { return $script:AdapterList[$idx] }
    }
    return Get-DirectAdapter
}

function Update-AdapterList {
    if (-not $script:UI -or -not $script:AdapterCombo) { return }
    $prevName = ''
    if ($script:AdapterList.Count -gt 0 -and $script:AdapterCombo.SelectedIndex -ge 0 -and $script:AdapterCombo.SelectedIndex -lt $script:AdapterList.Count) {
        $prevName = [string]$script:AdapterList[$script:AdapterCombo.SelectedIndex].Name
    }
    $list = @(Get-ActiveAdapters)
    $script:AdapterList = $list
    $script:AdapterCombo.BeginUpdate()
    $script:AdapterCombo.Items.Clear()
    foreach ($a in $list) {
        [void]$script:AdapterCombo.Items.Add(('{0} (ifIndex={1}, {2})' -f $a.Name, $a.InterfaceIndex, $a.LinkSpeed))
    }
    $script:AdapterCombo.EndUpdate()

    $pick = -1
    for ($i = 0; $i -lt $list.Count; $i++) {
        if ([string]$list[$i].Name -eq $prevName) { $pick = $i; break }
    }
    if ($pick -lt 0) {
        for ($i = 0; $i -lt $list.Count; $i++) {
            if ([string]$list[$i].Name -eq '以太网') { $pick = $i; break }
        }
    }
    if ($pick -lt 0 -and $list.Count -gt 0) { $pick = 0 }
    if ($pick -ge 0) { $script:AdapterCombo.SelectedIndex = $pick }
}

function Save-NetworkBaseline {
    param([int]$IfIndex)
    if ($script:Config.inManagement -and $script:Config.baselineCaptured) { return }

    $ipIf = Get-NetIPInterface -InterfaceIndex $IfIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue
    $ips = @(Get-NetIPAddress -InterfaceIndex $IfIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { [string]$_.AddressState -ne 'Tentative' })
    $gw = Get-NetRoute -InterfaceIndex $IfIndex -AddressFamily IPv4 -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
        Sort-Object { $_.RouteMetric + $_.InterfaceMetric } | Select-Object -First 1
    $isDhcp = $true
    if ($ipIf) { $isDhcp = ([string]$ipIf.Dhcp -eq 'Enabled') }

    $script:Config.baselineDhcp = $isDhcp
    $script:Config.baselineAddresses = @()
    if (-not $isDhcp) {
        $script:Config.baselineAddresses = @($ips | Where-Object { $_.IPAddress -notlike '169.254.*' } |
            ForEach-Object { '{0}/{1}' -f $_.IPAddress, $_.PrefixLength })
    }
    $script:Config.baselineGateway = if ($gw) { [string]$gw.NextHop } else { '' }
    $script:Config.baselineGatewayMetric = if ($gw) { [int]$gw.RouteMetric } else { 0 }
    $script:Config.baselineMetric4 = if ($ipIf) { [int]$ipIf.InterfaceMetric } else { 0 }
    $dns = @()
    try {
        $dns = @(Get-DnsClientServerAddress -InterfaceIndex $IfIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            ForEach-Object { $_.ServerAddresses } | Where-Object { $_ })
    } catch { }
    $script:Config.baselineDns4 = $dns
    $script:Config.baselineCaptured = $true
    $script:Config.inManagement = $true
    Save-PanelConfig
    Write-PanelLog ("进入前配置已记录：{0}；静态地址={1}；网关={2}；DNS={3}；metric={4}" -f `
        $(if ($isDhcp) { 'DHCP' } else { '静态' }), `
        $(if ($script:Config.baselineAddresses.Count -gt 0) { $script:Config.baselineAddresses -join ', ' } else { '无' }), `
        $(if ($script:Config.baselineGateway) { $script:Config.baselineGateway } else { '无' }), `
        $(if ($script:Config.baselineDns4.Count -gt 0) { $script:Config.baselineDns4 -join ', ' } else { '无' }), `
        $script:Config.baselineMetric4)
}

function Test-MacIsEui64Neighbor {
    param([string]$Ipv6, [string]$MacHyphen)
    try {
        $hex = ($MacHyphen -replace '-', '').ToUpper()
        if ($hex.Length -ne 12) { return $false }
        $first = [Convert]::ToInt32($hex.Substring(0, 2), 16) -bxor 2
        $eui = ('{0:X2}{1}FFFE{2}' -f $first, $hex.Substring(2, 6), $hex.Substring(8, 6))
        $plain = ($Ipv6 -split '%')[0].ToLower()
        return $plain.EndsWith($eui.ToLower())
    } catch { return $false }
}

function Find-ModemMac {
    param([int]$IfIndex)
    $own = ''
    $ad = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.InterfaceIndex -eq $IfIndex } | Select-Object -First 1
    if ($ad) { $own = ([string]$ad.MacAddress).Replace(':', '-').ToUpper() }

    try {
        Start-Process -FilePath 'ping.exe' -ArgumentList @('-6', '-n', '1', '-w', '800', ('ff02::1%{0}' -f $IfIndex)) -WindowStyle Hidden -Wait -ErrorAction SilentlyContinue | Out-Null
    } catch { }
    Start-Sleep -Milliseconds 1200

    $neigh = @(Get-NetNeighbor -InterfaceIndex $IfIndex -AddressFamily IPv6 -ErrorAction SilentlyContinue)
    $cand = @($neigh | Where-Object {
        $_.IPAddress -like 'fe80::*' -and
        $_.LinkLayerAddress -match '^[0-9A-Fa-f]{2}(-[0-9A-Fa-f]{2}){5}$' -and
        ([string]$_.LinkLayerAddress).ToUpper() -ne $own -and
        [string]$_.State -notin @('Unreachable', 'Incomplete')
    })
    $eui = @($cand | Where-Object { Test-MacIsEui64Neighbor ([string]$_.IPAddress) ([string]$_.LinkLayerAddress) })
    if ($eui.Count -gt 0) { $cand = $eui }
    $reach = @($cand | Where-Object { [string]$_.State -eq 'Reachable' })
    if ($reach.Count -gt 0) { $cand = $reach }

    $macs = @($cand | ForEach-Object { ([string]$_.LinkLayerAddress).ToUpper() } | Select-Object -Unique)
    if ($macs.Count -gt 0) {
        Write-PanelLog ("IPv6 邻居发现 MAC: {0}" -f ($macs -join ', '))
        return $macs[0]
    }
    if ($script:Config.mac) {
        $cm = ConvertTo-MacHyphen $script:Config.mac
        if ($cm) {
            Write-PanelLog ("IPv6 邻居未发现，使用缓存 MAC: $cm")
            return $cm
        }
    }
    return $null
}

function Get-CandidateIPs {
    param([int]$IfIndex)
    $c = @()
    if ($script:UI -and $script:IpBox -and $script:IpBox.Text.Trim()) { $c += $script:IpBox.Text.Trim() }
    if ($script:Config.ip) { $c += $script:Config.ip }
    $c += @('192.168.10.1', '192.168.1.1', '192.168.100.1', '192.168.2.1', '192.168.50.1', '192.168.31.1', '10.0.0.1', '172.16.0.1', '192.168.8.1', '192.168.254.1')
    $other0 = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -like '192.168.0.*' -and $_.InterfaceIndex -ne $IfIndex })
    if ($other0.Count -eq 0) { $c += '192.168.0.1' }
    return @($c | Where-Object { $_ -match '^(?:\d{1,3}\.){3}\d{1,3}$' } | Select-Object -Unique)
}

function Wait-AddressPreferred {
    param([int]$IfIndex, [string]$IpAddress, [int]$TimeoutMs = 4000)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
        $a = Get-NetIPAddress -InterfaceIndex $IfIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -eq $IpAddress } | Select-Object -First 1
        if ($a -and [string]$a.AddressState -eq 'Preferred') { return $true }
        if ($a -and [string]$a.AddressState -eq 'Duplicate') { return $false }
        Start-Sleep -Milliseconds 250
    }
    return $false
}

function Remove-PanelAddress {
    param([int]$IfIndex, [string]$IpAddress)
    try {
        Get-NetIPAddress -InterfaceIndex $IfIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -eq $IpAddress -and $_.PrefixOrigin -eq 'Manual' } | Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
    } catch { }
}

function Test-CandidateIP {
    param([int]$IfIndex, [string]$Candidate, [string]$MacHyphen)
    $oct = $Candidate.Split('.')
    if ($oct.Count -ne 4) { return $null }
    $localIp = '{0}.{1}.{2}.100' -f $oct[0], $oct[1], $oct[2]
    Write-PanelLog "尝试 $Candidate ..."

    $existing = @(Get-NetIPAddress -InterfaceIndex $IfIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -eq $localIp })
    $addedIp = $false
    if ($existing.Count -eq 0) {
        try {
            New-NetIPAddress -InterfaceIndex $IfIndex -IPAddress $localIp -PrefixLength 24 -ErrorAction Stop | Out-Null
            $addedIp = $true
        } catch {
            Write-PanelLog "  无法添加临时地址 $localIp : $($_.Exception.Message)"
            return $null
        }
        if (-not (Wait-AddressPreferred $IfIndex $localIp 4500)) {
            Write-PanelLog "  临时地址 $localIp 未进入 Preferred/DAD 失败"
            if ($addedIp) { Remove-PanelAddress $IfIndex $localIp }
            return $null
        }
    }

    $nbExisting = Get-NetNeighbor -InterfaceIndex $IfIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -eq $Candidate }
    $neighborAdded = $false
    if (-not $nbExisting -or [string]$nbExisting.State -ne 'Permanent' -or ([string]$nbExisting.LinkLayerAddress).ToUpper() -ne $MacHyphen) {
        try {
            New-NetNeighbor -InterfaceIndex $IfIndex -IPAddress $Candidate -LinkLayerAddress $MacHyphen -State Permanent -ErrorAction Stop | Out-Null
            $neighborAdded = $true
        } catch {
            Write-PanelLog "  无法写入静态邻居: $($_.Exception.Message)"
            if ($addedIp) { Remove-PanelAddress $IfIndex $localIp }
            return $null
        }
    }

    $ok = $false
    try {
        $resp = Invoke-WebRequest -Uri ("http://{0}/html/login_CM.html" -f $Candidate) -UseBasicParsing -TimeoutSec 3 -ErrorAction Stop
        if ($resp.StatusCode -eq 200 -and $resp.Content -match '中国移动|HG6145|login_CM') { $ok = $true; Write-PanelLog "  HTTP 200，确认为光猫：$Candidate" }
    } catch { }
    if ($ok) {
        return [pscustomobject]@{ IP=$Candidate; LocalIP=$localIp; AddedIP=$addedIp; AddedNeighbor=$neighborAdded }
    }

    Write-PanelLog "  非光猫或连接超时"
    if ($neighborAdded) { Remove-NetNeighbor -InterfaceIndex $IfIndex -IPAddress $Candidate -Confirm:$false -ErrorAction SilentlyContinue }
    if ($addedIp) { Remove-PanelAddress $IfIndex $localIp }
    return $null
}

function Invoke-Helper {
    param([string]$IP, [string]$Mac)
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('modem-helper-' + [Guid]::NewGuid().ToString('N'))
    $outFile = $tmp + '.out.txt'
    $errFile = $tmp + '.err.txt'
    $argList = @('-ip', $IP, '-mac', $Mac)
    $p = Start-Process -FilePath $script:HelperExe -ArgumentList $argList -RedirectStandardOutput $outFile -RedirectStandardError $errFile -WindowStyle Hidden -PassThru
    if (-not $p.WaitForExit(45000)) {
        try { $p.Kill() } catch { }
        throw 'helper 执行超时（45 秒）'
    }
    $stdout = ''
    $stderr = ''
    if (Test-Path -LiteralPath $outFile) { $stdout = Get-Content -LiteralPath $outFile -Raw -Encoding UTF8 -ErrorAction SilentlyContinue }
    if (Test-Path -LiteralPath $errFile) { $stderr = Get-Content -LiteralPath $errFile -Raw -Encoding UTF8 -ErrorAction SilentlyContinue }
    Remove-Item -LiteralPath $outFile, $errFile -Force -ErrorAction SilentlyContinue
    $exitCode = $null
    try { $exitCode = $p.ExitCode } catch { }
    return [pscustomobject]@{ ExitCode=$exitCode; StdOut=[string]$stdout; StdErr=[string]$stderr }
}

function Invoke-OneClick {
    if (-not (Test-Admin)) { return [pscustomobject]@{ Ok=$false; Message='需要管理员权限' } }
    if (-not (Test-Path -LiteralPath $script:HelperExe)) { return [pscustomobject]@{ Ok=$false; Message="缺少 helper：$($script:HelperExe)" } }

    $adapter = Get-SelectedAdapter
    if (-not $adapter) {
        Write-PanelLog '未找到已连接的以太网卡。请确认网线直接插在光猫上，且有线网卡已启用。'
        return [pscustomobject]@{ Ok=$false; Message='未找到已连接的以太网卡' }
    }
    $ifIndex = [int]$adapter.InterfaceIndex
    Write-PanelLog ("使用网卡：{0} (ifIndex={1}, {2})" -f $adapter.Name, $ifIndex, $adapter.LinkSpeed)
    Save-NetworkBaseline $ifIndex

    $mac = Find-ModemMac $ifIndex
    if (-not $mac -and $script:UI -and $script:MacBox -and $script:MacBox.Text.Trim()) {
        $mac = ConvertTo-MacHyphen $script:MacBox.Text.Trim()
    }
    if (-not $mac) {
        Write-PanelLog '自动获取 MAC 失败（IPv6 邻居未发现）。请手动填写光猫背面的 MAC。'
        return [pscustomobject]@{ Ok=$false; Message='无法自动获取光猫 MAC' }
    }
    if ($script:MacBox) { $script:MacBox.Text = $mac }
    Write-PanelLog "光猫 MAC：$mac"

    $candidates = Get-CandidateIPs $ifIndex
    $found = $null
    foreach ($cand in $candidates) {
        $found = Test-CandidateIP $ifIndex $cand $mac
        if ($found) { break }
    }
    if (-not $found) {
        Write-PanelLog '未找到光猫管理地址。'
        return [pscustomobject]@{ Ok=$false; Message='未找到光猫管理地址' }
    }
    if ($script:IpBox) { $script:IpBox.Text = $found.IP }
    $script:Config.mac = $mac
    $script:Config.ip = $found.IP
    $script:Config.ifIndex = $ifIndex
    $script:Config.localIps = @($found.LocalIP)
    $script:Config.neighborIps = @($found.IP)
    Save-PanelConfig

    Write-PanelLog "光猫地址：$($found.IP)（本机临时地址 $($found.LocalIP)/24，静态邻居已设置）"
    Write-PanelLog '调用 modem-superpass.exe 读取超管账号/密码...'
    $helper = Invoke-Helper $found.IP $mac
    $helperOut = if ($null -ne $helper.StdOut) { [string]$helper.StdOut } else { '' }
    $helperErr = if ($null -ne $helper.StdErr) { [string]$helper.StdErr } else { '' }
    foreach ($line in ($helperOut -split "`r?`n")) {
        if ($line.Trim()) { Write-PanelLog ("  " + $line.Trim()) }
    }
    if ($helperErr.Trim()) { Write-PanelLog ("stderr: " + $helperErr.Trim()) }
    $account = ''
    $password = ''
    foreach ($line in ($helperOut -split "`r?`n")) {
        if ($line -match '^超管账号[:：]\s*(.+)$') { $account = $Matches[1].Trim() }
        elseif ($line -match '^超管密码[:：]\s*(.+)$') { $password = $Matches[1].Trim() }
    }
    if (-not $account -or -not $password) {
        return [pscustomobject]@{ Ok=$false; Message="helper 输出中没有找到账号或密码（exit=$($helper.ExitCode)）" }
    }
    return [pscustomobject]@{ Ok=$true; IP=$found.IP; MAC=$mac; LocalIP=$found.LocalIP; Account=$account; Password=$password; Message='成功' }
}

function Open-ModemPage {
    param([string]$IP, [string]$Account, [string]$Password)
    $url = "http://{0}/html/login_CM.html" -f $IP
    if ($script:AutofillExe -and (Test-Path -LiteralPath $script:AutofillExe)) {
        try {
            $psi = New-Object System.Diagnostics.ProcessStartInfo
            $psi.FileName = $script:AutofillExe
            $psi.Arguments = "--url $url"
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow = $true
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true
            $psi.EnvironmentVariables['MODEM_AUTOFILL_ACCOUNT'] = $Account
            $psi.EnvironmentVariables['MODEM_AUTOFILL_PASSWORD'] = $Password
            $p = [System.Diagnostics.Process]::Start($psi)
            if (-not $p.WaitForExit(70000)) {
                try { $p.Kill() } catch { }
                throw '自动填充浏览器超时'
            }
            $out = if ($null -ne $p.StandardOutput) { [string]$p.StandardOutput.ReadToEnd() } else { '' }
            $err = if ($null -ne $p.StandardError) { [string]$p.StandardError.ReadToEnd() } else { '' }
            if ($p.ExitCode -eq 0 -and $out -match 'FILLED') {
                Write-PanelLog '已打开登录页，并自动填充超管账号和密码；在浏览器中点击「登录」即可。'
                return $true
            }
            Write-PanelLog ("自动填充失败：" + $err.Trim())
        } catch {
            Write-PanelLog ("自动填充异常：" + $_.Exception.Message)
        }
    } else {
        Write-PanelLog '未找到 modem-autofill.exe，改为用默认浏览器打开登录页。'
    }
    try {
        Start-Process $url | Out-Null
        Write-PanelLog '已用默认浏览器打开登录页（需手动粘贴超管账号和密码）。'
    } catch {
        Write-PanelLog ("打开浏览器失败：" + $_.Exception.Message)
    }
    return $false
}

function Invoke-NetworkCleanup {
    if (-not (Test-Admin)) { Write-PanelLog '需要管理员权限'; return $false }
    $adapter = $null
    if ($script:Config.ifIndex) {
        $adapter = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.InterfaceIndex -eq $script:Config.ifIndex } | Select-Object -First 1
    }
    if (-not $adapter) { $adapter = Get-DirectAdapter }
    if (-not $adapter) { Write-PanelLog '未找到有线网卡'; return $false }
    $ifIndex = [int]$adapter.InterfaceIndex

    foreach ($ip in @($script:Config.localIps)) {
        if ($ip) {
            try {
                Get-NetIPAddress -InterfaceIndex $ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -eq $ip -and $_.PrefixOrigin -eq 'Manual' } | Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
            } catch { }
        }
    }
    foreach ($ip in @($script:Config.neighborIps)) {
        if ($ip) { Remove-NetNeighbor -InterfaceIndex $ifIndex -IPAddress $ip -Confirm:$false -ErrorAction SilentlyContinue }
    }
    if ($script:Config.ip) {
        Remove-NetNeighbor -InterfaceIndex $ifIndex -IPAddress $script:Config.ip -Confirm:$false -ErrorAction SilentlyContinue
    }

    if ($script:Config.baselineCaptured -and -not $script:Config.baselineDhcp) {
        foreach ($cidr in @($script:Config.baselineAddresses)) {
            if (-not $cidr) { continue }
            $parts = $cidr -split '/'
            if ($parts.Count -ne 2) { continue }
            $ip = $parts[0]
            $pref = [int]$parts[1]
            $existsIp = Get-NetIPAddress -InterfaceIndex $ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
                Where-Object { $_.IPAddress -eq $ip -and [int]$_.PrefixLength -eq $pref } | Select-Object -First 1
            if (-not $existsIp) {
                try { New-NetIPAddress -InterfaceIndex $ifIndex -IPAddress $ip -PrefixLength $pref -ErrorAction Stop | Out-Null }
                catch { Write-PanelLog "恢复静态地址失败 $cidr : $($_.Exception.Message)" }
            }
        }
        if ($script:Config.baselineGateway) {
            $gwNow = Get-NetRoute -InterfaceIndex $ifIndex -AddressFamily IPv4 -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | Select-Object -First 1
            if (-not $gwNow) {
                try {
                    New-NetRoute -InterfaceIndex $ifIndex -DestinationPrefix '0.0.0.0/0' -NextHop $script:Config.baselineGateway -RouteMetric ([int]$script:Config.baselineGatewayMetric) -ErrorAction Stop | Out-Null
                } catch { Write-PanelLog "恢复网关失败: $($_.Exception.Message)" }
            }
        }
        Write-PanelLog '已恢复进入前的静态 IP 配置。'
    } else {
        try { & netsh.exe interface ipv4 set address name="$($adapter.Name)" source=dhcp | Out-Null } catch { }
        Write-PanelLog '已恢复 DHCP 配置。'
    }

    if ($script:Config.baselineMetric4 -gt 0) {
        try { Set-NetIPInterface -InterfaceIndex $ifIndex -InterfaceMetric ([int]$script:Config.baselineMetric4) -AddressFamily IPv4 -ErrorAction Stop } catch { }
    }
    if ($script:Config.baselineCaptured) {
        $dns = @($script:Config.baselineDns4 | Where-Object { $_ })
        try {
            if ($dns.Count -gt 0) { Set-DnsClientServerAddress -InterfaceIndex $ifIndex -ServerAddresses $dns -ErrorAction Stop }
            else { Set-DnsClientServerAddress -InterfaceIndex $ifIndex -ResetServerAddresses -ErrorAction Stop }
        } catch { Write-PanelLog "恢复 DNS 失败: $($_.Exception.Message)" }
    }

    $script:Config.localIps = @()
    $script:Config.neighborIps = @()
    $script:Config.inManagement = $false
    $script:Config.baselineCaptured = $false
    $script:Config.baselineDhcp = $true
    $script:Config.baselineAddresses = @()
    $script:Config.baselineGateway = ''
    $script:Config.baselineGatewayMetric = 0
    $script:Config.baselineMetric4 = 0
    $script:Config.baselineDns4 = @()
    Save-PanelConfig
    Write-PanelLog "已退出管理：移除了临时 IP/静态邻居，并恢复进入前的网络配置。"
    return $true
}

if ($CleanupOnly) {
    $ok = Invoke-NetworkCleanup
    if (-not $ok) { exit 1 }
    exit 0
}

if ($AutoRun) {
    $result = Invoke-OneClick
    if (-not $result.Ok) {
        Write-Output ("RESULT FAIL: " + $result.Message)
        exit 1
    }
    Write-Output ("RESULT OK ip={0} mac={1} account={2} password={3} localIp={4}" -f $result.IP, $result.MAC, $result.Account, $result.Password, $result.LocalIP)
    exit 0
}

# GUI
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()
$form = New-Object System.Windows.Forms.Form
$form.Text = '光猫超管一键面板'
$form.ClientSize = New-Object System.Drawing.Size(860, 650)
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedDialog'
$form.MaximizeBox = $false
$form.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 10)
$form.BackColor = [System.Drawing.Color]::FromArgb(246, 248, 251)

$title = New-Object System.Windows.Forms.Label
$title.Text = '光猫超管一键面板'
$title.Location = New-Object System.Drawing.Point(20, 14)
$title.Size = New-Object System.Drawing.Size(820, 36)
$title.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 18, [System.Drawing.FontStyle]::Bold)
$title.ForeColor = [System.Drawing.Color]::FromArgb(26, 67, 117)
$form.Controls.Add($title)

$desc = New-Object System.Windows.Forms.Label
$desc.Text = '把网线直接插到光猫：点「进入管理」自动设置 IP、读取超管密码并自动填充登录页；点「退出管理」恢复进入前的 DHCP/静态 IP。'
$desc.Location = New-Object System.Drawing.Point(24, 55)
$desc.Size = New-Object System.Drawing.Size(810, 28)
$desc.ForeColor = [System.Drawing.Color]::FromArgb(70, 80, 95)
$form.Controls.Add($desc)

$lblAdapter = New-Object System.Windows.Forms.Label
$lblAdapter.Text = '网卡'
$lblAdapter.Location = New-Object System.Drawing.Point(24, 100)
$lblAdapter.Size = New-Object System.Drawing.Size(70, 24)
$form.Controls.Add($lblAdapter)
$script:AdapterCombo = New-Object System.Windows.Forms.ComboBox
$script:AdapterCombo.Location = New-Object System.Drawing.Point(98, 97)
$script:AdapterCombo.Size = New-Object System.Drawing.Size(300, 28)
$script:AdapterCombo.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
$script:AdapterCombo.DropDownWidth = 520
$script:AdapterCombo.MaxDropDownItems = 12
$form.Controls.Add($script:AdapterCombo)

$lblMac = New-Object System.Windows.Forms.Label
$lblMac.Text = 'MAC'
$lblMac.Location = New-Object System.Drawing.Point(430, 100)
$lblMac.Size = New-Object System.Drawing.Size(50, 24)
$form.Controls.Add($lblMac)
$script:MacBox = New-Object System.Windows.Forms.TextBox
$script:MacBox.Location = New-Object System.Drawing.Point(490, 97)
$script:MacBox.Size = New-Object System.Drawing.Size(320, 28)
$script:MacBox.Text = $script:Config.mac
$form.Controls.Add($script:MacBox)

$lblIp = New-Object System.Windows.Forms.Label
$lblIp.Text = '光猫 IP'
$lblIp.Location = New-Object System.Drawing.Point(24, 136)
$lblIp.Size = New-Object System.Drawing.Size(70, 24)
$form.Controls.Add($lblIp)
$script:IpBox = New-Object System.Windows.Forms.TextBox
$script:IpBox.Location = New-Object System.Drawing.Point(98, 133)
$script:IpBox.Size = New-Object System.Drawing.Size(300, 28)
$script:IpBox.Text = $script:Config.ip
$form.Controls.Add($script:IpBox)

$btnGo = New-Object System.Windows.Forms.Button
$btnGo.Text = '进入管理'
$btnGo.Location = New-Object System.Drawing.Point(24, 176)
$btnGo.Size = New-Object System.Drawing.Size(240, 44)
$btnGo.BackColor = [System.Drawing.Color]::FromArgb(52, 120, 200)
$btnGo.ForeColor = [System.Drawing.Color]::White
$btnGo.FlatStyle = 'Flat'
$btnGo.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 11, [System.Drawing.FontStyle]::Bold)
$form.Controls.Add($btnGo)

$btnClean = New-Object System.Windows.Forms.Button
$btnClean.Text = '退出管理'
$btnClean.Location = New-Object System.Drawing.Point(280, 176)
$btnClean.Size = New-Object System.Drawing.Size(240, 44)
$form.Controls.Add($btnClean)

$btnCopy = New-Object System.Windows.Forms.Button
$btnCopy.Text = '复制密码'
$btnCopy.Location = New-Object System.Drawing.Point(540, 176)
$btnCopy.Size = New-Object System.Drawing.Size(150, 44)
$btnCopy.Enabled = $false
$form.Controls.Add($btnCopy)

$grp = New-Object System.Windows.Forms.GroupBox
$grp.Text = '结果'
$grp.Location = New-Object System.Drawing.Point(24, 234)
$grp.Size = New-Object System.Drawing.Size(810, 118)
$form.Controls.Add($grp)

$lblAcc = New-Object System.Windows.Forms.Label
$lblAcc.Text = '超管账号'
$lblAcc.Location = New-Object System.Drawing.Point(20, 36)
$lblAcc.Size = New-Object System.Drawing.Size(90, 24)
$grp.Controls.Add($lblAcc)
$script:AccountBox = New-Object System.Windows.Forms.TextBox
$script:AccountBox.Location = New-Object System.Drawing.Point(115, 33)
$script:AccountBox.Size = New-Object System.Drawing.Size(240, 28)
$script:AccountBox.ReadOnly = $true
$grp.Controls.Add($script:AccountBox)

$lblPwd = New-Object System.Windows.Forms.Label
$lblPwd.Text = '超管密码'
$lblPwd.Location = New-Object System.Drawing.Point(400, 36)
$lblPwd.Size = New-Object System.Drawing.Size(90, 24)
$grp.Controls.Add($lblPwd)
$script:PasswordBox = New-Object System.Windows.Forms.TextBox
$script:PasswordBox.Location = New-Object System.Drawing.Point(495, 33)
$script:PasswordBox.Size = New-Object System.Drawing.Size(280, 28)
$script:PasswordBox.ReadOnly = $true
$script:PasswordBox.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 11, [System.Drawing.FontStyle]::Bold)
$grp.Controls.Add($script:PasswordBox)

$script:StatusLabel = New-Object System.Windows.Forms.Label
$script:StatusLabel.Text = '准备就绪'
$script:StatusLabel.Location = New-Object System.Drawing.Point(24, 364)
$script:StatusLabel.Size = New-Object System.Drawing.Size(810, 26)
$form.Controls.Add($script:StatusLabel)

$lblLog = New-Object System.Windows.Forms.Label
$lblLog.Text = '日志'
$lblLog.Location = New-Object System.Drawing.Point(24, 398)
$lblLog.Size = New-Object System.Drawing.Size(50, 24)
$form.Controls.Add($lblLog)
$script:LogBox = New-Object System.Windows.Forms.TextBox
$script:LogBox.Location = New-Object System.Drawing.Point(24, 426)
$script:LogBox.Size = New-Object System.Drawing.Size(810, 204)
$script:LogBox.Multiline = $true
$script:LogBox.ReadOnly = $true
$script:LogBox.ScrollBars = 'Vertical'
$script:LogBox.Font = New-Object System.Drawing.Font('Consolas', 9)
$script:LogBox.BackColor = [System.Drawing.Color]::FromArgb(250, 252, 255)
$form.Controls.Add($script:LogBox)

$script:UI = $true
$script:LogBox.AppendText("把网线直接插到光猫，然后点击「进入管理」。`r`n")

$btnGo.Add_Click({
    $btnGo.Enabled = $false
    $btnClean.Enabled = $false
    $script:StatusLabel.ForeColor = [System.Drawing.Color]::FromArgb(40, 90, 150)
    $script:StatusLabel.Text = '正在检测光猫...'
    [System.Windows.Forms.Application]::DoEvents()
    try {
        $script:LogBox.Clear()
        Update-AdapterList
        $res = Invoke-OneClick
        if ($res.Ok) {
            $script:AccountBox.Text = $res.Account
            $script:PasswordBox.Text = $res.Password
            $script:IpBox.Text = $res.IP
            $script:MacBox.Text = $res.MAC
            $script:LastResult = $res
            $btnCopy.Enabled = $true
            $script:StatusLabel.ForeColor = [System.Drawing.Color]::FromArgb(0, 100, 0)
            $script:StatusLabel.Text = '已进入管理：自动设置了光猫直连 IP、读取并填充了超管账号密码，正在打开登录页...'
            [System.Windows.Forms.Application]::DoEvents()
            $filled = Open-ModemPage -IP $res.IP -Account $res.Account -Password $res.Password
            if ($filled) {
                $script:StatusLabel.Text = '已进入管理：已自动填充超管账号密码并打开登录页，点击「登录」即可；退出时点「退出管理」恢复网络。'
            } else {
                $script:StatusLabel.Text = '已进入管理：已自动设置直连 IP；未能在浏览器自动填充时，请手动粘贴账号密码。退出时点「退出管理」恢复网络。'
            }
        } else {
            $script:StatusLabel.ForeColor = [System.Drawing.Color]::FromArgb(170, 40, 40)
            $script:StatusLabel.Text = '失败：' + $res.Message
        }
    } catch {
        $script:StatusLabel.ForeColor = [System.Drawing.Color]::FromArgb(170, 40, 40)
        $script:StatusLabel.Text = '异常：' + $_.Exception.Message
        Write-PanelLog ('异常：' + $_.Exception.Message)
    } finally {
        $btnGo.Enabled = $true
        $btnClean.Enabled = $true
        [System.Windows.Forms.Application]::DoEvents()
    }
})

$btnClean.Add_Click({
    if ([System.Windows.Forms.MessageBox]::Show('退出管理：删除临时 IP/静态邻居，并恢复进入前的 DHCP 或静态 IP 配置？', '确认', 'YesNo', 'Question') -ne [System.Windows.Forms.DialogResult]::Yes) { return }
    $btnClean.Enabled = $false
    try {
        [void](Invoke-NetworkCleanup)
        $script:StatusLabel.ForeColor = [System.Drawing.Color]::FromArgb(40, 90, 150)
        $script:StatusLabel.Text = '已退出管理：进入前的网络配置已恢复。下次使用时再点「进入管理」。'
        $btnCopy.Enabled = $false
    } catch {
        $script:StatusLabel.ForeColor = [System.Drawing.Color]::FromArgb(170, 40, 40)
        $script:StatusLabel.Text = '清理失败：' + $_.Exception.Message
        Write-PanelLog ('清理失败：' + $_.Exception.Message)
    } finally {
        $btnClean.Enabled = $true
        [System.Windows.Forms.Application]::DoEvents()
    }
})

$btnCopy.Add_Click({
    if ($script:PasswordBox.Text) {
        try { Set-Clipboard -Value $script:PasswordBox.Text } catch { [System.Windows.Forms.Clipboard]::SetText($script:PasswordBox.Text) }
        $script:StatusLabel.ForeColor = [System.Drawing.Color]::FromArgb(0, 100, 0)
        $script:StatusLabel.Text = '密码已复制到剪贴板。'
    }
})

# Auto-populate the local adapter list at startup (read-only dropdown)
try { Update-AdapterList } catch { }

[void]$form.ShowDialog()
