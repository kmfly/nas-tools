# =====================================================================
# run_nas_restore.ps1  -  PC(Windows)에서 실행하는 NAS 설정 복원 도구
# version: v1.1.4 (2026-12-14)
#   1) 백업 폴더(nas_backup_*) 선택
#   2) 복원할 항목 선택 (도커 설정 / rclone.conf / rclone 서비스) - 실행파일·스크립트는 제외
#   3) 모드 선택: 테스트(/tmp/nas_restore_test 에만 씀) / 실제 복원
#   4) 백업 + nas_restore.sh 를 묶어 NAS로 전송 → sudo 로 실행 → 결과 표시
# 실행: "헤놀로지_NAS_도구.bat" → 메뉴 2번
# =====================================================================
$ToolVersion = 'v1.1.4 (2026-12-14)'
$ErrorActionPreference = 'Continue'
$here = $PSScriptRoot
$rsh  = Join-Path $here 'nas_restore.sh'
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
function YesNo($q, [bool]$def = $true) {
    $hint = if ($def) { 'Y/n' } else { 'y/N' }
    $a = Read-Host "  $q ($hint)"
    if (-not $a) { return $def }
    return ($a -match '^[yY]')
}

try { $Host.UI.RawUI.WindowTitle = 'NAS 설정 복원 도구' } catch { }
if (-not $env:WT_SESSION) {
    try { $Host.UI.RawUI.BackgroundColor = 'Black'; $Host.UI.RawUI.ForegroundColor = 'Gray' } catch { }
    try {
        $ui = $Host.UI.RawUI
        $want = [Math]::Min(110, $ui.MaxPhysicalWindowSize.Width)
        if ($ui.BufferSize.Width -lt $want) { $ui.BufferSize = New-Object Management.Automation.Host.Size($want, [Math]::Max($ui.BufferSize.Height, 3000)) }
        $ui.WindowSize = New-Object Management.Automation.Host.Size($want, [Math]::Min(40, $ui.MaxPhysicalWindowSize.Height))
    } catch { }
}

Banner 'NAS 설정 복원' '백업해 둔 도커 설정 · rclone 설정을 새로 설치한 NAS에 되돌립니다'

# ---------------- 0) 준비 ----------------
Head '0. 준비 확인'
if (-not (Test-Path $rsh)) { Stop-Here "nas_restore.sh 가 같은 폴더에 없습니다: $here" }
Ok 'nas_restore.sh 확인'
if (-not (Get-Command ssh -ErrorAction SilentlyContinue)) { Stop-Here 'ssh 명령이 없습니다 (OpenSSH 클라이언트 설치 필요).' }
if (-not (Get-Command tar -ErrorAction SilentlyContinue)) { Stop-Here 'tar 명령이 없습니다 (Windows 10 1803 이상 필요).' }
Ok 'ssh / tar 확인'

# ---------------- 1) 백업 선택 ----------------
Head '1. 복원할 백업 선택'
$bks = @(Get-ChildItem $here -Directory -Filter 'nas_backup_*' -ErrorAction SilentlyContinue |
         Sort-Object Name -Descending |
         Where-Object { Test-Path (Join-Path $_.FullName 'nas_backup\REPORT.txt') } | Select-Object -First 6)
if ($bks.Count -eq 0) { Stop-Here '백업 폴더(nas_backup_날짜)가 없습니다. 먼저 메뉴 1번(NAS 설정 백업)으로 백업하세요.' }
for ($i = 0; $i -lt $bks.Count; $i++) { Say ('  [{0}] {1}' -f ($i + 1), $bks[$i].Name) $(if ($i -eq 0) { 'White' } else { 'Gray' }) }
$k = Read-Host '  번호 (엔터 = 1, 가장 최근)'
$bk = if ($k) { $bks[[int]$k - 1] } else { $bks[0] }
if (-not $bk) { Stop-Here '잘못된 번호입니다.' }
$B = Join-Path $bk.FullName 'nas_backup'
Ok "선택: $($bk.Name)"

# ---------------- 2) 항목 선택 ----------------
Head '2. 복원할 항목'
$F = Join-Path $B 'files'
# 경로에 * 가 있으면 -Recurse 가 내용을 못 세는 경우가 있어, volume 폴더를 먼저 찾고 그 안의 docker 를 셈
$nDocker = @(Get-ChildItem $F -Directory -Filter 'volume*' -ErrorAction SilentlyContinue |
             ForEach-Object { Get-ChildItem (Join-Path $_.FullName 'docker') -Recurse -File -Force -ErrorAction SilentlyContinue }).Count
$nConf   = @(Get-ChildItem $F -Recurse -File -Filter '*rclone*.conf*' -ErrorAction SilentlyContinue | Where-Object { $_.Name -notmatch 'L0CK3D' }).Count
$nUnit   = @(Get-ChildItem (Join-Path $B 'scheduler') -Filter 'unit_*.txt' -ErrorAction SilentlyContinue).Count
$items = @(
    @{ Key = 'docker';       Name = '도커 설정 폴더 (/volume1/docker/..., 스크립트·실행파일 제외)'; N = $nDocker },
    @{ Key = 'rclone_conf';  Name = 'rclone.conf (구글 드라이브 연결 설정)';               N = $nConf },
    @{ Key = 'rclone_units'; Name = 'rclone 자동 마운트 서비스 (보안 옵션 정리해서 복원)';  N = $nUnit }
)
$sel = @()
foreach ($it in $items) {
    if ($it.N -eq 0) { Say ('  -  {0}  : 백업에 없음' -f $it.Name) DarkGray; continue }
    if (YesNo ('{0}  [{1}개]  복원할까요?' -f $it.Name, $it.N)) { $sel += $it.Key }
}
if ($sel.Count -eq 0) { Stop-Here '선택한 항목이 없습니다.' }
Say ''
Say '  안전을 위해 복원하지 않는 것: 실행 파일·스크립트(.sh .py 등), rclone 실행 파일,' DarkGray
Say '  작업 스케줄러, SSH 키, git 인증 정보 → 깨끗한 원본에서 새로 설치/작성' DarkGray

