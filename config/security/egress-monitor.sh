#!/usr/bin/env bash
# 외부 통신 감시 (앱 서버). 시나리오 S4 대응으로 추가 — scenarios/S4-egress-secret-leak.md
#
#   egress-monitor.sh apply    iptables 규칙 설치 (부팅 때 gbchat-egress.service 가 실행, 여러 번 실행해도 같음)
#   egress-monitor.sh export   카운터를 node-exporter textfile 지표로 기록 (gbchat-egress-metrics.timer 가 30초마다)
#
# 서버 자신(OUTPUT)과 컨테이너(DOCKER-USER)에서 VPC 밖으로 나가는 "새 연결" 중 허용 목록이 아닌 것을 센다.
# 허용: VPC 내부(ACL 과 같은 대역), Docker 브리지, DNS(53), NTP(123), 패키지 저장소 http(80).
# 10.0.0.0/8 전체를 허용하지 않는 이유: DKU 에서는 다른 VPC·공인 주소도 10.x 라, ACL 이 막는 시도가 알림 없이 지나감
# 막는 것은 Terraform 의 서브넷 ACL 이 맡고(web 서브넷은 허용 목록 밖 송신 거부), 여기서는 시도를 세고 기록만 한다.
# ACL 은 가상 라우터에서 막으므로, 막혀도 이 서버에서 패킷은 나가고 시도가 보인다.
set -euo pipefail
CHAIN=GBCHAT_EGRESS
PROM=/var/lib/prometheus/node-exporter/gbchat_egress.prom
VPC_CIDR=${VPC_CIDR:-10.10.0.0/16} # terraform var.vpc_cidr 와 같게
HOOKS=(OUTPUT DOCKER-USER)

apply() {
  iptables -N "$CHAIN" 2>/dev/null || iptables -F "$CHAIN"
  local net
  for net in "$VPC_CIDR" 172.16.0.0/12 127.0.0.0/8; do iptables -A "$CHAIN" -d "$net" -j RETURN; done
  iptables -A "$CHAIN" -p udp --dport 53 -j RETURN
  iptables -A "$CHAIN" -p tcp --dport 53 -j RETURN
  iptables -A "$CHAIN" -p udp --dport 123 -j RETURN
  iptables -A "$CHAIN" -p tcp --dport 80 -j RETURN
  # 여기까지 온 것 = 예상하지 못한 외부 통신. 커널 로그에 남기고(분당 6건까지) 센다
  iptables -A "$CHAIN" -m limit --limit 6/min --limit-burst 10 -j LOG --log-prefix "GBCHAT-EGRESS " --log-level 4
  iptables -A "$CHAIN" -j RETURN -m comment --comment "unexpected"
  local hook
  for hook in "${HOOKS[@]}"; do
    iptables -L "$hook" -n >/dev/null 2>&1 || continue # DOCKER-USER 는 docker 가 떠 있어야 있음
    iptables -C "$hook" -m conntrack --ctstate NEW -j "$CHAIN" 2>/dev/null ||
      iptables -I "$hook" 1 -m conntrack --ctstate NEW -j "$CHAIN"
  done
  echo "외부 통신 감시 규칙 설치: $(iptables -S "$CHAIN" | wc -l)줄"
}

export_metrics() {
  local pkts
  # 마지막 규칙(comment unexpected)의 패킷 수 = 예상하지 못한 새 연결 수.
  # 읽기에 실패하면(체인 없음, xtables 잠금 등) 파일을 덮어쓰지 않는다. 0 을 쓰면 시도가 있어도 알림이 안 울림
  pkts=$(iptables -w 5 -L "$CHAIN" -n -v -x | awk '/unexpected/ { print $1 }' | tail -1) || { echo "iptables 읽기 실패" >&2; exit 1; }
  [[ $pkts =~ ^[0-9]+$ ]] || { echo "카운터를 찾지 못함: '$pkts'" >&2; exit 1; }
  # 감시가 조용히 꺼진 것을 알 수 있게 연결 규칙이 붙어 있는지도 내보냄 (누가 iptables 를 초기화하면 카운터는 0 에 머묾).
  # 체인째 사라지면 위에서 실패해 파일이 갱신되지 않고, 알림은 파일 갱신 시각으로 잡는다 (rules.yml EgressMonitorBroken)
  local hook hooked lines=""
  for hook in "${HOOKS[@]}"; do
    hooked=0
    iptables -w 5 -C "$hook" -m conntrack --ctstate NEW -j "$CHAIN" 2>/dev/null && hooked=1
    lines+="gbchat_egress_monitor_hooked{hook=\"$hook\"} $hooked"$'\n'
  done
  cat > "$PROM.tmp" <<EOF
# HELP gbchat_egress_unexpected_total New outbound connections to non-allowlisted external destinations
# TYPE gbchat_egress_unexpected_total counter
gbchat_egress_unexpected_total $pkts
# HELP gbchat_egress_monitor_hooked 1 if the egress monitor chain is attached to the hook
# TYPE gbchat_egress_monitor_hooked gauge
$lines
EOF
  chmod 644 "$PROM.tmp"
  mv "$PROM.tmp" "$PROM"
}

case "${1:-}" in
  apply) apply; export_metrics ;;
  export) export_metrics ;;
  *) sed -n '2,11p' "$0"; exit 1 ;;
esac
