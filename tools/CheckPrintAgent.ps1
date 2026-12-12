param([string]$Mode = '')   # client = เครื่องปริ้น, host = เครื่อง HOST (ตัวติดตั้งส่งมาให้ ไม่ต้องถาม)
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}
$ErrorActionPreference = 'Continue'

# ตรวจการเชื่อมต่อ Print Agent (port 3001) <-> เครื่อง HOST (Queue Server port 3000)
# - รันที่ "เครื่องปริ้น" (ที่ติดตั้ง Print Agent)  : ตรวจโปรแกรม, Firewall, เครือข่าย และแก้กฎ Firewall ให้
# - รันที่ "เครื่อง HOST" (ที่ติดตั้ง Queue Server) : ลองต่อไปที่ Print Agent ของเครื่องปริ้น แล้วบอกว่าติดตรงไหน
# ไม่แก้ไขข้อมูลคิว/ฐานข้อมูลใด ๆ — แก้เฉพาะกฎ Firewall ของ port 3001 บนเครื่องปริ้นเท่านั้น

$logDir = $PSScriptRoot
try { [IO.File]::AppendAllText((Join-Path $logDir 'CheckLog.txt'), '') } catch { $logDir = [Environment]::GetFolderPath('Desktop') }
$logPath = Join-Path $logDir 'CheckLog.txt'
$problems = New-Object System.Collections.ArrayList

function Log($msg) {
    $line = "[{0}] {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $msg
    Write-Host $line
    Add-Content -Path $logPath -Value $line -Encoding UTF8
}
function Bad($msg) { Log "  [X] $msg"; [void]$problems.Add($msg) }
function Good($msg) { Log "  [OK] $msg" }

function Test-Tcp($ip, $port, $ms = 3000) {
    $c = New-Object System.Net.Sockets.TcpClient
    try {
        $ar = $c.BeginConnect($ip, $port, $null, $null)
        if (-not $ar.AsyncWaitHandle.WaitOne($ms)) { return 'timeout' }
        $c.EndConnect($ar); return 'ok'
    } catch {
        $m = $_.Exception.InnerException; if (-not $m) { $m = $_.Exception }
        if ($m.Message -match 'refused|ปฏิเสธ|actively') { return 'refused' }
        return $m.Message
    } finally { $c.Close() }
}
function Get-Http($url, $ms = 5000) {
    try {
        $r = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec ([math]::Ceiling($ms / 1000))
        return @{ status = [int]$r.StatusCode; body = $r.Content }
    } catch {
        $resp = $_.Exception.Response
        if ($resp) {
            $body = ''
            try { $body = (New-Object IO.StreamReader($resp.GetResponseStream())).ReadToEnd() } catch {}
            return @{ status = [int]$resp.StatusCode; body = $body }
        }
        return @{ status = 0; body = $_.Exception.Message }
    }
}
function Get-MyIPv4 {
    Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' }
}
# เหมือน allowedFrom() ใน print-agent.js: รับจาก 10.x, 172.16-31.x, 192.168.x หรือ 2 ชุดแรกเหมือน IP ของเครื่องนี้
function Agent-Accepts($hostIp) {
    if ($hostIp -notmatch '^(\d+)\.(\d+)\.\d+\.\d+$') { return $false }
    $a = [int]$Matches[1]; $b = [int]$Matches[2]
    if ($a -eq 127 -or $a -eq 10 -or ($a -eq 192 -and $b -eq 168) -or ($a -eq 172 -and $b -ge 16 -and $b -le 31)) { return $true }
    foreach ($ip in Get-MyIPv4) { if (($ip.IPAddress.Split('.')[0..1] -join '.') -eq "$a.$b") { return $true } }
    return $false
}
function Show-IPs {
    foreach ($ip in Get-MyIPv4) {
        $prof = Get-NetConnectionProfile -InterfaceIndex $ip.InterfaceIndex -ErrorAction SilentlyContinue
        $cat = if ($prof) { $prof.NetworkCategory } else { '-' }
        Log ("  IP {0,-16} การ์ด: {1}  (เครือข่ายแบบ {2})" -f $ip.IPAddress, $ip.InterfaceAlias, $cat)
    }
}

