# =====================================================================
# make_xpe_usb.ps1  -  헤놀로지(Xpenology) 로더 부팅 USB 만들기
# version: v1.1.4 (2026-12-14)
#
#  1) nas_backup_* 폴더에서 기존 NAS 정보(모델/SN/MAC/DSM/CPU/로더종류) 읽기
#  2) RR 또는 ARC 로더를 GitHub에서 자동 다운로드
#     - "검증된 버전" = 정식(Pre-release 아님) 릴리스 중 출시 후 14일 이상 지난 최신 버전
#     - GitHub가 제공하는 SHA256 값으로 다운로드 파일 무결성 확인
#  3) USB 디스크에만 이미지 쓰기 + 다시 읽어서 이미지와 비교 검증
#  4) QEMU 가상 부팅 테스트
#
# 실행: "헤놀로지_NAS_도구.bat" → 메뉴 3번(만들기) / 4번(가상 부팅 테스트)
# =====================================================================
param([switch]$TestOnly, [switch]$Make)
$ToolVersion = 'v1.1.4 (2026-12-14)'
$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$MIN_AGE_DAYS = 14          # 출시 후 이 기간이 지난 버전만 "권장"
$Root = $PSScriptRoot
$Work = Join-Path $Root 'loader'

# ---------------- 관리자 권한 ----------------
$id = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $id.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    $extra = if ($TestOnly) { ' -TestOnly' } elseif ($Make) { ' -Make' } else { '' }
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`"$extra"
    exit
}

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
# 화면 꾸미기: 창 제목, (일반 콘솔이면) 어두운 배경, 넓은 창
try { $Host.UI.RawUI.WindowTitle = '헤놀로지 로더 USB 도구' } catch { }
if (-not $env:WT_SESSION) {
    try { $Host.UI.RawUI.BackgroundColor = 'Black'; $Host.UI.RawUI.ForegroundColor = 'Gray' } catch { }
    try {
        $ui = $Host.UI.RawUI
        $want = [Math]::Min(110, $ui.MaxPhysicalWindowSize.Width)
        if ($ui.BufferSize.Width -lt $want) { $ui.BufferSize = New-Object Management.Automation.Host.Size($want, [Math]::Max($ui.BufferSize.Height, 3000)) }
        $ui.WindowSize = New-Object Management.Automation.Host.Size($want, [Math]::Min(40, $ui.MaxPhysicalWindowSize.Height))
    } catch { }
}
function Fail($t) { Write-Host ''; Write-Host $t -ForegroundColor Red; Write-Host "로그 파일: $script:LogFile" -ForegroundColor DarkGray; Read-Host '엔터를 누르면 메뉴로 돌아갑니다'; exit 1 }
function Explain-Win32($msg) {
    if ($msg -match '오류 5\b|error 5\b|denied') { return '접근 거부(5): 회사 보안 프로그램/USB 쓰기 차단 정책, 또는 백신이 막았을 가능성. 집 PC에서 해 보세요.' }
    if ($msg -match '오류 32\b|error 32\b|in use') { return '사용 중(32): 탐색기에서 USB 창을 닫고, USB를 뺐다 다시 꽂은 뒤 재실행하세요.' }
    if ($msg -match '오류 19\b|write.protect') { return '쓰기 보호(19): USB의 쓰기 방지 스위치를 확인하세요.' }
    return ''
}

$script:LogFile = Join-Path $Root ('make_xpe_usb_log_{0}.txt' -f (Get-Date -Format 'yyyyMMdd_HHmmss'))
try { Start-Transcript -Path $script:LogFile | Out-Null } catch { }
trap {
    Write-Host ''
    Write-Host ('오류로 중단: ' + $_.Exception.Message) -ForegroundColor Red
    $h = Explain-Win32 $_.Exception.Message; if ($h) { Write-Host $h -ForegroundColor Yellow }
    Write-Host $_.InvocationInfo.PositionMessage -ForegroundColor DarkRed
    Write-Host "로그 파일: $script:LogFile" -ForegroundColor DarkGray
    Read-Host '이 화면을 캡처한 뒤 엔터를 누르면 메뉴로 돌아갑니다'
    exit 1
}

# ---------------- 물리 디스크 직접 읽기/쓰기 ----------------
if (-not ('RawDisk' -as [type])) {
Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
public static class RawDisk {
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern SafeFileHandle CreateFile(string name, uint access, uint share, IntPtr sa, uint disp, uint flags, IntPtr tmpl);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool DeviceIoControl(SafeFileHandle h, uint code, IntPtr inBuf, uint inSize, IntPtr outBuf, uint outSize, out uint ret, IntPtr ov);
    public static FileStream Open(int n, bool write) {
        SafeFileHandle h = CreateFile(@"\\.\PhysicalDrive" + n, write ? 0xC0000000 : 0x80000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
        if (h.IsInvalid) throw new IOException("PhysicalDrive" + n + " 열기 실패 (Win32 오류 " + Marshal.GetLastWin32Error() + ")");
        return new FileStream(h, write ? FileAccess.ReadWrite : FileAccess.Read, 1, false);
    }
    public static string DiffRanges(byte[] a, byte[] b, int n, long baseOff, int maxRanges, out long lastOff) {
        var sb = new System.Text.StringBuilder(); int cnt = 0; int i = 0; lastOff = -1;
        while (i < n) {
            if (a[i] != b[i]) {
                int j = i; while (j + 1 < n && (a[j + 1] != b[j + 1] || (j + 2 < n && a[j + 2] != b[j + 2]))) j++;
                lastOff = baseOff + j;
                if (cnt < maxRanges) { if (sb.Length > 0) sb.Append(", "); sb.AppendFormat("0x{0:X}-0x{1:X} ({2}B)", baseOff + i, baseOff + j, j - i + 1); }
                cnt++; i = j + 1;
            } else i++;
        }
        if (cnt > maxRanges) sb.Append(", ... (" + cnt + " ranges)");
        return sb.ToString();
    }
    public static long DiffBytes(byte[] a, byte[] b, int n) {
        long d = 0; for (int i = 0; i < n; i++) { if (a[i] != b[i]) d++; } return d;
    }
    public static void Refresh(int n) {
        using (FileStream fs = Open(n, true)) {
            uint r; DeviceIoControl(fs.SafeFileHandle, 0x70140, IntPtr.Zero, 0, IntPtr.Zero, 0, out r, IntPtr.Zero);
        }
    }
}
'@
}

function Read-Full([IO.Stream]$s, [byte[]]$buf, [long]$max) {
    $want = [int][Math]::Min([long]$buf.Length, [long]$max); $got = 0
    while ($got -lt $want) {
        $r = $s.Read($buf, $got, $want - $got)
        if ($r -le 0) { break }
        $got += $r
    }
    return $got
}
function Pad512([byte[]]$buf, [int]$n) {
    $rem = $n % 512
    if ($rem -eq 0) { return $n }
    [Array]::Clear($buf, $n, 512 - $rem)
    return $n + 512 - $rem
}
function GB($b) { '{0:N1} GB' -f ($b / 1GB) }

# ---------------- USB 디스크 목록 ----------------
function Get-UsbDisks {
    Get-Disk | Where-Object { $_.BusType -eq 'USB' -and -not $_.IsBoot -and -not $_.IsSystem -and $_.Number -ne 0 }
}
function Show-Disks($ds) {
    foreach ($d in $ds) {
        $letters = (Get-Partition -DiskNumber $d.Number -ErrorAction SilentlyContinue | Where-Object { "$($_.DriveLetter)" -match '^[A-Za-z]$' } |
                    ForEach-Object { "$($_.DriveLetter):" }) -join ' '
        Say ('  디스크 {0}  {1,-32} {2,10}  {3}' -f $d.Number, $d.FriendlyName, (GB $d.Size), $letters) White
    }
}
function Pick-Disk($prompt, [switch]$Optional) {
    $ds = @(Get-UsbDisks)
    if ($ds.Count -eq 0) {
        if ($Optional) { Say '  (USB 디스크 없음 - 건너뜀)' DarkGray; return $null }
        Fail 'USB 디스크가 보이지 않습니다. USB를 꽂고 다시 실행하세요.'
    }
    Show-Disks $ds
    $n = Read-Host $prompt
    if ($n -notmatch '^\d+$') { return $null }
    $d = $ds | Where-Object { $_.Number -eq [int]$n }
    if (-not $d) { Fail "디스크 $n 은(는) USB 목록에 없습니다. (내장 디스크는 선택할 수 없음)" }
    return $d
}

$script:lastPct = -1
function Show-Pct($label, [long]$cur, [long]$tot) {
    $p = [int](100 * $cur / [Math]::Max([long]1, $tot))
    Write-Progress -Activity $label -Status ('{0}%  {1} / {2}' -f $p, (GB $cur), (GB $tot)) -PercentComplete $p
    $step = [int]($p / 10) * 10
    if ($step -ne $script:lastPct) {
        $script:lastPct = $step
        $fill = [int]($step / 5)
        $bar = ('#' * $fill) + ('.' * (20 - $fill))
        Write-Host ('  ' + $label + '  ') -NoNewline
        Write-Host ('[' + $bar + ']') -ForegroundColor $(if ($step -ge 100) { 'Green' } else { 'Cyan' }) -NoNewline
        Write-Host ('  {0,3}%   {1} / {2}' -f $step, (GB $cur), (GB $tot)) -ForegroundColor DarkGray
    }
}

# USB 내용을 이미지와 비교: 다른 위치/크기와 어느 파티션인지까지 알려줌
function Compare-UsbToImage([int]$n, [string]$img) {
    $len = (Get-Item $img).Length
    $parts = @(Get-Partition -DiskNumber $n -ErrorAction SilentlyContinue)
    $a = New-Object byte[] (4MB); $b = New-Object byte[] (4MB)
    $fi = [IO.File]::OpenRead($img)
    try { $dk = [RawDisk]::Open($n, $false) } catch { $fi.Dispose(); Fail "검증용으로 USB를 열지 못했습니다: $($_.Exception.Message)" }
    $pos = 0; $diff = 0; $hits = New-Object System.Collections.ArrayList
    $script:lastPct = -1
    try {
        while ($pos -lt $len) {
            $need = [Math]::Min([long]$a.Length, [long]($len - $pos))
            $aligned = [long]([Math]::Ceiling([double]$need / 512) * 512)
            $ra = Read-Full $fi $a $need
            $rb = Read-Full $dk $b $aligned
            if ($rb -lt $need) { Fail "검증 중 USB 읽기 오류 ($(GB $pos) 지점)" }
            $d = [RawDisk]::DiffBytes($a, $b, [int]$need)
            if ($d -gt 0) {
                $diff += $d
                $lo = [long]-1
                $rg = [RawDisk]::DiffRanges($a, $b, [int]$need, [long]$pos, 6, [ref]$lo)
                $pn = ''; $pl = ''
                foreach ($pp in $parts) { if ($lo -ge $pp.Offset -and $lo -lt ($pp.Offset + $pp.Size)) { $pn = $pp.PartitionNumber; $pl = "$($pp.DriveLetter)" } }
                [void]$hits.Add([pscustomobject]@{ MB = [int]($pos / 1MB); Bytes = $d; Part = $pn; Letter = $(if ($pl -match '^[A-Za-z]$') { $pl } else { '' }); Ranges = $rg; LastOff = $lo })
            }
            $pos += $need
            Show-Pct '검증 중' $pos $len
        }
    } finally { $fi.Dispose(); $dk.Dispose(); Write-Progress -Activity '검증 중' -Completed }
    $firstPart = ($parts | Measure-Object -Property Offset -Minimum).Minimum
    if (-not $firstPart) { $firstPart = 1MB }
    return [pscustomobject]@{ DiffBytes = $diff; Hits = $hits; FirstPart = [long]$firstPart }
}

# 비교 결과 판정: 0 = 동일, 1 = Windows 자동 마운트 흔적(경미), 2 = 실제 불일치
function Judge-Compare($res) {
    if ($res.DiffBytes -eq 0) { Say '검증 성공 - USB 내용이 이미지와 정확히 같습니다.' Green; return 0 }
    Say ''
    Say ("이미지와 다른 부분: 총 {0:N0} 바이트, {1}곳 (4MB 단위)" -f $res.DiffBytes, $res.Hits.Count) Yellow
    $res.Hits | Select-Object -First 15 | ForEach-Object {
        Say ('  {0,6} MB 지점  {1,10:N0} 바이트  파티션 {2} {3}' -f $_.MB, $_.Bytes, $(if ($_.Part) { $_.Part } else { '- (파티션 표 영역)' }), $(if ($_.Letter) { "($($_.Letter): Windows가 연결한 드라이브)" } else { '' }))
        Say ('           위치: {0}' -f $_.Ranges) DarkGray
    }
    # 경미 판정 1: 디스크 맨 앞(첫 파티션 시작 전) = 파티션 표/디스크 서명 영역의 작은 변경
    $headerOnly = @($res.Hits | Where-Object { $_.LastOff -ge $res.FirstPart -or $_.Part }).Count -eq 0
    if ($headerOnly -and $res.DiffBytes -le 4096) {
        Say ''
        Say '판정: 경미 - 디스크 맨 앞(파티션 표/디스크 서명 영역)만 조금 다릅니다.' Green
        Say '      Windows가 USB를 인식하면서 디스크 서명·파티션 표 정보를 기록한 것으로,' Green
        Say '      파티션 안의 내용(부트로더/RR 파일)은 이미지와 같습니다. 부팅에는 영향 없습니다.' Green
        Say '      아래 가상 부팅 테스트에서 RR 메뉴가 뜨면 최종 정상입니다.' Green
        return 1
    }
    # 경미 판정 2: Windows가 연결한 드라이브(파티션) 안의 작은 흔적 (+ 파티션 표 영역)
    $okHits = @($res.Hits | Where-Object { $_.Letter -or (-not $_.Part -and $_.LastOff -lt $res.FirstPart) }).Count -eq $res.Hits.Count
    if ($okHits -and $res.DiffBytes -le 4MB) {
        Say ''
        Say '판정: 경미 - 쓰기 후 Windows가 USB 파티션을 자동으로 연결하면서 남긴 흔적' Green
        Say '      (System Volume Information, 디스크 서명 등). RR 부팅에는 영향 없습니다.' Green
        Say '      아래 가상 부팅 테스트에서 RR 메뉴가 뜨면 최종 정상입니다.' Green
        return 1
    }
    Say ''
    Say '판정: 실제 불일치 - USB 불량이거나 쓰기 중 문제가 생겼습니다. 다른 USB로 다시 시도하세요.' Red
    return 2
}

# ---------------- 파티션 구조 / 가상 부팅 테스트 ----------------
function Show-PartLayout([int]$n) {
    Head 'USB 파티션 구조'
    Start-Sleep -Seconds 2
    try { Update-Disk -Number $n -ErrorAction Stop } catch { }
    $parts = @(Get-Partition -DiskNumber $n -ErrorAction SilentlyContinue)
    if ($parts.Count -eq 0) {
        Say '  파티션 목록을 아직 못 읽었습니다. USB를 뺐다 꽂으면 보입니다 (검증 성공이면 문제 없음)' DarkYellow
    } else {
        foreach ($p in $parts) {
            $dl = if ("$($p.DriveLetter)" -match '^[A-Za-z]$') { "$($p.DriveLetter):" } else { '' }
            Say ('  파티션 {0}  {1,12}  {2,-10} {3}' -f $p.PartitionNumber, ('{0:N0} MB' -f ($p.Size / 1MB)), $p.Type, $dl)
        }
        Say "  -> 파티션 $($parts.Count)개 확인 (RR 로더 구조)" Green
    }
}

function Test-VirtualBoot([int]$n, [switch]$NoAsk) {
    $Ask = -not $NoAsk
    Head '4. 가상 부팅 테스트 (QEMU)'
    Say 'USB를 가상 PC로 부팅해서 RR 메뉴가 뜨는지 확인합니다.'
    Say '  - USB에는 아무것도 쓰지 않음 (USB 내용을 PC의 임시 파일로 복사해서 그 복사본을 부팅)'
    Say '  - 구형 메인보드와 같은 Legacy BIOS 방식으로 부팅'
    if ($Ask) { $q = Read-Host '테스트할까요? (y = 테스트, 엔터 = 건너뛰기)' } else { $q = 'y' }
    if ($q -match '^[yY]') {
        $qemu = (Get-Command qemu-system-x86_64.exe -ErrorAction SilentlyContinue).Source
        if (-not $qemu) {
            foreach ($c in @("$env:ProgramFiles\qemu\qemu-system-x86_64.exe", "${env:ProgramFiles(x86)}\qemu\qemu-system-x86_64.exe")) {
                if (Test-Path $c) { $qemu = $c; break }
            }
        }
        if (-not $qemu) {
            Say 'QEMU가 설치되어 있지 않습니다.' Yellow
            if (Get-Command winget -ErrorAction SilentlyContinue) {
                if ($Ask) { $i = Read-Host 'winget으로 QEMU를 설치할까요? (y/n)' } else { Say 'winget으로 QEMU 자동 설치 중... (몇 분)' Cyan; $i = 'y' }
                if ($i -match '^[yY]') {
                    winget install --id SoftwareFreedomConservancy.QEMU -e --accept-package-agreements --accept-source-agreements
                    $c = "$env:ProgramFiles\qemu\qemu-system-x86_64.exe"
                    if (Test-Path $c) { $qemu = $c } else { Say '설치 위치를 못 찾았습니다. 설치 후 이 프로그램을 다시 실행하세요.' Yellow }
                }
            } else {
                Say '  https://qemu.weilnetz.de/w64/ 에서 QEMU 설치 후 다시 실행하세요.'
            }
        }
        if ($qemu) {
            # 가속(WHPX): 켜져 있으면 실제 CPU 가상화 사용 -> 수십 배 빠름
            $whpx = $false
            try { $whpx = ((Get-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform -ErrorAction Stop).State -eq 'Enabled') } catch { }
            if (-not $whpx) {
                Say ''
                Say '가속 기능(Windows 하이퍼바이저 플랫폼)이 꺼져 있어 가상 부팅이 매우 느립니다 (10분 이상).' Yellow
                Say '켜 두면 재부팅 후부터 1분 안에 부팅됩니다.' Yellow
                $e = Read-Host '가속 기능을 켤까요? (y = 켜기, 엔터 = 느린 모드로 진행)'
                if ($e -match '^[yY]') {
                    try {
                        Enable-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform -All -NoRestart -ErrorAction Stop | Out-Null
                        Say '가속 기능을 켰습니다. PC를 재부팅한 뒤 "헤놀로지_NAS_도구.bat" 실행 → 4번을 고르세요.' Green
                        Say '(USB는 이미 검증이 끝났으면 다시 쓸 필요 없습니다)' Green
                        return
                    } catch {
                        Say "가속 기능을 켜지 못했습니다: $($_.Exception.Message)  -> 느린 모드로 진행" Yellow
                    }
                }
            }
            Say ''
            if ($whpx) { Say '가속(WHPX) 사용 - 보통 1분 안에 RR이 올라옵니다.' Green }
            else       { Say '가속 없음 - 커널/initramfs 로딩에 10분 이상 걸릴 수 있습니다.' Yellow }
            Say 'QEMU 창에 RR 접속 안내(IP, 포트)가 나올 때까지 기다리세요.' Cyan
            Say '그다음 PC 브라우저에서  http://localhost:7681  을 열어 RR 메뉴가 보이면 성공입니다.' Cyan
            Say '메뉴만 확인하고 Build/설치는 하지 말고, QEMU 창을 닫으면 테스트가 끝납니다.' Yellow
            # USB를 QEMU에 직접 연결하면 Windows에서 '부팅 디스크를 읽을 수 없음'이 날 수 있어 복사본으로 부팅
            $copy = Join-Path $env:TEMP 'rr_usb_copy.img'
            $len = [long](Get-Disk -Number $n).Size
            $ref = Get-ChildItem $Work -Recurse -Filter 'rr.img' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
            if ($ref -and $ref.Length -lt $len) { $len = [long]$ref.Length }
            Say ''
            Say "USB 내용을 복사하는 중 ($(GB $len))..." Cyan
            $buf = New-Object byte[] (4MB); $pos = [long]0; $script:lastPct = -1
            $in = $null; $out = $null
            try {
                $in = [RawDisk]::Open($n, $false)
                $out = [IO.File]::Create($copy)
                while ($pos -lt $len) {
                    $need = [long][Math]::Min([long]$buf.Length, [long]($len - $pos))
                    $got = Read-Full $in $buf ([long]([Math]::Ceiling([double]$need / 512) * 512))
                    if ($got -lt $need) { throw "USB 읽기 오류 ($(GB $pos) 지점)" }
                    $out.Write($buf, 0, [int]$need); $pos += $need
                    Show-Pct 'USB 복사 중' $pos $len
                }
            } catch {
                Say "USB를 복사하지 못했습니다: $($_.Exception.Message)" Red
                return
            } finally {
                if ($in) { $in.Dispose() }
                if ($out) { $out.Dispose() }
                Write-Progress -Activity 'USB 복사 중' -Completed
            }
            $qa = @('-name', 'RR-USB-TEST', '-machine', 'q35', '-m', '4096', '-smp', '2')
            if ($whpx) { $qa += @('-accel', 'whpx,kernel-irqchip=off', '-accel', 'tcg') }
            $qa += @('-drive', "`"file=$copy,format=raw,if=ide`"",
                    '-boot', 'c',
                    '-nic', 'user,model=e1000,hostfwd=tcp:127.0.0.1:7681-:7681')
            try {
                Start-Process -FilePath $qemu -ArgumentList $qa -Wait
                Say '가상 부팅 테스트 종료 (USB 내용은 그대로입니다)' Green
            } catch {
                Say "QEMU 실행 실패: $($_.Exception.Message)" Red
            } finally { Remove-Item $copy -Force -ErrorAction SilentlyContinue }
        }
    }
}

