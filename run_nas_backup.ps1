# =====================================================================
# run_nas_backup.ps1  -  PC(Windows)에서 실행하는 NAS 설정 백업 도구
# version: v1.1.2 (2026-12-14)
#   1) nas_backup.sh 를 NAS의 /tmp 로 전송
#   2) NAS에서 sudo 로 실행 (NAS 설정은 바꾸지 않음, 읽기만 함)
#   3) 결과 nas_backup.tgz 를 이 폴더로 받아서 압축 해제
#   4) REPORT.txt 요약 표시 + 메모장/탐색기로 열기
# 실행: "헤놀로지_NAS_도구.bat" → 메뉴 1번
# =====================================================================
$ToolVersion = 'v1.1.2 (2026-12-14)'
$ErrorActionPreference = 'Continue'
$here = $PSScriptRoot
$sh   = Join-Path $here 'nas_backup.sh'
$last = Join-Path $here 'nas_backup_last.txt'

function Say($t, $c = 'Gray') { Write-Host $t -ForegroundColor $c }
function Head($t) {
    Write-Host ''
    Write-Host ('  ' + $t + '  ') -ForegroundColor Black -BackgroundColor Cyan
    Write-Host ('  ' + ('-' * 62)) -ForegroundColor DarkGray
}
function Banner($title, $sub) {
    try { Clear-Host } catch { }
    Write-Host ''
    Write-Host ('  ' + ('=' * 62)) -ForegroundColor DarkCyan
    Write-Host ''
    Write-Host ('     ' + $title + '   ' + $ToolVersion) -ForegroundColor White
    Write-Host ('     ' + $sub) -ForegroundColor DarkGray
    Write-Host ''
    Write-Host ('  ' + ('=' * 62)) -ForegroundColor DarkCyan
}
function Ok($t)   { Write-Host '  [ OK ] ' -ForegroundColor Green -NoNewline;  Write-Host $t }
function Warn($t) { Write-Host '  [ !! ] ' -ForegroundColor Yellow -NoNewline; Write-Host $t }
function Stop-Here($msg) {
    Write-Host ''
    if ($msg) { Write-Host "  [실패] $msg" -ForegroundColor Red }
    Read-Host '  엔터를 누르면 메뉴로 돌아갑니다'
    exit 1
}

# 화면 꾸미기
try { $Host.UI.RawUI.WindowTitle = 'NAS 설정 백업 도구' } catch { }
if (-not $env:WT_SESSION) {
    try { $Host.UI.RawUI.BackgroundColor = 'Black'; $Host.UI.RawUI.ForegroundColor = 'Gray' } catch { }
    try {
        $ui = $Host.UI.RawUI
        $want = [Math]::Min(110, $ui.MaxPhysicalWindowSize.Width)
        if ($ui.BufferSize.Width -lt $want) { $ui.BufferSize = New-Object Management.Automation.Host.Size($want, [Math]::Max($ui.BufferSize.Height, 3000)) }
        $ui.WindowSize = New-Object Management.Automation.Host.Size($want, [Math]::Min(40, $ui.MaxPhysicalWindowSize.Height))
    } catch { }
}

Banner 'NAS 설정 백업' 'Docker · rclone · 작업 스케줄러 · 로더 설정을 PC로 가져옵니다 (NAS는 읽기만 함)'

# ---------------- 0) 준비 확인 ----------------
Head '0. 준비 확인'
if (-not (Test-Path $sh)) { Stop-Here "nas_backup.sh 가 같은 폴더에 없습니다: $here" }
Ok 'nas_backup.sh 확인'
if (-not (Get-Command ssh -ErrorAction SilentlyContinue)) {
    Stop-Here 'ssh 명령이 없습니다. 설정 > 시스템 > 선택적 기능 > OpenSSH 클라이언트를 설치하세요.'
}
Ok 'ssh 확인'

