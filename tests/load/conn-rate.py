"""초당 새 TCP 연결 수를 단계별로 올리며 연결 실패율을 잰다 (표준 라이브러리만 사용).

CloudStack LB 는 응답마다 연결을 닫아(connection: close) 요청 1개 = 새 연결 1개다.
같은 스크립트를 PC(VPN 경유)와 VPC 안 VM 에서 돌려 실패가 어느 구간에서 생기는지 가른다.

  python3 conn-rate.py http://<LB>/actuator/health/liveness [rate ...]   (기본 20 40 60 100, 단계마다 20초)
"""
import asyncio
import sys
import time
from urllib.parse import urlsplit

URL = urlsplit(sys.argv[1])
RATES = [int(x) for x in sys.argv[2:]] or [20, 40, 60, 100]
STEP_S = 20
CONNECT_TIMEOUT = 3.0
REQ = (f"GET {URL.path or '/'} HTTP/1.1\r\nHost: {URL.hostname}\r\nConnection: close\r\n\r\n").encode()


async def one(stats):
    t0 = time.perf_counter()
    try:
        r, w = await asyncio.wait_for(asyncio.open_connection(URL.hostname, URL.port or 80), CONNECT_TIMEOUT)
    except Exception:
        stats["connect_fail"] += 1
        return
    try:
        w.write(REQ)
        await w.drain()
        line = await asyncio.wait_for(r.readline(), 5)
        await asyncio.wait_for(r.read(), 5)
        if b" 200 " in line:
            stats["ok"] += 1
            stats["lat"].append((time.perf_counter() - t0) * 1000)
        else:
            stats["http_fail"] += 1
    except Exception:
        stats["read_fail"] += 1
    finally:
        w.close()


async def step(rate):
    stats = {"ok": 0, "connect_fail": 0, "http_fail": 0, "read_fail": 0, "lat": []}
    tasks, start = [], time.perf_counter()
    for i in range(rate * STEP_S):
        delay = start + i / rate - time.perf_counter()
        if delay > 0:
            await asyncio.sleep(delay)
        tasks.append(asyncio.create_task(one(stats)))
    await asyncio.gather(*tasks)
    lat = sorted(stats["lat"])
    p95 = lat[int(len(lat) * 0.95)] if lat else 0
    total = rate * STEP_S
    fails = total - stats["ok"]
    print(f"{rate:4d}/s  보냄 {total:5d}  성공 {stats['ok']:5d}  연결실패 {stats['connect_fail']:4d}  "
          f"응답실패 {stats['http_fail'] + stats['read_fail']:4d}  실패율 {fails / total:6.1%}  p95 {p95:6.0f}ms", flush=True)


async def main():
    for rate in RATES:
        await step(rate)
        await asyncio.sleep(5)  # 다음 단계 전에 TIME_WAIT 가 조금 빠지게


asyncio.run(main())