# ---------------- 시작 메뉴 ----------------
if (-not $TestOnly -and -not $Make) {
    Banner '헤놀로지 로더 USB 도구' '로더 USB 만들기 / 만들어 둔 USB 가상 부팅 테스트'
    Write-Host ''
    Say '  [1] 로더 USB 만들기   (다운로드 → USB 쓰기 → 검증 → 가상 부팅 테스트)' White
    Say '  [2] 가상 부팅 테스트만 (이미 만든 USB를 QEMU로 부팅, USB에는 쓰지 않음)' White
    Write-Host ''
    $m = Read-Host '  번호 선택 (엔터 = 1)'
    if ($m -eq '2') { $TestOnly = $true }
}

# ---------------- 가상 부팅 테스트만 ----------------
if ($TestOnly) {
    $ProgressPreference = 'Continue'
    Banner '헤놀로지 로더 USB  가상 부팅 테스트' '만들어 둔 로더 USB를 QEMU 가상 PC로 부팅해 봅니다'
    Say '이미 만든 로더 USB를 이미지와 비교하고, QEMU 가상 PC로 부팅합니다. USB에는 아무것도 쓰지 않습니다.' Yellow
    Read-Host '로더 USB를 꽂았으면 엔터'
    $t = Pick-Disk '테스트할 USB 디스크 번호'
    if (-not $t) { Fail '취소했습니다.' }
    $img = Get-ChildItem $Work -Recurse -Filter 'rr.img' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if (-not $img) { $img = Get-ChildItem $Work -Recurse -Filter '*.img' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1 }
    $cmp = Read-Host '이미지와 내용 비교도 할까요? (y = 비교, 엔터 = 건너뛰고 바로 가상 부팅)'
    if ($img -and $cmp -match '^[yY]') {
        Head "USB 내용 비교 ($($img.FullName))"
        $res = Compare-UsbToImage $t.Number $img.FullName
        [void](Judge-Compare $res)
    } elseif (-not $img) { Say '비교할 이미지 파일이 없어 내용 비교는 건너뜁니다.' DarkGray }
    Show-PartLayout $t.Number
    Test-VirtualBoot $t.Number -NoAsk
    try { Stop-Transcript | Out-Null } catch { }
    Read-Host "`n엔터를 누르면 메뉴로 돌아갑니다"
    exit 0
}

