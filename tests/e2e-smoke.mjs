// 배포 후 핵심 기능이 동작하는지 확인하는 스모크 테스트 (Node 22+, 외부 패키지 없음)
//   node tests/e2e-smoke.mjs [BASE_URL] [BASE_URL2]   예) node tests/e2e-smoke.mjs http://10.0.0.10
//   BASE_URL2 를 주면 guest 는 그 서버에, host 는 BASE_URL 서버에 WebSocket 연결 (서버 간 메시지 전달 확인)
// 흐름: 회원가입 2명 → 로그인 → 공동구매 글 작성(채팅방 자동 생성) → 참여 →
//       WebSocket(STOMP) 연결 → 메시지 전송/수신 → Redis 최근 메시지 조회
const BASE = (process.argv[2] || 'http://localhost:8080').replace(/\/$/, '');
const wsUrl = (base) => base.replace(/\/$/, '').replace(/^http/, 'ws') + '/ws/websocket'; // SockJS 의 raw WebSocket 경로
const WS = wsUrl(BASE);
const WS2 = process.argv[3] ? wsUrl(process.argv[3]) : WS;
const run = Date.now();
let failed = 0;

function check(name, cond, detail = '') {
  console.log(`${cond ? 'PASS' : 'FAIL'}  ${name}${detail ? '  ' + detail : ''}`);
  if (!cond) failed++;
}

async function api(method, path, body, token) {
  const res = await fetch(BASE + path, {
    method,
    headers: {
      'Content-Type': 'application/json',
      ...(token ? { Authorization: `Bearer ${token}` } : {}),
    },
    body: body ? JSON.stringify(body) : undefined,
  });
  const text = await res.text();
  let json = null;
  try { json = JSON.parse(text); } catch { /* not json */ }
  return { status: res.status, json, text };
}

async function user(tag) {
  const email = `${tag}${run}@test.local`;
  const password = 'password1234';
  const s = await api('POST', '/api/v1/auth/signup', { email, password, nickname: `${tag}${run % 100000}` });
  check(`회원가입 ${tag}`, s.status === 201, `[${s.status}]`);
  const l = await api('POST', '/api/v1/auth/login', { email, password });
  check(`로그인 ${tag}`, l.status === 200 && !!l.json?.data?.accessToken, `[${l.status}]`);
  return l.json?.data;
}

function stomp(token, chatRoomId, onMessage, url = WS) {
  return new Promise((resolve, reject) => {
    const ws = new WebSocket(url);
    const send = (cmd, headers, body = '') =>
      ws.send(`${cmd}\n${Object.entries(headers).map(([k, v]) => `${k}:${v}`).join('\n')}\n\n${body}\0`);
    const timer = setTimeout(() => reject(new Error('STOMP 연결 타임아웃')), 10000);
    ws.onopen = () => send('CONNECT', { 'accept-version': '1.2', 'heart-beat': '0,0', Authorization: `Bearer ${token}` });
    ws.onerror = (e) => reject(e);
    ws.onmessage = (ev) => {
      for (const frame of String(ev.data).split('\0').filter((f) => f.trim())) {
        const [head, ...rest] = frame.split('\n\n');
        const cmd = head.trim().split('\n')[0];
        if (cmd === 'CONNECTED') {
          clearTimeout(timer);
          send('SUBSCRIBE', { id: 'sub-0', destination: `/topic/chatroom/${chatRoomId}` });
          resolve({ ws, send });
        } else if (cmd === 'MESSAGE') {
          onMessage(JSON.parse(rest.join('\n\n')));
        } else if (cmd === 'ERROR') {
          reject(new Error('STOMP ERROR: ' + frame));
        }
      }
    };
  });
}

const t0 = performance.now();
const health = await api('GET', '/actuator/health/readiness');
check('헬스체크 readiness', health.status === 200 && health.json?.status === 'UP', `[${health.status}]`);

const a = await user('host');
const b = await user('guest');

const deadline = new Date(Date.now() + 7 * 864e5).toISOString().slice(0, 19);
const post = await api('POST', '/api/v1/group-buying', {
  title: `스모크 테스트 공동구매 ${run}`, category: '식품', content: '휴지 공동구매',
  targetAmount: 30000, targetParticipants: 3, deadline, region: '경기 용인시 수지구',
  chatRoomName: `휴지 공구방 ${run}`, chatRoomMaxParticipants: 5,
}, a?.accessToken);
const postId = post.json?.id ?? post.json?.data?.id;
const chatRoomId = post.json?.chatRoomId ?? post.json?.data?.chatRoomId;
check('공동구매 글 작성 + 채팅방 생성', post.status === 200 && postId && chatRoomId, `[${post.status}] postId=${postId} chatRoomId=${chatRoomId}`);

const anonList = await api('GET', '/api/v1/group-buying');
check('공동구매 목록 (비회원)', anonList.status === 200, `[${anonList.status}]`);

const join = await api('POST', `/api/v1/group-buying/${postId}/join`, { contributedAmount: 10000 }, b?.accessToken);
check('공동구매 참여 (guest)', join.status === 200, `[${join.status}] ${join.status !== 200 ? join.text.slice(0, 120) : ''}`);

const noAuth = await api('GET', `/api/v1/chatrooms/${chatRoomId}/messages`);
check('메시지 조회는 로그인 필요', noAuth.status === 401, `[${noAuth.status}]`);

// WebSocket: guest 가 구독하고 host 가 보낸 메시지를 받는지 확인
const received = [];
const content = `안녕하세요 ${run}`;
try {
  const g = await stomp(b.accessToken, chatRoomId, (m) => received.push(m), WS2);
  const h = await stomp(a.accessToken, chatRoomId, () => {});
  const sentAt = performance.now();
  h.send('SEND', { destination: '/app/chat/message', 'content-type': 'application/json' },
    JSON.stringify({ chatRoomId, type: 'TALK', content }));
  for (let i = 0; i < 50 && !received.some((m) => m.content === content); i++) await new Promise((r) => setTimeout(r, 100));
  const ok = received.some((m) => m.content === content);
  const label = WS2 === WS ? 'host → guest' : 'host(서버1) → guest(서버2)';
  check(`WebSocket 메시지 수신 (${label})`, ok, ok ? `${Math.round(performance.now() - sentAt)}ms` : '');
  await new Promise((r) => setTimeout(r, 500)); // 중복 전달이 늦게 오는지 잠깐 기다림
  const copies = received.filter((m) => m.content === content).length;
  check('메시지 중복 전달 없음', copies === 1, `${copies}번 수신`);
  g.ws.close(); h.ws.close();
} catch (e) {
  check('WebSocket 연결', false, e.message);
}

const recent = await api('GET', `/api/v1/chatrooms/${chatRoomId}/messages/recent`, null, a?.accessToken);
check('최근 메시지 조회 (Redis 캐시)', recent.status === 200 && recent.text.includes(content), `[${recent.status}]`);

console.log(`\n총 ${Math.round(performance.now() - t0)}ms, 실패 ${failed}건`);
process.exit(failed ? 1 : 0);
