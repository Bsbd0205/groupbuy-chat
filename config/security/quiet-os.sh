#!/usr/bin/env bash
# 앱 서버에서 Ubuntu 가 스스로 외부 https 로 접속하는 기능을 끈다 (시나리오 S4 후속, scenarios/S4-egress-secret-leak.md)
#
# web 서브넷은 외부 https 를 ACL 로 막았다. 그런데 아래 기능들이 하루 수십 번 443 으로 접속하려다 막혀
# 외부 통신 감시(UnexpectedEgress)가 하루 36회 울렸다(2026-12-05 15:06 ~ 12-06 14:30, 진짜 시도는 3회).
# 앱 서버에는 필요 없는 기능이고, 켜 두면 진짜 유출 알림이 소음에 묻힌다.
#   motd-news(로그인 화면 뉴스), fwupd-refresh(펌웨어 정보), 91-release-upgrade(새 릴리스 확인),
#   apt news·ESM 캐시(Ubuntu Pro), update-notifier-download
# 보안 업데이트(unattended-upgrades)는 Ubuntu 저장소 http(80)를 쓰므로 영향 없음.
# deploy.sh 가 외부 통신 감시를 설치할 때 실행한다. 여러 번 실행해도 결과가 같다.
set -euo pipefail

for t in motd-news.timer fwupd-refresh.timer update-notifier-download.timer; do
  systemctl disable --now "$t" >/dev/null 2>&1 || true
done
# 타이머 말고 다른 경로(apt hook, 로그인)로도 실행되므로 서비스 자체를 막음
for s in motd-news.service fwupd-refresh.service esm-cache.service apt-news.service update-notifier-download.service; do
  systemctl mask "$s" >/dev/null 2>&1 || true
done
# 로그인 때 motd 스크립트가 직접 접속하는 것
[[ -f /etc/default/motd-news ]] && sed -i 's/^ENABLED=.*/ENABLED=0/' /etc/default/motd-news
[[ -f /etc/update-manager/release-upgrades ]] && sed -i 's/^Prompt=.*/Prompt=never/' /etc/update-manager/release-upgrades
if command -v pro >/dev/null 2>&1; then
  pro config set apt_news=false >/dev/null 2>&1 || true
fi
echo "외부 접속 기능 끔: motd-news=$(grep -oP '^ENABLED=\K.*' /etc/default/motd-news 2>/dev/null || echo -), release-upgrade=$(grep -oP '^Prompt=\K.*' /etc/update-manager/release-upgrades 2>/dev/null || echo -), fwupd-refresh=$(systemctl is-enabled fwupd-refresh.timer 2>/dev/null || true)"