# =====================================================================
Banner '헤놀로지 로더 USB 만들기' 'RR / ARC 로더 다운로드 → USB 쓰기 → 검증 → 가상 부팅 테스트'
Say '이 프로그램은 선택한 USB의 내용을 모두 지웁니다. 다른 USB/외장디스크는 빼 두세요.' Yellow

# ---------------- 1) 백업에서 기존 NAS 정보 읽기 ----------------
Head '1. 기존 NAS 정보 (백업 폴더에서 읽음)'
$script:cpu74 = $null
$info = [ordered]@{ Model=''; SN=''; MAC=''; DSM=''; CPU=''; Loader='' }
$bk = Get-ChildItem $Root -Directory -Filter 'nas_backup_*' -ErrorAction SilentlyContinue |
      Sort-Object Name -Descending |
      ForEach-Object { Join-Path $_.FullName 'nas_backup' } |
      Where-Object { Test-Path (Join-Path $_ 'REPORT.txt') } | Select-Object -First 1
if ($bk) {
    Say "백업 폴더: $bk"
    $cmd = Get-Content (Join-Path $bk 'loader\proc_cmdline.txt') -Raw -ErrorAction SilentlyContinue
    if ($cmd) {
        if ($cmd -match 'syno_hw_version=(\S+)') { $info.Model = $matches[1] }
        if ($cmd -match '\bsn=(\S+)')            { $info.SN    = $matches[1] }
        if ($cmd -match '\bmac1=(\S+)')          { $info.MAC   = $matches[1] }
    }
    $rep = Get-Content (Join-Path $bk 'REPORT.txt') -Raw -ErrorAction SilentlyContinue
    $pv = if ($rep -match 'productversion="([^"]+)"') { $matches[1] }
    $bn = if ($rep -match 'buildnumber="([^"]+)"')    { $matches[1] }
    $sf = if ($rep -match 'smallfixnumber="([^"]+)"') { $matches[1] }
    if ($pv) { $info.DSM = "$pv-$bn Update $sf" }
    if (-not $info.Model -and $rep -match 'upnpmodelname="([^"]+)"') { $info.Model = $matches[1] }
    $info.CPU = (Get-Content (Join-Path $bk 'system\cpu.txt') -ErrorAction SilentlyContinue | Select-Object -First 1)
    $fl = Get-Content (Join-Path $bk 'system\cpu_flags.txt') -Raw -ErrorAction SilentlyContinue
    if ($fl) { $script:cpu74 = ($fl -match 'bmi2=yes') -and ($fl -match 'movbe=yes') }
    $lst = (Get-ChildItem (Join-Path $bk 'loader') -Recurse -File -ErrorAction SilentlyContinue |
            ForEach-Object { Get-Content $_.FullName -Raw -ErrorAction SilentlyContinue }) -join "`n"
    if     ($lst -match '(?i)\barc[-_/ ]|AuxXxilium') { $info.Loader = 'ARC' }
    elseif ($lst -match '(?i)\brr[-_/ ]|RROrg|redpill recovery') { $info.Loader = 'RR' }
} else {
    Say '백업 폴더(nas_backup_*)를 찾지 못했습니다. 모델/SN/MAC은 로더 메뉴에서 직접 입력하세요.' DarkYellow
}
foreach ($k in $info.Keys) { Say ('  {0,-7}: {1}' -f $k, $(if ($info[$k]) { $info[$k] } else { '(모름)' })) }