# =====================================================================
function Check-Client {
    Log "=== ตรวจเครื่องปริ้น (เครื่องที่ติดตั้ง Print Agent) ==="
    Log "ชื่อเครื่อง: $env:COMPUTERNAME"
    Show-IPs

    # ---- 1. โปรแกรม Print Agent ทำงานอยู่ไหม ----
    Log "-- 1. โปรแกรม Print Agent --"
    $procs = Get-Process QueuePrintAgent -ErrorAction SilentlyContinue
    if ($procs) { Good "QueuePrintAgent.exe เปิดอยู่ (PID $($procs.Id -join ', '))" }
    $listen = Get-NetTCPConnection -LocalPort 3001 -State Listen -ErrorAction SilentlyContinue
    if (-not $listen) {
        Bad "ไม่มีโปรแกรมรอรับที่ port 3001 — Print Agent ไม่ได้เปิด: ดับเบิลคลิกไอคอน 'Queue Print Agent' บนเดสก์ท็อป แล้วรันตัวตรวจนี้ใหม่"
    } else {
        $addrs = ($listen | ForEach-Object { $_.LocalAddress }) -join ', '
        $owner = (Get-Process -Id $listen[0].OwningProcess -ErrorAction SilentlyContinue).ProcessName
        Log "  port 3001 เปิดโดยโปรแกรม: $owner  ที่ $addrs"
        if ($addrs -notmatch '0\.0\.0\.0|::') {
            Bad "Print Agent รับเฉพาะในเครื่อง ($addrs) — เป็นรุ่นเก่า เครื่อง HOST ส่งงานมาไม่ได้: ติดตั้ง QueuePrintAgent_Setup รุ่นล่าสุดทับ"
        } else { Good "รับการเชื่อมต่อจากเครื่องอื่นได้ (0.0.0.0)" }
        if ($owner -and $owner -ne 'QueuePrintAgent' -and $owner -ne 'node') {
            Bad "port 3001 ถูกโปรแกรมอื่น ($owner) ใช้อยู่ ไม่ใช่ Print Agent"
        }
        $p = Get-Http 'http://127.0.0.1:3001/ping'
        if ($p.status -eq 200) { Good "ทดสอบ http://localhost:3001/ping ตอบปกติ" }
        else { Bad "ทดสอบ http://localhost:3001/ping ไม่ตอบ ($($p.status) $($p.body))" }
    }

    # ---- 2. Windows Firewall ----
    Log "-- 2. Windows Firewall --"
    $active = Get-NetConnectionProfile -ErrorAction SilentlyContinue | ForEach-Object { "$($_.NetworkCategory)" }
    foreach ($fp in Get-NetFirewallProfile -PolicyStore ActiveStore -ErrorAction SilentlyContinue) {
        $inUse = $active -contains $fp.Name -or ($fp.Name -eq 'Domain' -and $active -contains 'DomainAuthenticated')
        $tag = if ($inUse) { ' <- ใช้อยู่' } else { '' }
        Log ("  โปรไฟล์ {0,-8} เปิด={1}  รับขาเข้าตามกฎ={2}  ใช้กฎในเครื่อง={3}{4}" -f $fp.Name, $fp.Enabled, $fp.AllowInboundRules, $fp.AllowLocalFirewallRules, $tag)
        if ($inUse -and $fp.Enabled -eq 'True') {
            if ($fp.AllowInboundRules -eq 'False') {
                Bad "โปรไฟล์ $($fp.Name) ตั้ง 'บล็อกการเชื่อมต่อขาเข้าทั้งหมด' ไว้ — กฎเปิด port 3001 จะไม่มีผล: ปิดตัวเลือกนี้ หรือเปลี่ยนเครือข่ายเป็น Private"
            }
            if ($fp.AllowLocalFirewallRules -eq 'False') {
                Bad "โปรไฟล์ $($fp.Name) ถูก Group Policy (โดเมน) สั่งไม่ให้ใช้กฎที่สร้างในเครื่อง — ต้องให้ผู้ดูแลโดเมน/AD เปิด TCP 3001 ขาเข้าให้ทาง GPO"
            }
        }
    }

    $rule = Get-NetFirewallRule -DisplayName 'Queue Print Agent 3001' -ErrorAction SilentlyContinue
    if (-not $rule) { Bad "ไม่มีกฎ Firewall 'Queue Print Agent 3001'" }
    else {
        foreach ($r in $rule) { Log "  กฎ 'Queue Print Agent 3001': เปิดใช้=$($r.Enabled) action=$($r.Action) โปรไฟล์=$($r.Profile)" }
        if (-not ($rule | Where-Object { $_.Enabled -eq 'True' -and $_.Action -eq 'Allow' })) { Bad "กฎ 'Queue Print Agent 3001' ปิดอยู่หรือไม่ใช่ Allow" }
    }
    # กฎ "บล็อก" ที่เกี่ยวกับ Print Agent (เกิดจากกด Cancel ที่หน้าต่าง Firewall) หรือ port 3001
    $blocks = @()
    foreach ($r in Get-NetFirewallRule -Direction Inbound -Action Block -Enabled True -ErrorAction SilentlyContinue) {
        $app = ($r | Get-NetFirewallApplicationFilter -ErrorAction SilentlyContinue).Program
        $port = ($r | Get-NetFirewallPortFilter -ErrorAction SilentlyContinue).LocalPort
        if ($app -match 'QueuePrintAgent|node\.exe' -or $port -contains '3001') { $blocks += $r; Log "  พบกฎบล็อก: '$($r.DisplayName)' โปรแกรม=$app port=$port" }
    }
    if ($blocks.Count) { Bad "มีกฎ Firewall ที่บล็อก Print Agent อยู่ $($blocks.Count) กฎ" }

    # ---- 3. Firewall/Antivirus ตัวอื่น ----
    try {
        $fw = Get-CimInstance -Namespace root/SecurityCenter2 -ClassName FirewallProduct -ErrorAction Stop | Select-Object -ExpandProperty displayName
        if ($fw) {
            Log "  พบ Firewall ของโปรแกรมอื่น: $($fw -join ', ')"
            Bad "เครื่องนี้มี Firewall ของ $($fw -join ', ') — ต้องเปิด TCP 3001 ขาเข้าในโปรแกรมนั้นด้วย (ตัวตรวจนี้แก้ให้ไม่ได้)"
        }
    } catch {}

    # ---- 4. แก้กฎ Windows Firewall ให้ (ต้องเป็นผู้ดูแลระบบ) ----
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    $needFix = (-not $rule) -or $blocks.Count -or -not ($rule | Where-Object { $_.Enabled -eq 'True' -and $_.Action -eq 'Allow' })
    if ($needFix) {
        if (-not $isAdmin) { Log "  (ไม่ได้รันแบบผู้ดูแลระบบ — แก้กฎ Firewall ไม่ได้ ให้รันผ่าน CheckPrintAgent.bat)" }
        else {
            Log "  กำลังแก้กฎ Firewall..."
            foreach ($b in $blocks) { Remove-NetFirewallRule -Name $b.Name -ErrorAction SilentlyContinue; Log "  ลบกฎบล็อก '$($b.DisplayName)' แล้ว" }
            & netsh.exe advfirewall firewall delete rule name="Queue Print Agent 3001" | Out-Null
            & netsh.exe advfirewall firewall add rule name="Queue Print Agent 3001" dir=in action=allow protocol=TCP localport=3001 profile=any | Out-Null
            if (Get-NetFirewallRule -DisplayName 'Queue Print Agent 3001' -ErrorAction SilentlyContinue) { Good "สร้างกฎเปิด TCP 3001 ขาเข้า (ทุกโปรไฟล์) แล้ว" }
            else { Bad "สร้างกฎ Firewall ไม่สำเร็จ" }
        }
    }

    # ---- 5. ทดสอบไปเครื่อง HOST ----
    Log "-- 3. ทดสอบไปเครื่อง HOST --"
    $hostIp = (Read-Host "พิมพ์ IP เครื่อง HOST (ที่เปิดระบบคิว เช่น 192.168.1.10) แล้วกด Enter — เว้นว่างเพื่อข้าม").Trim()
    if ($hostIp) {
        Log "  IP เครื่อง HOST: $hostIp"
        $t = Test-Tcp $hostIp 3000
        if ($t -eq 'ok') { Good "ต่อเครื่อง HOST port 3000 ได้" } else { Bad "ต่อเครื่อง HOST $hostIp port 3000 ไม่ได้ ($t)" }
        if (Agent-Accepts $hostIp) { Good "Print Agent ยอมรับคำสั่งจาก $hostIp" }
        else { Bad "Print Agent จะปฏิเสธคำสั่งจาก $hostIp (คนละเครือข่าย — 2 ชุดแรกของ IP ไม่ตรงกับเครื่องนี้ และไม่ใช่ IP ภายใน 10.x/172.16-31.x/192.168.x)" }
        $route = Find-NetRoute -RemoteIPAddress $hostIp -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress } | Select-Object -First 1
        if ($route) { Log "  เครื่องนี้ใช้ IP $($route.IPAddress) คุยกับ HOST — ให้ใช้ IP นี้ตอนตรวจจากเครื่อง HOST" }
    }
}

