// 부하 테스트 (k6). 기준은 docs/REQUIREMENTS.md: 피크 10 RPS, 설계 목표 20 RPS, 동시 연결 300, 메시지 3개/초
//
//   PROFILE=mixed    (기본) 실제 화면 비율의 API 요청 + WebSocket 채팅을 동시에
//   PROFILE=baseline health 엔드포인트만 점점 빠르게. 앱 일이 거의 없어 VPN·PC 쪽 한계를 본다
//
//   BASE=http://<LB> RATE=20 k6 run tests/load/k6-mixed.js       (k6 v1.3.0, Windows 에서 직접 실행)
//
// Docker(Desktop) 안에서 돌리지 말 것: WSL2 NAT 를 거치면 초당 새 연결 40개부터 연결이 버려지고
// 지연이 약 150ms 늘어난다. LB 가 응답마다 연결을 닫아 요청 = 새 연결이라 바로 드러난다
// (evidence/load-baseline-2026-12-04.md, tests/load/conn-rate.py 로 확인)
//
// 환경 변수 (기본값)
//   BASE        http://localhost:8080
//   RATE        20      API 요청/초 (mixed)
//   DURATION    5m
//   CHAT_CONNS  300     동시 WebSocket 연결 수 (0 이면 채팅 없음)
//   MSG_RATE    3       전체 채팅 메시지/초
//   USERS       50      부하용 계정 수 (load{i}@load.test, 없으면 만들고 다음 실행 때 재사용)
//   ROOMS       10      실행마다 만드는 소모임 채팅방 수 (계정 i 는 방 i % ROOMS 에 참여)
//   MAX_RATE    300     baseline 최대 요청/초
//   RAMP_TO     0       0 보다 크면 RATE 에서 이 값까지 DURATION 동안 올림 (mixed)
import http from 'k6/http';
import ws from 'k6/ws';
import { check, sleep, fail } from 'k6';
import { Trend, Counter, Rate } from 'k6/metrics';

const BASE = (__ENV.BASE || 'http://localhost:8080').replace(/\/$/, '');
const WS_URL = BASE.replace(/^http/, 'ws') + '/ws/websocket';
const PROFILE = __ENV.PROFILE || 'mixed';
const RATE = Number(__ENV.RATE || 20);
const DURATION = __ENV.DURATION || '5m';
const CHAT_CONNS = Number(__ENV.CHAT_CONNS ?? 300);
const MSG_RATE = Number(__ENV.MSG_RATE || 3);
const USERS = Number(__ENV.USERS || 50);
const ROOMS = Number(__ENV.ROOMS || 10);
const MAX_RATE = Number(__ENV.MAX_RATE || 300);
const RAMP_TO = Number(__ENV.RAMP_TO || 0);
const PASSWORD = 'loadtest1234';

const chatDelivery = new Trend('chat_delivery_ms', true); // 보낸 시각 → 다른 연결이 받은 시각
const chatSent = new Counter('chat_sent');
const chatReceived = new Counter('chat_received');
const stompErrors = new Counter('stomp_errors');
const authRelogin = new Counter('auth_relogin');           // 토큰 무효(401·CONNECT 거부)로 다시 로그인한 횟수
const wsConnected = new Rate('ws_connected');
const wsDrops = new Counter('ws_drops');               // 시험 도중 끊긴 횟수
const wsReconnectGap = new Trend('ws_reconnect_gap_ms', true); // 끊긴 뒤 다시 CONNECTED 까지

function durationSeconds(d) {
  const m = /^(\d+)(s|m|h)$/.exec(d);
  if (!m) fail(`DURATION 형식: 30s / 5m / 1h (${d})`);
  return Number(m[1]) * { s: 1, m: 60, h: 3600 }[m[2]];
}
const DUR_S = durationSeconds(DURATION);

const scenarios = PROFILE === 'baseline'
  ? {
    baseline: {
      executor: 'ramping-arrival-rate', exec: 'baseline', startRate: 10, timeUnit: '1s',
      preAllocatedVUs: 50, maxVUs: 400,
      stages: [{ target: MAX_RATE, duration: DURATION }],
    },
  }
  : {
    api: RAMP_TO > 0
      ? { // RATE → RAMP_TO 까지 DURATION 동안 고르게 올림 (용량 한계 찾기)
        executor: 'ramping-arrival-rate', exec: 'api', startRate: RATE, timeUnit: '1s',
        preAllocatedVUs: Math.max(20, RAMP_TO * 2), maxVUs: Math.max(100, RAMP_TO * 10),
        stages: [{ target: RAMP_TO, duration: DURATION }],
      }
      : {
        executor: 'constant-arrival-rate', exec: 'api', rate: RATE, timeUnit: '1s', duration: DURATION,
        preAllocatedVUs: Math.max(20, RATE * 2), maxVUs: Math.max(100, RATE * 10),
      },
    ...(CHAT_CONNS > 0 ? {
      chat: { executor: 'per-vu-iterations', exec: 'chat', vus: CHAT_CONNS, iterations: 1, maxDuration: `${DUR_S + 120}s` },
    } : {}),
  };