$defIp = '192.168.0.13'; $defUser = ''; $defPort = '22'
if (Test-Path $last) {
    $parts = (Get-Content $last -Raw).Trim() -split '\|'
    if ($parts[0]) { $defIp = $parts[0] }
    if ($parts.Count -gt 1 -and $parts[1]) { $defUser = $parts[1] }
    if ($parts.Count -gt 2 -and $parts[2]) { $defPort = $parts[2] }
}
Write-Host ''
Say '  NAS IP는 바뀌었을 수 있으니 확인 후 입력하세요. (공유기 DHCP 목록 / Synology Assistant)' DarkGray
Say '  (리허설: Oracle 서버 등 다른 리눅스 서버 주소를 넣어도 됩니다)' DarkGray
while ($true) {
    $ip = Read-Host "  NAS IP 또는 호스트 (엔터 = $defIp)"
    if (-not $ip) { $ip = $defIp }
    $ip = $ip.Trim()
    if ($ip -notmatch '^[A-Za-z0-9][A-Za-z0-9.\-]*$') { Warn "주소 형식이 아닙니다: $ip"; continue }
    if (Test-Connection -ComputerName $ip -Count 2 -Quiet) { Ok "응답 확인 ($ip)"; break }
    Warn "ping 응답 없음 ($ip) - 서버가 ping을 막았을 수도 있습니다"
    $a = Read-Host '  다른 주소를 입력하려면 r, 그대로 진행하려면 엔터'
    if ($a -notmatch '^[rR]') { break }
}
$port = Read-Host "  SSH 포트 (엔터 = $defPort)"
if (-not $port) { $port = $defPort }
$user = Read-Host ("  관리자 아이디" + $(if ($defUser) { " (엔터 = $defUser)" } else { '' }))
if (-not $user) { $user = $defUser }
if (-not $user) { Stop-Here '아이디를 입력해야 합니다.' }
Set-Content -Path $last -Value "$ip|$user|$port" -Encoding UTF8
$t = "$user@$ip"
$stamp = Get-Date -Format 'yyyyMMdd_HHmm'

Write-Host ''
Say '  비밀번호를 최대 4번 입력합니다 (전송 1, 접속 1, sudo 1, 다운로드 1). SSH 키 접속이면 sudo만 묻습니다.' Yellow
Say '  입력할 때 글자가 안 보이는 것이 정상입니다.' DarkGray

# ---------------- 1) 업로드 ----------------
Head '1. 백업 스크립트 전송  (비밀번호 1/4)'
$shBytes = [byte[]]([IO.File]::ReadAllBytes($sh) | Where-Object { $_ -ne 13 })   # CR 제거 (NAS용 LF 보장)
$b64 = [Convert]::ToBase64String($shBytes)
$remote = "echo $b64 > /tmp/nas_backup.b64 && (base64 -d /tmp/nas_backup.b64 > /tmp/nas_backup.sh 2>/dev/null || openssl base64 -d -A -in /tmp/nas_backup.b64 -out /tmp/nas_backup.sh) && echo UPLOAD_OK"
$r = ssh -p $port -o StrictHostKeyChecking=accept-new $t $remote
if (-not ($r -match 'UPLOAD_OK')) {
    Write-Host ''
    Say '  확인할 것:' Yellow
    Say '   - DSM 제어판 > 터미널 및 SNMP > SSH 서비스 활성화'
    Say '   - 아이디/비밀번호, 관리자(administrators) 그룹 여부'
    Say "   - 'REMOTE HOST IDENTIFICATION HAS CHANGED' 오류면:  ssh-keygen -R $ip  (포트가 22가 아니면 ssh-keygen -R [$ip]:$port)"
    Stop-Here '전송 실패'
}
Ok '전송 완료'

# ---------------- 2) 실행 ----------------
Head '2. NAS에서 백업 실행  (비밀번호 2/4 접속, 3/4 sudo)'
ssh -t -p $port $t "sudo bash /tmp/nas_backup.sh"