# =====================================================================
function Check-Host {
    Log "=== ตรวจจากเครื่อง HOST (เครื่องที่เปิดระบบคิว) ==="
    Log "ชื่อเครื่อง: $env:COMPUTERNAME"
    Show-IPs
    $ip = (Read-Host "พิมพ์ IP ของเครื่องปริ้น (เครื่องที่ติดตั้ง Print Agent) แล้วกด Enter").Trim()
    if (-not $ip) { Log "ไม่ได้ใส่ IP"; return }
    Log "  IP เครื่องปริ้น: $ip"

    $t = Test-Tcp $ip 3001
    switch ($t) {
        'ok'      { Good "ต่อ $ip port 3001 ได้" }
        'timeout' { Bad "ต่อ $ip port 3001 ไม่ได้ — ไม่ตอบภายใน 3 วินาที: Firewall ที่เครื่องปริ้นบล็อกอยู่ (หรือ IP ผิด/คนละวง) ให้รัน CheckPrintAgent.bat ที่เครื่องปริ้น" }
        'refused' { Bad "เครื่อง $ip ปฏิเสธ port 3001 — Print Agent ไม่ได้เปิด หรือเป็นรุ่นเก่าที่รับเฉพาะในเครื่อง" }
        default   { Bad "ต่อ $ip port 3001 ไม่ได้ ($t)" }
    }
    if ($t -eq 'ok') {
        $p = Get-Http "http://${ip}:3001/ping"
        if ($p.status -eq 200) { Good "Print Agent ตอบ: $($p.body)" }
        elseif ($p.status -eq 403) { Bad "Print Agent ปฏิเสธเครื่อง HOST (403): $($p.body) — IP ของ HOST อยู่คนละเครือข่ายกับเครื่องปริ้น ต้องแก้ที่ Print Agent ให้รับ IP นี้" }
        else { Bad "ถาม /ping แล้วได้ $($p.status): $($p.body)" }
    }

    # บรรทัด [agent-relay] ล่าสุดใน log ของ Queue Server — บอก IP ที่ HOST เห็นจริง และสาเหตุที่ส่งไม่ถึง
    $app = Split-Path -Parent $PSScriptRoot
    $logs = @('logs\service.log', 'logs\error.log', 'server.log') | ForEach-Object { Join-Path $app $_ } | Where-Object { Test-Path $_ }
    foreach ($f in $logs) {
        $lines = Get-Content $f -Tail 5000 -Encoding UTF8 -ErrorAction SilentlyContinue | Select-String 'agent-relay' | Select-Object -Last 15
        if ($lines) {
            Log "-- บรรทัด [agent-relay] ล่าสุดใน $f --"
            foreach ($l in $lines) { Log "  $($l.Line)" }
            $other = $lines | Where-Object { $_.Line -match '→ ([\d\.]+):3001' -and $Matches[1] -ne $ip } | ForEach-Object { $_.Line -replace '.*→ ([\d\.]+):3001.*', '$1' } | Select-Object -Unique
            if ($other) { Log "  หมายเหตุ: Queue Server เห็นเครื่องปริ้นเป็น IP $($other -join ', ') — ถ้าไม่ตรงกับ $ip แปลว่ามีอุปกรณ์คั่นกลาง (Proxy/NAT/VPN)" }
        }
    }
}