# CPU 세대 판단 (DSM 7.3 부터 Intel 3세대/AMD Steamroller 이하 미지원)
$cpuOld = $null
$c = "$($info.CPU)"
if ($c) {
    $cpuOld = $false
    if ($c -match 'i[3579]-(\d{4,5})') { $n = $matches[1]; if ($n.Length -eq 4 -and [int]$n.Substring(0,1) -le 3) { $cpuOld = $true } }
    if ($c -match 'E3-12\d\d' -and $c -notmatch 'v[3-9]') { $cpuOld = $true }
    if ($c -match '(Pentium|Celeron).*\bG(\d{3,4})') { $g = [int]$matches[2]; if ($g -lt 1800 -or ($g -ge 2000 -and $g -lt 3000)) { $cpuOld = $true } }
    if ($c -match '\b(10[0-9]7U|8[0-9]7|B[89][0-9]{2})\b') { $cpuOld = $true }
    if ($c -match 'E5-\d{4}' -and $c -notmatch 'v[3-9]') { $cpuOld = $true }
    if ($c -match '(?i)AMD' -and $c -notmatch '(?i)Ryzen|EPYC|Athlon (Silver|Gold)|\d{4}G\b') { $cpuOld = $true }
    if ($c -match '(?i)Atom|J1[89]00|N2[89]\d\d|J3\d{3}|N3\d{3}') { $cpuOld = $null }   # 판단 보류
}

