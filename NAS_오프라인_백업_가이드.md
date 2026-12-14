# 헤놀로지 NAS 랜섬웨어 복구 최종 가이드

버전: v1.1.4 (2026-12-14)

내 환경 기준 결정 사항
- CPU i7-2600 (2세대) → DSM 7.3 / 7.4 불가
- 로더: RR 26.9.0 (구형 CPU + DSM 7.2 호환 수정 포함된 26.4.0 이후 버전)
- 모델: DS3622xs+
- DSM: 7.2.2-72806 + Update 9 (이번 랜섬웨어 취약점이 모두 막힌 빌드)

폴더: C:\Download\nas_recovery\   (다른 폴더여도 됨, 파일들만 한 폴더에)
- 헤놀로지_NAS_도구.bat ........ 이것만 더블클릭 → 메뉴
      [1] NAS 설정 백업     [2] NAS 설정 복원
      [3] 로더 USB 만들기   [4] USB 가상 부팅 테스트
      [5] 도구 업데이트
- nas_tool.ps1, run_nas_backup.ps1, run_nas_restore.ps1, make_xpe_usb.ps1 ... 메뉴가 쓰는 본체
- nas_backup.sh, nas_restore.sh ... NAS에서 실행될 스크립트
- NAS_오프라인_백업_가이드.md .. 이 문서

=======================================================================
## 0. 리허설 (회사/집 어디서든, 인터넷 되는 지금)
=======================================================================

오프라인에서 처음 실행하다 막히지 않도록, 리눅스 서버(Oracle 서버)를 가짜 NAS로 써서
백업 → 복원 전체 흐름을 미리 돌려 봅니다. 서버에는 아무 변경도 하지 않습니다.

1. 헤놀로지_NAS_도구.bat → [1]
   - 주소: Oracle 서버 IP (또는 ~/.ssh/config 의 호스트 별칭), 포트: 22, 아이디: ubuntu 등
   - 서버 설정을 읽기만 해서 nas_backup_날짜 폴더가 생기면 성공
   - (시놀로지 전용 항목은 not found 로 나오는 게 정상)
   - 마지막 질문에서 y → 서버 /tmp 임시 파일 정리
2. 헤놀로지_NAS_도구.bat → [2]
   - 방금 만든 백업 선택 → 항목 전부 Y → 모드 [1] 테스트 → 같은 서버 주소
   - "테스트 완료" + 복원 목록이 나오면 성공 (서버의 /tmp/nas_restore_test 아래에만 생성)
   - 확인 후 서버에서:  sudo rm -rf /tmp/nas_restore_test
3. 회사 PC에서 했다면 생긴 nas_backup_* 폴더/tgz는 지우기 (서버 설정·토큰 포함)

→ 두 개가 다 되면 오프라인 NAS에서도 같은 방식으로 동작합니다.

=======================================================================
## A. 지금 (집 PC, 인터넷 되는 동안) 준비
=======================================================================

1. 위 파일들을 C:\Download\nas_recovery\ 에 저장
   (회사 PC에서 받은 loader\RR-26.9.0\ 폴더가 있으면 같은 위치에 복사 → 재다운로드 생략)
2. ssh 확인 (PowerShell):   ssh -V      → "OpenSSH_..." 나오면 OK
3. 헤놀로지_NAS_도구.bat → [3] 한 번 실행 → RR 선택 → 26.9.0 다운로드·SHA256 확인까지만 하고,
   "USB를 꽂았으면 엔터"에서 창 닫기  (이미지를 미리 받아 두는 목적)
   가상 부팅 테스트를 하려면 QEMU도 미리 설치:  winget install --id SoftwareFreedomConservancy.QEMU -e
4. Synology Assistant 설치 (Synology 다운로드 센터 > 데스크톱 유틸리티)
5. DSM 파일 미리 받기 (Synology 다운로드 센터 > DS3622xs+ > 운영 체제)
   - DSM 7.2.2-72806 (.pat)
   - DSM 7.2.2-72806 Update 9 (.pat)
   → C:\Download\nas_recovery\dsm\ 에 보관
6. 2번(거실) 공유기 관리 페이지:
   - NAS로 가는 포트포워딩 전부 삭제 (5000, 5001, 22, 443, 5275(rclone rc), 32400(Plex), FF 등 도커 포트)
     ※ 외부에서 NAS SSH 접속이 되던 상태 = 22번이 열려 있었음
   - UPnP 끄기
   - DHCP 목록에서 NAS IP 메모: ______________