# ---------------- 3) 다운로드 ----------------
Head '3. 결과 파일 받기  (비밀번호 4/4)'
$tgz = Join-Path $here "nas_backup_$stamp.tgz"
scp -O -P $port "${t}:/tmp/nas_backup.tgz" "$tgz" 2>$null
if (-not (Test-Path $tgz) -or (Get-Item $tgz).Length -eq 0) {
    scp -P $port "${t}:/tmp/nas_backup.tgz" "$tgz"
}
if (-not (Test-Path $tgz) -or (Get-Item $tgz).Length -eq 0) {
    Warn 'scp 실패 -> ssh 로 직접 받습니다 (비밀번호 한 번 더)'
    Start-Process -FilePath cmd.exe -ArgumentList "/c ssh -p $port $t cat /tmp/nas_backup.tgz > `"$tgz`"" -NoNewWindow -Wait
}
if (-not (Test-Path $tgz) -or (Get-Item $tgz).Length -eq 0) {
    Stop-Here '다운로드 실패. 가이드의 "부록: 수동 백업" 방법으로 진행하세요.'
}
Ok ("받음: $tgz  ({0:N0} KB)" -f ((Get-Item $tgz).Length / 1KB))

# ---------------- 4) 압축 해제 + 요약 ----------------
Head '4. 압축 해제 및 결과 요약'
$dest = Join-Path $here "nas_backup_$stamp"
New-Item -ItemType Directory -Force -Path $dest | Out-Null
tar -xzf "$tgz" -C "$dest"
$report = Join-Path $dest 'nas_backup\REPORT.txt'
if (-not (Test-Path $report)) {
    Stop-Here '압축 해제 결과에 REPORT.txt 가 없습니다. tgz 파일은 그대로 보관하세요.'
}
Ok "압축 해제: $dest"

$rep = Get-Content $report -Encoding UTF8
$show = $false
foreach ($line in $rep) {
    if ($line -match '=+ (SECURITY CHECK|SUMMARY) =+') { $show = $true; Write-Host ''; Say ('  ' + $line.Trim('= ')) Cyan; continue }
    if ($line -match '^=+ ') { $show = $false }
    if (-not $show -or -not $line.Trim()) { continue }
    if     ($line -match 'WARN|NOT found|ENCRYPTED') { Say "    $line" Yellow }
    elseif ($line -match 'FOUND|OK')                 { Say "    $line" Green }
    else                                              { Say "    $line" }
}
$cpu = ($rep | Where-Object { $_ -match '^CPU: ' } | Select-Object -First 1)
if ($cpu) { Write-Host ''; Say "    $cpu" White }

Start-Process notepad.exe $report
Start-Process explorer.exe (Join-Path $dest 'nas_backup')

# ---------------- 5) NAS 임시 파일 정리 (선택) ----------------
Head '5. (선택) NAS의 임시 백업 파일 정리'
Say '  NAS /tmp 에 남은 백업 파일에는 설정·토큰이 들어 있습니다.' DarkGray
$c = Read-Host '  지울까요? (y = 지우기, 엔터 = 그대로 두기 / 곧 초기화할 거면 엔터)'
if ($c -match '^[yY]') {
    ssh -t -p $port $t "sudo rm -rf /tmp/nas_backup /tmp/nas_backup.tgz /tmp/nas_backup.sh /tmp/nas_backup.b64 /volume1/@tmp/nas_backup /volume1/@tmp/nas_backup.tgz"
    Ok 'NAS 임시 파일 정리 완료'
}

Write-Host ''
Write-Host ('  ' + ('=' * 62)) -ForegroundColor DarkCyan
Say '  완료. REPORT.txt(메모장)와 백업 폴더(탐색기)를 열었습니다.' Green
Say "  원본 압축파일은 지우지 말고 USB 등에 한 부 더 보관하세요:" Cyan
Say "    $tgz" White
Write-Host ('  ' + ('=' * 62)) -ForegroundColor DarkCyan
Read-Host '  엔터를 누르면 메뉴로 돌아갑니다'
