"""k6 CSV(--out csv=) → 장애 주입 전후 타임라인. 요청 수·실패·지연, 채팅 수신·지연, WebSocket 끊김·재연결.

  python tests/chaos/timeline.py e1.csv <k6 시작 시각(epoch 초)> <시작 +초> <끝 +초> <묶음 초>
"""
import csv,sys,collections
f,T0,A,B,STEP=sys.argv[1],int(sys.argv[2]),int(sys.argv[3]),int(sys.argv[4]),int(sys.argv[5])
b=collections.defaultdict(lambda:{"n":0,"f":0,"d":[],"c":[],"drop":0,"gap":[]})
for r in csv.DictReader(open(f,encoding="utf-8")):
    t=int(r["timestamp"])-T0
    if not(A<=t<B): continue
    x=b[(t-A)//STEP]; m=r["metric_name"]; v=float(r["metric_value"])
    if m=="http_req_failed" and r.get("scenario")=="api": x["n"]+=1; x["f"]+=v>0
    elif m=="http_req_duration" and r.get("scenario")=="api": x["d"].append(v)
    elif m=="chat_delivery_ms": x["c"].append(v)
    elif m=="ws_drops": x["drop"]+=v
    elif m=="ws_reconnect_gap_ms": x["gap"].append(v)
p=lambda a,q: sorted(a)[min(len(a)-1,int(len(a)*q))] if a else 0
print(" +초   요청  실패   p50   p95   max | 채팅수신 채팅p95 | WS끊김 재연결(최대ms)")
for k in sorted(b):
    x=b[k]
    print(f"{A+k*STEP:4d}  {x['n']:5d} {x['f']:5d} {p(x['d'],.5):5.0f} {p(x['d'],.95):5.0f} {max(x['d'] or [0]):5.0f} | {len(x['c']):7d} {p(x['c'],.95):6.0f} | {x['drop']:5.0f} {max(x['gap'] or [0]):8.0f}")