7. GitHub: Settings > Developer settings > Personal access tokens, SSH and GPG keys
   → NAS에서 쓰던 토큰/키 삭제
8. NAS 관리자 아이디/비밀번호 확인

=======================================================================
## B. 오프라인 로컬망 만들기
=======================================================================

방법 1 (쉬움, 추천): 2번 공유기의 인터넷(모뎀) 선만 뽑기 → IP 그대로, 집 전체 인터넷만 끊김
방법 2: 1번↔2번 연결선 분리 → 1번은 DHCP가 없어서 NAS가 169.254.x.x 로 잡힐 수 있음

NAS 랜선을 1번 공유기에 꽂고 2~3분 대기 →  ping NAS_IP
- 응답 없으면 Synology Assistant로 IP 확인
- NAS가 169.254.x.x, PC가 192.168.x.x 라면 PC에 보조 IP 추가 (관리자 PowerShell):
      Get-NetAdapter
      New-NetIPAddress -InterfaceAlias "이더넷" -IPAddress 169.254.10.10 -PrefixLength 16
  작업 후 제거:
      Remove-NetIPAddress -IPAddress 169.254.10.10 -Confirm:$false

=======================================================================
## C. SSH 켜기
=======================================================================

브라우저 http://NAS_IP:5000 로그인 → 제어판 > 터미널 및 SNMP > SSH 서비스 활성화 > 적용
- 로그인 계정은 administrators 그룹이어야 함
- 로그인 자체가 안 되면(비밀번호 변경됨 등) 백업 포기 → E로. rclone gds는 Oracle 서버 것 사용

=======================================================================
## D. 백업 실행
=======================================================================

    헤놀로지_NAS_도구.bat → [1]

- NAS IP 입력 (엔터 = 192.168.0.13 / 지난번 값, 응답 없으면 다시 입력 가능), 아이디 입력
- 비밀번호 4번 입력 (화면에 안 보이는 게 정상)
- 끝나면 화면에 SUMMARY / SECURITY CHECK 요약이 나오고, 마지막에 NAS 임시 파일 정리 여부를 물음
- 끝나면 nas_backup_날짜\nas_backup\ 폴더와 REPORT.txt 가 열림

확인 (REPORT.txt 맨 아래 SUMMARY 먼저)
- [gds] remote FOUND ................. rclone.conf 확보 (없으면 Oracle 서버 것 사용)
- rclone\rclone_processes.txt ........ 실제 마운트 명령어 (옵션 포함)
- scheduler\scheduler_tasks.txt ...... 부팅 시 작업 스케줄러
- docker\docker_run_commands.txt ..... 컨테이너 재생성 명령 (FF, Kodi DB)
- docker\docker_inspect.json ......... 도커 설정 원본
- files\volume1\docker\ .............. 컨테이너 설정 폴더 (암호화 안 된 것만)
- encrypted_found.txt ................ 못 살린 파일 목록
- 맨 위 "0. SYSTEM" .................. 감염 당시 DSM 버전, CPU

→ 메모장에서 글자가 정상이면 OK. tgz 파일은 USB 등에 한 부 더 복사.
주의: 백업의 .sh 는 실행하지 말고 읽기만. docker_run_commands.txt 에는 토큰이 들어 있음.

=======================================================================
## E. 로더 USB 만들기 (오프라인에서도 가능)
=======================================================================

1. 지워도 되는 새 USB(8~32GB)를 PC에 꽂기 (다른 USB/외장디스크는 빼기)
2. 헤놀로지_NAS_도구.bat → [3]
   - 백업 정보(모델/SN/MAC/DSM/CPU) 표시
   - 로더: 엔터(RR) → 인터넷이 없으면 받아 둔 RR-26.9.0 자동 사용
   - 3단계: 새 USB 디스크 번호 입력 → YES → 쓰기 → "검증 성공" 또는 "경미" 확인
3. 검증 후 USB 파티션 구조가 표시됨 (파티션 몇 개 + 드라이브 문자 1개 정도면 정상)
4. 이어서 자동으로 가상 부팅 테스트: QEMU가 없으면 자동 설치(인터넷 필요) → QEMU 창에서
   RR 부팅 → 브라우저 http://localhost:7681 에서 RR 메뉴가 보이면 성공.
   Build 하지 말고 QEMU 창 닫기 (USB에는 아무것도 안 씀)