# ---------------- 2) 로더 종류 선택 ----------------
Head '2. 로더 선택'
$def = if ($info.Loader) { $info.Loader } else { 'RR' }
Say "  [1] RR  (RROrg/rr)"
Say "  [2] ARC (AuxXxilium/arc)"
Say "  [3] PC에 있는 이미지 파일 사용 (RR-CUSTOM 등으로 미리 만든 .img / .img.zip)"
$sel = Read-Host "번호 선택 (엔터 = $def, 기존 NAS와 같은 로더 권장)"
if (-not $sel) { $sel = if ($def -eq 'ARC') { '2' } else { '1' } }

$imgPath = $null
if ($sel -eq '3') {
    $p = (Read-Host '이미지 파일 경로 (탐색기에서 파일을 끌어다 놓아도 됨)').Trim('"', ' ')
    if (-not (Test-Path $p)) { Fail "파일이 없습니다: $p" }
    $zipPath = if ($p -match '\.zip$') { $p } else { $null }
    if (-not $zipPath) { $imgPath = $p }
    $tag = 'local'
} else {
    $repo = if ($sel -eq '2') { 'AuxXxilium/arc' } else { 'RROrg/rr' }
    $kind = if ($sel -eq '2') { 'ARC' } else { 'RR' }
    Say "GitHub에서 $repo 릴리스 목록을 가져오는 중..."
    $h = @{ 'User-Agent' = 'xpe-usb-maker'; 'Accept' = 'application/vnd.github+json' }
    $rels = $null
    try { $rels = Invoke-RestMethod -Uri "https://api.github.com/repos/$repo/releases?per_page=30" -Headers $h }
    catch { Say "인터넷 연결 안 됨 -> 이미 받아 둔 이미지를 찾습니다 ($Work)" Yellow }
  if (-not $rels) {
    $locals = @(Get-ChildItem $Work -Recurse -Filter '*.img.zip' -ErrorAction SilentlyContinue | Where-Object { $_.Directory.Name -like "$kind-*" } | Sort-Object FullName -Descending)
    if ($locals.Count -eq 0) { Fail "받아 둔 $kind 이미지가 없습니다. 인터넷이 될 때 한 번 실행해서 받아 두세요." }
    for ($i = 0; $i -lt $locals.Count; $i++) { Say ('  [{0}] {1}  ({2})' -f ($i + 1), $locals[$i].Directory.Name, $locals[$i].Name) }
    $k = Read-Host '사용할 번호 (엔터 = 1)'
    $zipPath = if ($k) { $locals[[int]$k - 1].FullName } else { $locals[0].FullName }
    if (-not $zipPath) { Fail '잘못된 번호입니다.' }
    $tag = 'local'
  } else {

    $list = @()
    foreach ($r in $rels) {
        if ($r.prerelease -or $r.draft) { continue }
        $assets = @($r.assets | Where-Object { $_.name -match '\.img\.zip$' -and $_.name -notmatch '(?i)update|vmdk|ova|vhd' })
        if ($assets.Count -eq 0) { continue }
        $d = $r.published_at
        if ($d -isnot [datetime]) { $d = [datetime]::Parse("$d", [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AdjustToUniversal) }
        $age = [int]([datetime]::UtcNow - $d.ToUniversalTime()).TotalDays
        $list += [pscustomobject]@{ Tag = $r.tag_name; Date = $d.ToString('yyyy-MM-dd'); Age = $age; Assets = $assets; Body = "$($r.body)" }
        if ($list.Count -ge 8) { break }
    }
    if ($list.Count -eq 0) { Fail '사용할 수 있는 정식 릴리스를 찾지 못했습니다.' }
    $recIdx = 0
    for ($i = 0; $i -lt $list.Count; $i++) { if ($list[$i].Age -ge $MIN_AGE_DAYS) { $recIdx = $i; break } }

    Head "$kind 정식 릴리스 (최근 $($list.Count)개)"
    for ($i = 0; $i -lt $list.Count; $i++) {
        $mark = if ($i -eq $recIdx) { '  <- 권장 (출시 후 ' + $MIN_AGE_DAYS + '일 이상 지난 최신 정식판)' } else { '' }
        Say ('  [{0}] {1,-10} {2}  ({3}일 전){4}' -f ($i + 1), $list[$i].Tag, $list[$i].Date, $list[$i].Age, $mark) $(if ($i -eq $recIdx) { 'Green' } else { 'Gray' })
    }
    Say ''
    Say "--- 권장 버전 릴리스 노트 (앞부분) ---" DarkCyan
    ($list[$recIdx].Body -split "`n" | Where-Object { $_.Trim() } | Select-Object -First 14) | ForEach-Object { Say "  $_" DarkGray }
    $k = Read-Host "`n사용할 번호 (엔터 = 권장 [$($recIdx + 1)])"
    $pick = if ($k) { $list[[int]$k - 1] } else { $list[$recIdx] }
    if (-not $pick) { Fail '잘못된 번호입니다.' }

    $asset = $pick.Assets[0]
    if ($pick.Assets.Count -gt 1) {
        for ($i = 0; $i -lt $pick.Assets.Count; $i++) { Say ('  [{0}] {1} ({2})' -f ($i + 1), $pick.Assets[$i].name, (GB $pick.Assets[$i].size)) }
        $k = Read-Host '이미지 파일 선택 (엔터 = 1)'
        if ($k) { $asset = $pick.Assets[[int]$k - 1] }
    }
    $tag = $pick.Tag
    $dir = Join-Path $Work "$kind-$tag"
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $zipPath = Join-Path $dir $asset.name
    $expect = if ("$($asset.digest)" -match '^sha256:([0-9a-fA-F]{64})$') { $matches[1].ToLower() } else { $null }

    $have = (Test-Path $zipPath) -and ((Get-Item $zipPath).Length -eq $asset.size)
    if (-not $have) {
        Head "다운로드: $($asset.name) ($(GB $asset.size)) - 몇 분 걸릴 수 있습니다"
        try {
            $ProgressPreference = 'Continue'
            Start-BitsTransfer -Source $asset.browser_download_url -Destination $zipPath -DisplayName $asset.name
        } catch {
            Say 'BITS 다운로드 실패 -> 일반 다운로드로 재시도' DarkYellow
            $wc = New-Object Net.WebClient; $wc.Headers.Add('User-Agent', 'xpe-usb-maker')
            $wc.DownloadFile($asset.browser_download_url, $zipPath)
        } finally { $ProgressPreference = 'SilentlyContinue' }
    } else { Say "이미 받은 파일 사용: $zipPath" }

    if ((Get-Item $zipPath).Length -ne $asset.size) { Remove-Item $zipPath -Force; Fail '다운로드 크기가 맞지 않습니다. 다시 실행하세요.' }
    if ($expect) {
        Say 'SHA256 확인 중...'
        $got = (Get-FileHash $zipPath -Algorithm SHA256).Hash.ToLower()
        if ($got -ne $expect) { Remove-Item $zipPath -Force; Fail "SHA256 불일치! 손상되었거나 변조된 파일입니다.`n 기대값 $expect`n 실제값 $got" }
        Say "SHA256 일치 ($got)" Green
    } else {
        Say 'GitHub가 이 파일의 SHA256 값을 제공하지 않아 크기만 확인했습니다.' DarkYellow
    }
  }
}

# ---------------- zip 풀기 ----------------
if (-not $imgPath) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $z = [IO.Compression.ZipFile]::OpenRead($zipPath)
    try {
        $e = $z.Entries | Where-Object { $_.FullName -match '\.img$' } | Sort-Object Length -Descending | Select-Object -First 1
        if (-not $e) { Fail 'zip 안에 .img 파일이 없습니다.' }
        $imgPath = Join-Path (Split-Path $zipPath) $e.Name
        if (-not (Test-Path $imgPath) -or (Get-Item $imgPath).Length -ne $e.Length) {
            Say "압축 해제: $($e.Name) ($(GB $e.Length))"
            [IO.Compression.ZipFileExtensions]::ExtractToFile($e, $imgPath, $true)
        }
    } finally { $z.Dispose() }
}
$imgLen = (Get-Item $imgPath).Length
Say "쓸 이미지: $imgPath ($(GB $imgLen))" Green

