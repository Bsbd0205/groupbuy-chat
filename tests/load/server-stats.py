"""부하 시험 구간의 서버 측 지표를 Prometheus 에서 뽑는다 (db-2 에서 실행, 표준 라이브러리만).

  ssh gbchat-db-2 "python3 - <시작 unix초> <끝 unix초>" < tests/load/server-stats.py
"""
import json
import sys
import urllib.parse
import urllib.request

START, END = int(sys.argv[1]), int(sys.argv[2])
W = f"{END - START}s"
API = 'job="app",uri!~"/actuator.*|/livez|/readyz"'


def q(expr):
    url = "http://localhost:9090/api/v1/query?" + urllib.parse.urlencode({"query": expr, "time": END})
    return json.load(urllib.request.urlopen(url))["data"]["result"]


def val(r):
    v = float(r["value"][1])
    return v if v == v else 0.0  # NaN → 0


def p95(match):
    r = q(f'histogram_quantile(0.95, sum by (le) (increase(http_server_requests_seconds_bucket{{{API},{match}}}[{W}])))')
    return val(r[0]) * 1000 if r else 0


print(f"구간 {W}")
print(f"서버 측 p95  조회(GET) {p95('method=\"GET\"'):.0f}ms  쓰기(POST) {p95('method=\"POST\"'):.0f}ms")
for r in q(f'sum by (instance) (increase(http_server_requests_seconds_count{{{API}}}[{W}])) / {END - START}'):
    print(f"  요청/초 {r['metric']['instance']:18} {val(r):6.1f}")
err = q(f'sum(increase(http_server_requests_seconds_count{{{API},status=~"5.."}}[{W}]))')
print(f"  5xx {val(err[0]) if err else 0:.0f}건")
print("경로별 p95 (상위 6)")
rows = q(f'histogram_quantile(0.95, sum by (le, method, uri) (increase(http_server_requests_seconds_bucket{{{API}}}[{W}])))')
for r in sorted(rows, key=lambda r: -val(r))[:6]:
    print(f"  {val(r) * 1000:7.0f}ms  {r['metric']['method']:5} {r['metric']['uri']}")
print("자원 (구간 최대)")
for name, expr, unit in [
    ("앱 CPU", 'max_over_time(process_cpu_usage{job="app"}[%s])', "%"),
    ("VM CPU", 'max_over_time((1 - avg by (instance) (rate(node_cpu_seconds_total{mode="idle"}[1m])))[%s:15s])', "%"),
    ("DB 풀 대기", 'max_over_time(hikaricp_connections_pending[%s])', ""),
    ("DB 풀 사용", 'max_over_time(hikaricp_connections_active[%s])', ""),
    ("MySQL 쿼리/초", 'max_over_time(rate(mysql_global_status_queries[1m])[%s:15s])', ""),
]:
    for r in q(expr % W):
        v = val(r) * (100 if unit == "%" else 1)
        print(f"  {name:12} {r['metric'].get('instance', ''):18} {v:8.1f}{unit}")