export const options = {
  scenarios,
  setupTimeout: '5m',
  summaryTrendStats: ['avg', 'p(50)', 'p(90)', 'p(95)', 'p(99)', 'max'],
  thresholds: PROFILE === 'baseline' ? {} : {
    'http_req_duration{kind:read}': ['p(95)<300'],  // SLO 조회
    'http_req_duration{kind:write}': ['p(95)<500'], // SLO 참여·작성
    'http_req_failed{scenario:api}': ['rate<0.005'], // SLO 오류율
    ...(CHAT_CONNS > 0 ? { chat_delivery_ms: ['p(95)<500'], ws_connected: ['rate>0.99'] } : {}),
  },
};

const json = (r) => { try { return r.json(); } catch { return null; } };
// API 마다 RsData{resultCode, data} 로 감싼 것과 객체를 그대로 주는 것이 섞여 있음
const unwrap = (r) => { const j = json(r); return j && typeof j === 'object' && 'resultCode' in j ? j.data : j; };
// 응답 대기 상한 10초 (장애 시험에서 응답 없는 서버로 간 요청이 60초씩 붙잡지 않게)
const auth = (token) => ({ headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` }, timeout: '10s' });

function loginOrSignup(i) {
  const email = `load${i}@load.test`;
  let r = http.post(`${BASE}/api/v1/auth/login`, JSON.stringify({ email, password: PASSWORD }),
    { headers: { 'Content-Type': 'application/json' }, tags: { kind: 'setup' } });
  if (r.status !== 200) {
    http.post(`${BASE}/api/v1/auth/signup`, JSON.stringify({ email, password: PASSWORD, nickname: `load${i}` }),
      { headers: { 'Content-Type': 'application/json' }, tags: { kind: 'setup' } });
    r = http.post(`${BASE}/api/v1/auth/login`, JSON.stringify({ email, password: PASSWORD }),
      { headers: { 'Content-Type': 'application/json' }, tags: { kind: 'setup' } });
  }
  const token = unwrap(r)?.accessToken;
  if (!token) fail(`부하용 계정 로그인 실패 load${i}: ${r.status}`);
  return token;
}

export function setup() {
  if (PROFILE === 'baseline') return {};
  const tokens = [];
  for (let i = 0; i < USERS; i++) tokens.push(loginOrSignup(i));
  const run = Date.now() % 1e6;

  // 소모임 방: 계정 0 이 만들고, 계정 i 는 방 i % ROOMS 에 참여
  const rooms = [];
  for (let k = 0; k < ROOMS; k++) {
    const r = http.post(`${BASE}/api/v1/chatrooms`, JSON.stringify({
      name: `부하방 ${run}-${k}`, region: '경기 용인시 수지구', description: 'load test', category: '운동',
      type: 'SMALL_GROUP', maxParticipants: 50,
    }), { ...auth(tokens[0]), tags: { kind: 'setup' } });
    const id = unwrap(r)?.id;
    if (!id) fail(`채팅방 생성 실패: ${r.status} ${r.body}`);
    rooms.push(id);
  }
  for (let i = 1; i < USERS; i++) {
    http.post(`${BASE}/api/v1/chatrooms/${rooms[i % ROOMS]}/join`, null, { ...auth(tokens[i]), tags: { kind: 'setup' } });
  }

  // 조회 대상 공동구매 글: 목록에 있는 글 + 부족하면 몇 개 만듦
  const posts = [];
  const list = unwrap(http.get(`${BASE}/api/v1/group-buying?size=50`, { tags: { kind: 'setup' } }));
  for (const p of (list?.posts || list?.content || [])) posts.push({ id: p.id, room: p.chatRoomId });
  for (let k = posts.length; k < 5; k++) posts.push(createPost(tokens[k % USERS], `${run}-${k}`, 'setup'));
  return { tokens, rooms, posts };
}

function createPost(token, tag, kind) {
  const deadline = new Date(Date.now() + 7 * 864e5).toISOString().slice(0, 16);
  const r = http.post(`${BASE}/api/v1/group-buying`, JSON.stringify({
    title: `부하 테스트 공동구매 ${tag}`, category: '식품', content: '부하 테스트용 글', region: '경기 용인시 수지구',
    targetAmount: 30000, targetParticipants: 3, deadline, chatRoomName: `부하 공구방 ${tag}`, chatRoomMaxParticipants: 10,
  }), { ...auth(token), tags: { kind, name: 'POST /group-buying' } });
  const j = unwrap(r);
  return { id: j?.id, room: j?.chatRoomId };
}

const pick = (a) => a[Math.floor(Math.random() * a.length)];

// 한 번 둘러볼 때의 호출 비율 (REQUIREMENTS 3장: 목록 1 + 상세 2 + 채팅방 4) + 쓰기 10% (참여 9 + 글 작성 1)
const ACTIONS = [
  [15, 'read', 'GET /group-buying', () => `/api/v1/group-buying?page=0&size=20`],
  [15, 'read', 'GET /group-buying/{id}', (d) => `/api/v1/group-buying/${pick(d.posts).id}`],
  [15, 'read', 'GET /group-buying/{id}/participants', (d) => `/api/v1/group-buying/${pick(d.posts).id}/participants`],
  [12, 'read', 'GET /chatrooms/{id}', (d, me) => `/api/v1/chatrooms/${d.rooms[me % ROOMS]}`],
  [12, 'read', 'GET /chatrooms/{id}/participants', (d, me) => `/api/v1/chatrooms/${d.rooms[me % ROOMS]}/participants`],
  [12, 'read', 'GET /chatrooms/{id}/messages/recent', (d, me) => `/api/v1/chatrooms/${d.rooms[me % ROOMS]}/messages/recent?count=50`],
  [7, 'read', 'GET /chatrooms?type=SMALL_GROUP', () => `/api/v1/chatrooms?type=SMALL_GROUP`],
  [2, 'read', 'GET /chatrooms/my', () => `/api/v1/chatrooms/my`],
  [9, 'write', 'POST /chatrooms/{id}/join', (d, me) => `/api/v1/chatrooms/${d.rooms[me % ROOMS]}/join`],
  [1, 'write', 'POST /group-buying', null], // 글은 드물게: 20 RPS 면 5분에 약 60개
];
const TOTAL_W = ACTIONS.reduce((s, a) => s + a[0], 0);

// 시험 도중 토큰이 무효가 되면(JWT_SECRET 교체) 그 계정만 다시 로그인한다. VU 마다 따로 기억
const freshTokens = {};
const tokenOf = (d, i) => freshTokens[i] || d.tokens[i];
function relogin(i) {
  freshTokens[i] = loginOrSignup(i);
  authRelogin.add(1);
  return freshTokens[i];
}

export function api(d) {
  // VU 하나 = 사용자 한 명 (브라우저처럼). 무작위로 고르면 토큰이 무효가 됐을 때 VU 마다 모든 계정을 다시 로그인하게 됨
  const me = (__VU - 1) % d.tokens.length;
  let x = Math.random() * TOTAL_W;
  const [, kind, name, path] = ACTIONS.find((a) => (x -= a[0]) < 0) || ACTIONS[0];
  if (!path) { // POST /group-buying: 글 + 채팅방 + 참여자를 만드는 가장 무거운 쓰기
    const p = createPost(tokenOf(d, me), `${__VU}-${__ITER}`, kind);
    check(p, { '글 작성 성공': (v) => !!v.id });
    return;
  }
  const params = { ...auth(tokenOf(d, me)), tags: { kind, name } };
  const r = kind === 'write' ? http.post(`${BASE}${path(d, me)}`, null, params) : http.get(`${BASE}${path(d, me)}`, params);
  check(r, { '2xx': (v) => v.status >= 200 && v.status < 300 });
  if (r.status === 401) relogin(me); // 브라우저: api.js 가 로그아웃 → 사용자가 다시 로그인
}

export function baseline() {
  const r = http.get(`${BASE}/actuator/health/liveness`, { tags: { kind: 'baseline' } });
  check(r, { '200': (v) => v.status === 200 });
}

// STOMP 1.2 프레임 (프론트엔드 stomp.js 와 같은 방식, raw WebSocket 경로)
const frame = (cmd, headers, body = '') =>
  `${cmd}\n${Object.entries(headers).map(([k, v]) => `${k}:${v}`).join('\n')}\n\n${body}\0`;

export function chat(d) {
  const me = (__VU - 1) % d.tokens.length;
  const room = d.rooms[me % ROOMS];
  const intervalMs = (CHAT_CONNS / MSG_RATE) * 1000; // 연결 수가 많을수록 한 연결이 드물게 보냄
  const end = Date.now() + DUR_S * 1000;
  sleep(Math.random() * 10); // 연결이 한꺼번에 몰리지 않게 10초에 걸쳐 접속

  // 브라우저(stomp.js)처럼 끊기면 다시 연결한다. 장애 시험에서 '끊긴 뒤 다시 붙기까지' 시간을 잰다
  let lostAt = 0;
  let retry = 0;
  while (Date.now() < end - 1000) {
    let gotConnected = false;
    let rejected = false;
    const res = ws.connect(WS_URL, { timeout: '10s' }, (socket) => {
      let lastRx = Date.now();
      socket.on('open', () => socket.send(frame('CONNECT', {
        'accept-version': '1.2', 'heart-beat': '10000,10000', Authorization: `Bearer ${tokenOf(d, me)}`,
      })));
      socket.setInterval(() => {
        socket.send('\n'); // heart-beat. 없으면 LB 가 50초에 끊음
      }, 10000);
      socket.setInterval(() => { // 브라우저와 같은 기준: 서버 신호가 25초 없으면 끊고 재연결 (응답 없는 서버)
        if (Date.now() - lastRx > 25000) socket.close();
      }, 5000);
      socket.on('message', (raw) => {
        lastRx = Date.now();
        for (const f of String(raw).split('\0')) {
          const cmd = f.replace(/^\n+/, '').split('\n', 1)[0];
          if (cmd === 'CONNECTED') {
            gotConnected = true;
            retry = 0;
            wsConnected.add(true);
            if (lostAt) { wsReconnectGap.add(Date.now() - lostAt); lostAt = 0; }
            socket.send(frame('SUBSCRIBE', { id: 'sub-0', destination: `/topic/chatroom/${room}` }));
            const send = () => {
              socket.send(frame('SEND', { destination: '/app/chat/message', 'content-type': 'application/json' },
                JSON.stringify({ chatRoomId: room, type: 'TALK', content: `lt|${Date.now()}|${__VU}` })));
              chatSent.add(1);
            };
            // 첫 메시지는 0~intervalMs 사이 임의 시각에 바로 보냄. (전에는 setInterval 이 한 주기를 더 기다려서
            // 접속 뒤 100~200초 동안 채팅이 없었고, 그 사이에 넣은 장애는 채팅을 못 잼 — 2026-12-05 E3 에서 발견)
            socket.setTimeout(() => { send(); socket.setInterval(send, intervalMs); }, Math.random() * intervalMs);
          } else if (cmd === 'MESSAGE') {
            const payload = f.slice(f.indexOf('\n\n') + 2);
            const m = json({ json: () => JSON.parse(payload) });
            const parts = typeof m?.content === 'string' ? m.content.split('|') : [];
            if (parts[0] === 'lt' && Number(parts[2]) !== __VU) {
              chatDelivery.add(Date.now() - Number(parts[1]));
              chatReceived.add(1);
            }
          } else if (cmd === 'ERROR') {
            stompErrors.add(1);
            if (!gotConnected) rejected = true; // CONNECT 거부 (토큰 무효 등)
          }
        }
      });
      socket.setTimeout(() => socket.close(), Math.max(1000, end - Date.now()));
    });
    if (!gotConnected) wsConnected.add(false);
    if (Date.now() >= end - 1000) break;
    // 시험 도중에 끊김 → 브라우저(stomp.js)처럼 1, 2, 4, 8, 10초... 간격으로 재연결.
    // (전에는 항상 1초 뒤라, JWT 교체 뒤 무효 토큰으로 초당 169번 재접속해 PC 의 포트가 고갈됨 — 2026-12-05 S4)
    wsDrops.add(1);
    if (!lostAt) lostAt = Date.now();
    // 거부당하면 브라우저처럼 토큰을 REST 로 확인하고, 401 이면 다시 로그인
    if (rejected && http.get(`${BASE}/api/v1/auth/me`, { ...auth(tokenOf(d, me)), tags: { kind: 'auth-check' } }).status === 401) relogin(me);
    sleep(Math.min(2 ** retry++, 10));
  }
}