# ---------------- 3) 진행 표시 켜기 ----------------
$ProgressPreference = 'Continue'

# ---------------- 3) 대상 USB 선택 및 쓰기 ----------------
Head '3. 로더를 쓸 USB 선택'
Say '새 USB(8GB 이상 권장)를 꽂으세요. 다른 USB/외장디스크는 빼 두세요.'
Read-Host 'USB를 꽂았으면 엔터'
$t = Pick-Disk '로더를 쓸 디스크 번호'
if (-not $t) { Fail '취소했습니다.' }
if ($t.Size -lt $imgLen) { Fail "USB 용량($(GB $t.Size))이 이미지($(GB $imgLen))보다 작습니다." }

Say ''
Say ("  디스크 {0}  {1}  {2}  의 모든 데이터가 지워집니다." -f $t.Number, $t.FriendlyName, (GB $t.Size)) Red
if ($t.Size -gt 128GB) { Say '  128GB가 넘습니다. USB 메모리가 아니라 외장 HDD/SSD일 수 있습니다!' Red }
$ok = Read-Host '맞으면 대문자로 YES 입력'
if ($ok -cne 'YES') { Fail '취소했습니다.' }
if ($t.Size -gt 128GB) {
    $ok2 = Read-Host '정말 이 큰 디스크가 맞으면 ERASE 입력'
    if ($ok2 -cne 'ERASE') { Fail '취소했습니다.' }
}