5. Windows가 "포맷하시겠습니까?" 물으면 반드시 [취소]
6. 마지막 화면에 DS3622xs+ / DSM 7.2.2 Update 9 안내가 나오면 정상

=======================================================================
## F. NAS 초기화 (오프라인)
=======================================================================

주의: "모든 데이터 지우기"는 미디어·문서·암호화된 파일까지 모두 지우며 되돌릴 수 없음.
백업 도구는 설정만 가져오고 공유폴더 파일은 백업하지 않으므로, 실행 전에 결정할 것
- 암호화되지 않은 파일 → 외장 디스크로 먼저 복사
- 암호화된 파일을 나중에 풀어 볼 생각 → 기존 디스크는 빼서 보관하고 새 디스크에 설치
  (이 경우 1번은 건너뛰고, 전원을 끈 뒤 디스크 교체)

1. http://NAS_IP:5000 → 제어판 > 업데이트 및 복원 > 시스템 재설정 > "모든 데이터 지우기"
2. 재부팅되면 전원 끄기
3. 기존 로더 USB 빼고 새 USB 꽂기 (기존 USB는 보관만, 다시 쓰지 않기)

=======================================================================
## G. 로더 빌드 + DSM 설치
=======================================================================

이 시점부터는 인터넷을 다시 연결해도 됩니다.
(디스크는 지워졌고, A-6에서 포트포워딩을 지웠으므로 외부에서 들어올 길이 없음)