# ---------------- 3) 모드 ----------------
Head '3. 모드 선택'
Say '  [1] 테스트   - 대상 서버의 /tmp/nas_restore_test 아래에만 씀. 시스템은 바꾸지 않음 (리허설용)' White
Say '  [2] 실제 복원 - 원래 위치에 씀, rclone 서비스 등록/시작' White
$m = Read-Host '  번호 (엔터 = 1 테스트)'
$mode = 'test'
if ($m -eq '2') {
    Warn '실제 복원은 대상 NAS의 파일을 덮어씁니다 (기존 파일은 .before_restore 로 보관).'
    $c = Read-Host '  계속하려면 대문자로 RESTORE 입력'
    if ($c -cne 'RESTORE') { Stop-Here '취소했습니다.' }
    $mode = 'apply'
}
Ok "모드: $(if ($mode -eq 'test') { '테스트' } else { '실제 복원' })"

# ---------------- 4) 접속 정보 ----------------
Head '4. 접속 정보'
$defIp = '192.168.0.13'; $defUser = ''; $defPort = '22'
if (Test-Path $last) {
    $parts = (Get-Content $last -Raw).Trim() -split '\|'
    if ($parts[0]) { $defIp = $parts[0] }
    if ($parts.Count -gt 1 -and $parts[1]) { $defUser = $parts[1] }
    if ($parts.Count -gt 2 -and $parts[2]) { $defPort = $parts[2] }
}
while ($true) {
    $ip = Read-Host "  NAS IP 또는 호스트 (엔터 = $defIp)"
    if (-not $ip) { $ip = $defIp }
    $ip = $ip.Trim()
    if ($ip -notmatch '^[A-Za-z0-9][A-Za-z0-9.\-]*$') { Warn "주소 형식이 아닙니다: $ip"; continue }
    if (Test-Connection -ComputerName $ip -Count 2 -Quiet) { Ok "응답 확인 ($ip)"; break }
    Warn "ping 응답 없음 ($ip)"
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

# ---------------- 5) 묶어서 전송 ----------------
Head '5. 전송  (비밀번호 1/3)'
$stageDir = Join-Path $env:TEMP ("nas_restore_" + (Get-Date -Format 'yyyyMMddHHmmss'))
New-Item -ItemType Directory -Force -Path $stageDir | Out-Null
[IO.File]::WriteAllBytes((Join-Path $stageDir 'nas_restore.sh'), [byte[]]([IO.File]::ReadAllBytes($rsh) | Where-Object { $_ -ne 13 }))   # CR 제거
[IO.File]::WriteAllText((Join-Path $stageDir 'nas_restore_select.txt'), (($sel -join "`n") + "`n"))
$payload = Join-Path $stageDir 'nas_restore.tgz'
tar -czf "$payload" -C "$stageDir" nas_restore.sh nas_restore_select.txt -C "$($bk.FullName)" nas_backup
if (-not (Test-Path $payload) -or (Get-Item $payload).Length -eq 0) { Stop-Here '전송 파일을 만들지 못했습니다.' }
Ok ("전송 파일: {0:N0} KB" -f ((Get-Item $payload).Length / 1KB))
Start-Process -FilePath cmd.exe -ArgumentList "/c ssh -p $port -o StrictHostKeyChecking=accept-new $t `"cat > /tmp/nas_restore.tgz`" < `"$payload`"" -NoNewWindow -Wait
Remove-Item $stageDir -Recurse -Force -ErrorAction SilentlyContinue

# ---------------- 6) 실행 ----------------
Head "6. 복원 실행 - $(if ($mode -eq 'test') { '테스트' } else { '실제' })  (비밀번호 2/3 접속, 3/3 sudo)"
ssh -t -p $port $t "cd /tmp && tar xzf nas_restore.tgz nas_restore.sh nas_restore_select.txt && sudo bash /tmp/nas_restore.sh $mode"
$rc = $LASTEXITCODE

Write-Host ''
Write-Host ('  ' + ('=' * 62)) -ForegroundColor DarkCyan
if ($rc -ne 0) {
    Say '  복원 중 오류가 있었습니다. 위 메시지를 캡처해 주세요.' Red
    Say '  (전송 실패였다면: SSH 활성화 / 아이디·비밀번호 / 포트를 확인)' DarkGray
} elseif ($mode -eq 'test') {
    Say '  테스트 완료 - 대상 서버의 /tmp/nas_restore_test 아래에 복원 결과가 만들어졌습니다.' Green
    Say '  확인 후 지우기:  ssh 로 접속해서  sudo rm -rf /tmp/nas_restore_test' DarkGray
} else {
    Say '  복원 완료. 다음 단계:' Green
    Say '   1) rclone 토큰/API 키 재발급 후 rclone.conf 갱신 → 서비스 재시작'
    Say '   2) Container Manager에서 컨테이너 재생성 (docker_run_commands.txt / compose 참고, 새 토큰)'
}
Write-Host ('  ' + ('=' * 62)) -ForegroundColor DarkCyan
Read-Host '  엔터를 누르면 메뉴로 돌아갑니다'