Say '기존 파티션 삭제...'
try { Set-Disk -Number $t.Number -IsOffline $false -ErrorAction Stop } catch { }
try { Set-Disk -Number $t.Number -IsReadOnly $false -ErrorAction Stop } catch { }
try { Clear-Disk -Number $t.Number -RemoveData -RemoveOEM -Confirm:$false -ErrorAction Stop; Say '  파티션 삭제 완료' }
catch { Say "  Clear-Disk: $($_.Exception.Message)  (빈 USB면 정상, 계속 진행)" DarkGray }
Start-Sleep -Seconds 2
if (@(Get-Partition -DiskNumber $t.Number -ErrorAction SilentlyContinue).Count -gt 0) {
    Fail '파티션을 지우지 못했습니다. 탐색기 등에서 USB를 열고 있으면 닫고 다시 실행하세요.'
}

Say 'USB를 쓰기용으로 여는 중...'
$src = [IO.File]::OpenRead($imgPath)
try { $dsk = [RawDisk]::Open($t.Number, $true) }
catch { $src.Dispose(); $m = $_.Exception.Message; Fail ("USB를 쓰기용으로 열지 못했습니다: $m`n" + (Explain-Win32 $m)) }
Say '이미지 쓰는 중... (앞부분 1MB는 마지막에 써서 Windows가 중간에 간섭하지 않게 함)'
$script:lastPct = -1
$buf = New-Object byte[] (4MB)
$headLen = [Math]::Min([long]1MB, [long]$imgLen)
try {
    $src.Position = $headLen; $dsk.Position = $headLen; $done = $headLen
    while ($true) {
        $r = Read-Full $src $buf ($imgLen - $src.Position)
        if ($r -le 0) { break }
        $w = Pad512 $buf $r
        $dsk.Write($buf, 0, $w); $done += $r
        Show-Pct 'USB에 쓰는 중' $done $imgLen
    }
    $src.Position = 0; $dsk.Position = 0
    $r = Read-Full $src $buf $headLen
    $w = Pad512 $buf $r
    $dsk.Write($buf, 0, $w)
    $dsk.Flush()
} catch {
    $m = $_.Exception.Message
    Fail ("쓰기 실패 ($(GB $done) 지점): $m`n" + (Explain-Win32 $m))
} finally { $src.Dispose(); $dsk.Dispose(); Write-Progress -Activity 'USB에 쓰는 중' -Completed }

