# =====================================================================
# nas_tool.ps1  -  NAS 백업 / 복원 / 로더 USB 도구 (메인 메뉴)
# version: v1.1.2 (2026-12-14)
# 실행: 같은 폴더의 "헤놀로지_NAS_도구.bat" 더블클릭 (관리자 권한 자동 요청)
# =====================================================================
$ToolVersion = 'v1.1.2 (2026-12-14)'
$here = $PSScriptRoot

# 관리자 권한 (USB 쓰기에 필요)
$id = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $id.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    exit
}

try { $Host.UI.RawUI.WindowTitle = "헤놀로지 NAS 도구 $ToolVersion" } catch { }
if (-not $env:WT_SESSION) {
    try { $Host.UI.RawUI.BackgroundColor = 'Black'; $Host.UI.RawUI.ForegroundColor = 'Gray' } catch { }
    try {
        $ui = $Host.UI.RawUI
        $want = [Math]::Min(110, $ui.MaxPhysicalWindowSize.Width)
        if ($ui.BufferSize.Width -lt $want) { $ui.BufferSize = New-Object Management.Automation.Host.Size($want, [Math]::Max($ui.BufferSize.Height, 3000)) }
        $ui.WindowSize = New-Object Management.Automation.Host.Size($want, [Math]::Min(40, $ui.MaxPhysicalWindowSize.Height))
    } catch { }
}

# ---------------- 업데이트 (GitHub: kmfly/nas-tools) ----------------
$Repo    = 'kmfly/nas-tools'
$Branch  = 'main'
$LocalVer = [version](($ToolVersion -replace '^v', '') -replace ' .*$', '')
function Get-RemoteVersion {
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $r = Invoke-WebRequest -UseBasicParsing -TimeoutSec 4 -Uri "https://raw.githubusercontent.com/$Repo/$Branch/VERSION"
        return [version]($r.Content.Trim())
    } catch { return $null }
}
function Update-Tools {
    try { Clear-Host } catch { }
    Write-Host ''
    Write-Host '  도구 업데이트 확인' -ForegroundColor Black -BackgroundColor Cyan
    Write-Host ('  ' + ('-' * 62)) -ForegroundColor DarkGray
    $rv = Get-RemoteVersion
    if (-not $rv) { Write-Host '  인터넷 연결이 없거나 GitHub에 접속할 수 없습니다. (오프라인이면 정상)' -ForegroundColor Yellow; Read-Host '  엔터를 누르면 메뉴로 돌아갑니다'; return }
    Write-Host ("  현재 버전: v{0}    최신 버전: v{1}" -f $LocalVer, $rv)
    if ($rv -le $LocalVer) { Write-Host '  이미 최신 버전입니다.' -ForegroundColor Green; Read-Host '  엔터를 누르면 메뉴로 돌아갑니다'; return }
    $a = Read-Host '  새 버전으로 업데이트할까요? (Y/n)'
    if ($a -and $a -notmatch '^[yY]') { return }
    $tmp = Join-Path $env:TEMP ('nas-tools-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    $zip = Join-Path $tmp 'src.zip'
    try {
        Invoke-WebRequest -UseBasicParsing -TimeoutSec 60 -Uri "https://github.com/$Repo/archive/refs/heads/$Branch.zip" -OutFile $zip
        Expand-Archive -Path $zip -DestinationPath $tmp -Force
        $src = Get-ChildItem $tmp -Directory | Select-Object -First 1
        $n = 0
        Get-ChildItem $src.FullName -File | Where-Object { $_.Extension -in '.ps1', '.sh', '.bat', '.md' -or $_.Name -eq 'VERSION' } | ForEach-Object {
            Copy-Item $_.FullName (Join-Path $here $_.Name) -Force; $n++
        }
        Write-Host ("  업데이트 완료: 파일 {0}개 → v{1}" -f $n, $rv) -ForegroundColor Green
        Write-Host '  이 창을 닫고 "헤놀로지_NAS_도구.bat" 을 다시 실행하세요.' -ForegroundColor Cyan
        Read-Host '  엔터를 누르면 종료합니다'
        exit
    } catch {
        Write-Host "  업데이트 실패: $($_.Exception.Message)" -ForegroundColor Red
        Read-Host '  엔터를 누르면 메뉴로 돌아갑니다'
    } finally { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}
$script:NewVer = Get-RemoteVersion

$menu = @(
    @{ Key = '1'; Name = 'NAS 설정 백업';          Desc = 'Docker · rclone · 로더 설정을 PC로 가져옴 (NAS는 읽기만)'; Run = { & (Join-Path $here 'run_nas_backup.ps1') } },
    @{ Key = '2'; Name = 'NAS 설정 복원';          Desc = '백업을 새 NAS에 되돌림 (테스트 모드 기본)';               Run = { & (Join-Path $here 'run_nas_restore.ps1') } },
    @{ Key = '3'; Name = '로더 USB 만들기';        Desc = 'RR 다운로드 → USB 쓰기 → 검증 → 가상 부팅 테스트';      Run = { & (Join-Path $here 'make_xpe_usb.ps1') -Make } },
    @{ Key = '4'; Name = 'USB 가상 부팅 테스트';   Desc = '만들어 둔 로더 USB를 QEMU로 부팅 (USB에는 쓰지 않음)';   Run = { & (Join-Path $here 'make_xpe_usb.ps1') -TestOnly } },
    @{ Key = '5'; Name = '도구 업데이트';          Desc = "GitHub($Repo)에서 최신 버전 받기 (인터넷 필요)";          Run = { Update-Tools } }
)

while ($true) {
    try { Clear-Host } catch { }
    try { $Host.UI.RawUI.WindowTitle = "헤놀로지 NAS 도구 $ToolVersion" } catch { }
    Write-Host ''
    Write-Host ('  ' + ('=' * 62)) -ForegroundColor DarkCyan
    Write-Host ''
    Write-Host ('     헤놀로지 NAS 도구   ' + $ToolVersion) -ForegroundColor White
    Write-Host '     백업 · 복원 · 로더 USB' -ForegroundColor DarkGray
    Write-Host ''
    Write-Host ('  ' + ('=' * 62)) -ForegroundColor DarkCyan
    Write-Host ''
    foreach ($m in $menu) {
        Write-Host ('   [' + $m.Key + '] ') -ForegroundColor Cyan -NoNewline
        Write-Host $m.Name -ForegroundColor White
        Write-Host ('       ' + $m.Desc) -ForegroundColor DarkGray
    }
    if ($script:NewVer -and $script:NewVer -gt $LocalVer) {
        Write-Host ''
        Write-Host ("   * 새 버전 v{0} 이 있습니다 → [5] 도구 업데이트" -f $script:NewVer) -ForegroundColor Yellow
    }
    Write-Host ''
    Write-Host '   [0] 종료' -ForegroundColor DarkGray
    Write-Host ''
    $k = Read-Host '  번호 선택'
    if ($k -eq '0' -or $k -eq 'q') { break }
    $sel = $menu | Where-Object { $_.Key -eq $k }
    if (-not $sel) { continue }
    try { & $sel.Run } catch { Write-Host "  오류: $($_.Exception.Message)" -ForegroundColor Red; Read-Host '  엔터를 누르면 메뉴로 돌아갑니다' }
    try { Stop-Transcript | Out-Null } catch { }
}