1. NAS를 USB로 부팅 (BIOS 부팅 순서 1순위 = USB)
2. PC 브라우저로 RR 메뉴 접속 (NAS 화면/모니터에 나오는 주소, 보통 http://NAS_IP:7681)
3. RR 메뉴
   - 모델: DS3622xs+
   - 버전: 7.2 → 7.2.2-72806 (목록에 Update 9 빌드가 있으면 그것)
   - SN/MAC: 자동 생성 값 사용 (기존 모델이 DS3622xs+였다면 기존 값 써도 됨)
   - Build → Boot
4. 브라우저 http://NAS_IP:5000 → DSM 설치 → "수동 설치"로 dsm\ 폴더의 7.2.2-72806 .pat
5. 저장소 풀 / 볼륨 새로 생성
6. QuickConnect, Synology 계정, "DSM 구성 백업(.dss) 복원"은 모두 건너뛰기
7. 가장 먼저: 제어판 > 업데이트 및 복원 > 수동 DSM 업데이트 → Update 9 .pat
   - 재부팅 후 정보 센터에서 "7.2.2-72806 Update 9" 확인
   - 업데이트 후 부팅이 안 되면: USB로 RR 메뉴 진입 → Build → Boot 다시
8. DSM 자동 업데이트는 끄기 (헤놀로지에서 로더 미지원 버전이 자동 설치되면 부팅 불가)
   대신 업데이트 소식이 나오면 RR 지원 확인 후 수동으로 바로 적용

※ PC에서 ssh 재접속 시 "REMOTE HOST IDENTIFICATION HAS CHANGED" →  ssh-keygen -R NAS_IP

=======================================================================
## H. 보안 설정 (서비스 복구 전에)
=======================================================================

- 새 관리자 계정(추측 어려운 이름 + 긴 비밀번호), admin/guest 비활성
- 개인 > 보안 > 2단계 인증(OTP)
- 제어판 > 보안 > 계정 보호(자동 차단), 방화벽 켜기
- 제어판 > 외부 액세스 > 라우터 구성: UPnP 사용 안 함
- SSH는 필요할 때만 켜기
- 패키지 센터 > Snapshot Replication → 공유폴더 스냅샷 일정 + 변경 불가(immutable) 스냅샷
- 밖에서 접속이 필요하면 포트포워딩 대신 Tailscale/WireGuard VPN

=======================================================================
## I. 서비스 복구
=======================================================================

0. 헤놀로지_NAS_도구.bat → [2]  (Container Manager 설치 후, 인터넷 연결 상태)
   - 백업 선택 → 항목 선택 → 먼저 [1] 테스트로 한 번 → 결과 확인 후 [2] 실제 복원(RESTORE 입력)
   - 자동 복원: /volume1/docker 설정 폴더(설정·데이터 파일만), rclone.conf, rclone 서비스
     (서비스는 --rc-no-auth / --rc-addr / --no-check-certificate 를 빼고, 'rclone mount' 명령인 것만 등록)
   - 공격자가 손댔을 수 있어 복원하지 않음: 실행 파일·스크립트(.sh .py, 실행권한 파일 등),
     rclone 실행 파일 → 도커 이미지(ghcr.io/wiserain/rclone)나 공식 rclone 으로 새로 설치,
     FF 플러그인 등은 원래 배포처에서 다시 설치
   - 수동: 컨테이너 생성, 작업 스케줄러, 토큰 재발급

1. rclone 마운트 2개 (원래 systemd 서비스로 돌던 것)
   - mygd:   → /volume1/googledrive   (설정: /volume1/docker/mygd/ 아래 rclone.conf)
   - google: → /volume1/rclone/gds    (설정: /volume1/rclone/ 아래, --drive-gds-mode 사용)
   - gds 마운트는 수정판 rclone이 필요 → ghcr.io/wiserain/rclone 도커 이미지 사용 (아래 도커 방식)
     * 감염된 NAS에서 백업한 rclone 실행 파일(files\bin\rclone 등)은 변조됐을 수 있으므로 쓰지 않기
   - 서비스 파일: 백업 scheduler\unit_rclone.*.txt 의 ExecStart 를 기준으로 다시 만들기
     /etc/systemd/system/rclone.gds.service, rclone.mygd.service → systemctl enable --now
   - 다시 만들 때 바꿀 옵션 (보안):
     * --rc-no-auth --rc-addr=:5275  → 빼거나  --rc-addr=127.0.0.1:5275 --rc-user=.. --rc-pass=..
       (인증 없는 rc 를 모든 주소에 열면, 그 포트에 닿는 누구나 root 권한으로 파일 읽기/쓰기 가능)
     * --no-check-certificate → 삭제
   - 도커 방식(권장): ghcr.io/wiserain/rclone 이미지에 수정판 rclone 포함 → 바이너리 보관 불필요
     * 경로는 /volume1/docker/gds2/... , 마운트 지점 /volume1/gds2 로 변경
     * ports 는 "127.0.0.1:5584:5574" 처럼 내부에서만 열기
     * :shared 마운트를 위해 작업 스케줄러(부트업, root)에  mount --make-shared /volume1  등록
     * rclone.conf 의 gds_apikey(SJVA)·client_secret 은 유출됐다고 보고 새로 발급 → Oracle 서버도 교체
   - 확인:  rclone lsd google:   /   rclone lsd mygd:
   - 권장: 구글 토큰 재인증 (rclone config reconnect google: / mygd:) → Oracle 서버 쪽도 갱신
2. Docker
   - 패키지 센터 > Container Manager 설치
   - files\volume1\docker\... 설정 폴더를 /volume1/docker/ 에 복원
   - docker_run_commands.txt 참고해서 FF / Kodi DB 컨테이너 재생성
   - GitHub 토큰 환경변수는 새 토큰으로 교체
   - 컨테이너 포트는 외부로 포트포워딩 하지 않기
3. GitHub 새 토큰으로 첫 푸시 확인 (.L0CK3D 없는지)
4. PC Google Drive 실행 → G: 동기화 확인
5. B-방법2로 PC에 보조 IP를 추가했다면 제거

=======================================================================
## 부록: 자동 백업이 실패할 때 수동 백업
=======================================================================

ssh 아이디@NAS_IP  접속 후 한 줄씩 실행, 화면 내용을 메모장에 복사

    sudo -i
    cat /proc/cmdline
    grep -m1 'model name' /proc/cpuinfo
    ps -ef | grep [r]clone
    find / -xdev -name 'rclone.conf*' 2>/dev/null
    cat /root/.config/rclone/rclone.conf
    sqlite3 -line /usr/syno/etc/esynoscheduler/esynoscheduler.db "SELECT * FROM task;"
    cat /etc/crontab
    docker ps -a
    docker inspect $(docker ps -aq)
    cat /volume1/@docker/containers/*/hostconfig.json

(docker 명령이 없으면 /usr/local/bin/docker 로)