Say '쓰기 완료. 검증 중 (USB를 다시 읽어서 이미지와 한 바이트씩 비교)...'
$res = Compare-UsbToImage $t.Number $imgPath
try { [RawDisk]::Refresh($t.Number) } catch { }
$j = Judge-Compare $res
if ($j -eq 2) { Fail '검증 실패. 위 목록을 캡처해서 보여주세요.' }

Show-PartLayout $t.Number
Test-VirtualBoot $t.Number -NoAsk

# ---------------- 다음 단계 안내 ----------------
Head '완료 - 다음 단계'
Say '※ Windows가 "디스크를 포맷해야 합니다" 창을 띄우면 반드시 [취소]를 누르세요.' Yellow
Say '1. USB를 안전하게 제거하고 NAS에 꽂아 USB로 부팅 (BIOS 부팅 순서 1순위 = USB)'
Say '2. PC 브라우저에서 로더 화면 접속 (NAS 모니터나 로더 화면에 나오는 주소, 보통 http://NAS_IP:7681)'
if ($cpuOld -eq $true) {
    Say '3. 로더 메뉴에서 모델 선택: DS3622xs+ (구형 CPU에서 가장 안정적. DS918+/DS920+/SA6400 등은 부팅 불가 가능)' Green
    if ($info.Model -and $info.Model -ne 'DS3622xs+') { Say "   (기존 모델 $($info.Model) -> DS3622xs+ 로 바꾸면 SN/MAC은 로더가 새로 생성한 값 사용)" }
} else {
    Say "3. 로더 메뉴에서 모델 선택: $(if ($info.Model) { $info.Model } else { '(기존 모델과 동일하게)' })"
}
if ($info.SN -and -not ($cpuOld -eq $true -and $info.Model -ne 'DS3622xs+'))  { Say "   SN : $($info.SN)" }
if ($info.MAC -and -not ($cpuOld -eq $true -and $info.Model -ne 'DS3622xs+')) { Say "   MAC: $($info.MAC)" }
Say '4. DSM 버전 선택 (보안 패치가 들어간 빌드 이상):'
if ($cpuOld -eq $true) {
    Say "   CPU [$($info.CPU)] 는 DSM 7.3 이상을 지원하지 않습니다." Red
    Say '   -> DSM 7.2.2-72806 Update 9 이상 (또는 7.2.1-69057 Update 12 이상)' Green
    Say '   -> RR을 쓴다면 26.4.0 이상 버전 사용 (구형 CPU + DSM 7.2 호환 수정 포함)' Green
} elseif ($cpuOld -eq $false) {
    Say '   -> DSM 7.2.2-72806 Update 9 이상, 또는 7.3.2-86009 Update 4 이상' Green
    Say '      (로더 릴리스 노트에서 해당 버전 지원 확인. 가장 무난한 것은 7.2.2 Update 9)'
    if ($script:cpu74 -eq $true) {
        Say '   -> 이 CPU는 DSM 7.4 조건(BMI2+MOVBE)도 충족. 7.4.1-90080 계열도 선택 가능' Green
        Say '      단, DS918+ 등 x18 이하 모델은 7.4.1 대상이 아님 -> 7.4를 쓰려면 DS923+/DS3622xs+/SA6400 등 신형 모델로 빌드'
    } elseif ($script:cpu74 -eq $false) {
        Say '   -> 이 CPU는 BMI2/MOVBE가 없어 DSM 7.4 불가 (7.3 이하 사용)' Yellow
    }
} else {
    Say "   CPU 세대 판단 불가 [$($info.CPU)] - 확실하지 않으면 DSM 7.2.2-72806 Update 9 이상 사용" Yellow
}
Say '   로더 목록에 최신 Update 빌드가 없으면 기본 빌드 설치 후 DSM 제어판 > 수동 업데이트로 올리세요.'
Say '5. Build -> Boot -> 브라우저로 http://NAS_IP:5000 에서 DSM 설치 (가이드 5단계 이어서)'
try { Stop-Transcript | Out-Null } catch { }
Read-Host "`n엔터를 누르면 메뉴로 돌아갑니다"