# =====================================================================
Log "=========================================="
Log "ตรวจการเชื่อมต่อ Print Agent <-> เครื่อง HOST"
Log "=========================================="
$installDir = Split-Path -Parent $PSScriptRoot
$isHost = (Test-Path (Join-Path $installDir 'QueueServer.exe')) -or (Test-Path (Join-Path $installDir 'server.js')) -or (Get-Service QueueSystem -ErrorAction SilentlyContinue)
if ($Mode -eq 'host') { $mode = '2' }
elseif ($Mode -eq 'client') { $mode = '1' }
else {
    $def = if ($isHost) { '2' } else { '1' }
    Write-Host ""
    Write-Host "  1 = เครื่องนี้คือ 'เครื่องปริ้น' (ติดตั้ง Print Agent)"
    Write-Host "  2 = เครื่องนี้คือ 'เครื่อง HOST' (เปิดระบบคิว)"
    $mode = (Read-Host "เลือก 1 หรือ 2 (กด Enter = $def)").Trim()
    if (-not $mode) { $mode = $def }
}
if ($mode -eq '2') { Check-Host } else { Check-Client }

Log "=========================================="
if ($problems.Count -eq 0) { Log "สรุป: ไม่พบปัญหา" }
else {
    Log "สรุป: พบ $($problems.Count) ปัญหา"
    $i = 0; foreach ($p in $problems) { $i++; Log "  $i. $p" }
}
Log "ผลการตรวจบันทึกไว้ที่: $logPath (ส่งไฟล์นี้ให้ทีมงานได้)"
Log "=========================================="
