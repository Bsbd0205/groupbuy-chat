# Grafana 화면 (2026-12-06 촬영)

db-2 의 Grafana(대시보드 "groupbuy-chat 개요"와 Explore)에서 찍었다. 시각은 모두 KST. 보이는 IP 는 VPC 내부 주소(10.10.x)뿐이다.
관리 포트 8081 전환 전에 찍었다. 전환 뒤에는 앱 지표의 `instance` 라벨이 `:8080` → `:8081` 로 바뀌어 같은 화면이 나오지 않는다.

## S1: 복제 서버 없음 알림 (`scenarios/S1-db-outage.md`, 2026-12-06 15:00~15:20)

| 파일 | 내용 | 읽는 법 |
|---|---|---|
| `s1-no-replica-alert.png` | Explore: `ALERTS{alertname="MySQLNoReplica"}` 와 `mysql_slave_status_replica_io_running` | 파란 선(복제 연결)이 15:04:50~15:11 사이에 **끊긴 것은 값이 0 이 된 것이 아니라 지표 자체가 사라진 것**이다. `RESET REPLICA ALL` 로 복제 설정을 지우면 exporter 가 이 지표를 내보내지 않는다. 그래서 알림 조건도 `== 0` 이 아니라 `absent(...)` 다. 노랑 = pending(15:05:12~), 초록 = firing(15:10:12~15:12:53). Discord 도착은 15:10:42(5분 52초) |
| `s1-replica-lag-gap.png` | 대시보드: MySQL 복제 지연 | 같은 이유로 15:05~15:12 에 선이 비어 있다. 지연 그래프만 보면 "지연 0"과 구분이 안 된다는 것이 S1 의 원래 문제(약 10시간 무알림)였다 |
| `s1-no-service-impact-vm.png` | 대시보드: VM CPU·메모리·디스크·네트워크 | 복제가 끊긴 동안에도 모든 서버가 평소 수준. 서비스 영향 없음 |
| `s1-no-service-impact-app.png` | 대시보드: DB 커넥션 풀·JVM·앱 CPU | 커넥션 풀 대기 0. 앱은 주 서버(db-1)만 쓰므로 영향 없음 |

## S4: 외부 통신·시크릿 유출 훈련 (`scenarios/S4-egress-secret-leak.md`, 2026-12-05 14:00~16:00)

| 파일 | 내용 | 읽는 법 |
|---|---|---|
| `s4-egress-alert.png` | Explore: `increase(gbchat_egress_unexpected_total[2m])` 와 `ALERTS{alertname="UnexpectedEgress"}` | 초록 = app-1(모의 침해 서버), 노랑 = app-2(내내 0). 지표는 감시 설치(14:19:44)부터 있다. 14:23 봉우리에 알림이 없는 것은 알림 규칙 배포(14:34:36) 전이라서. 14:35 봉우리 = ACL 1차 적용 뒤에도 외부 https 가 열려 있던 것. 15:07 = 차단 확인용 연결이 먼저 울린 무효 측정. 15:10 = 모의 침해 재시작(15:10:16) 18초 뒤 `UnexpectedEgress`. 파랑 = firing 구간(Prometheus 조회: 14:36:00~14:38:15, 15:07:15~15:09:45, 15:10:45~15:12:45, 15초 간격) |
| `s4-egress-alert-split.png` | 같은 쿼리를 좌우로 나눈 화면 | 보조. 분할 화면이라 날짜 표시가 접혀 있다 |
| `s4-cpu-network.png` | 대시보드: CPU·메모리·디스크·네트워크 | 14:25~14:35 = DB 비밀번호·JWT 교체 중 부하 시험. 15:12~15:15 수신 4MB/s·디스크 증가 = 화면 수정 이미지 배포(15:12:31). 15:18~15:19 CPU 94~97%(그래프 표본. 15초 간격 원본 기록 `14-cpu-jwt2.txt` 로는 최대 100%) = JWT 재교체(15:17:37) 뒤 모든 사용자가 한꺼번에 다시 로그인한 것(남은 위험: JWT 이중 키 필요). 화면 위 `Cancel` 은 새로고침 중에 찍힌 것이고 그래프는 다 그려져 있다 |
