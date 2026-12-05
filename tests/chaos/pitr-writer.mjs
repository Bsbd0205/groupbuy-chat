// 시점 복구(PITR) 시험용: 시험 계정·채팅방을 새로 만들고 메시지를 일정 간격으로 보낸다 (Node 22+, 외부 패키지 없음)
//   node tests/chaos/pitr-writer.mjs <BASE_URL> <초> <간격ms> <기록파일.jsonl>
// 기록: 시작 줄 {start, chatRoomId}, 그 뒤 보낸 메시지마다 {seq, content, sentAt, id}.
// id 는 같은 방을 구독해 돌아온 브로드캐스트에서 얻은 DB id (돌아오지 않으면 null).
// 시험 뒤 기록과 DB 를 비교해 삭제 직전까지 보낸 메시지가 모두 되살아났는지(RPO) 확인한다.
import { appendFileSync, writeFileSync } from 'node:fs';

const [BASE_ARG, SEC = '300', EVERY = '500', OUT = 'pitr-writer.jsonl'] = process.argv.slice(2);
if (!BASE_ARG) { console.error('사용법: node tests/chaos/pitr-writer.mjs <BASE_URL> <초> <간격ms> <기록파일>'); process.exit(1); }
const BASE = BASE_ARG.replace(/\/$/, '');
const WS = BASE.replace(/^http/, 'ws') + '/ws/websocket';
const run = Date.now();

async function api(method, path, body, token) {
  const res = await fetch(BASE + path, {
    method,
    headers: { 'Content-Type': 'application/json', ...(token ? { Authorization: `Bearer ${token}` } : {}) },
    body: body ? JSON.stringify(body) : undefined,
  });
  const text = await res.text();
  let json = null;
  try { json = JSON.parse(text); } catch { /* not json */ }
  if (!res.ok) throw new Error(`${method} ${path} → ${res.status} ${text.slice(0, 200)}`);
  return json;
}

const email = `pitr${run}@test.local`, password = 'password1234';
await api('POST', '/api/v1/auth/signup', { email, password, nickname: `pitr${run % 100000}` });
const token = (await api('POST', '/api/v1/auth/login', { email, password })).data.accessToken;
const deadline = new Date(Date.now() + 7 * 864e5).toISOString().slice(0, 19);
const post = await api('POST', '/api/v1/group-buying', {
  title: `백업 복구 시험 ${run}`, category: '식품', content: '시점 복구 시험용 글',
  targetAmount: 30000, targetParticipants: 3, deadline, region: '경기 용인시 수지구',
  chatRoomName: `복구 시험방 ${run}`, chatRoomMaxParticipants: 5,
}, token);
const chatRoomId = post?.chatRoomId ?? post?.data?.chatRoomId;
writeFileSync(OUT, JSON.stringify({ start: new Date().toISOString(), chatRoomId }) + '\n');
console.log(`chatRoomId=${chatRoomId}`);

const pending = new Map(); // content → 기록
const ws = new WebSocket(WS);
const send = (cmd, headers, body = '') =>
  ws.send(`${cmd}\n${Object.entries(headers).map(([k, v]) => `${k}:${v}`).join('\n')}\n\n${body}\0`);
await new Promise((resolve, reject) => {
  const timer = setTimeout(() => reject(new Error('STOMP 연결 타임아웃')), 10000);
  ws.onopen = () => send('CONNECT', { 'accept-version': '1.2', 'heart-beat': '10000,10000', Authorization: `Bearer ${token}` });
  ws.onerror = (e) => reject(e);
  ws.onmessage = (ev) => {
    for (const frame of String(ev.data).split('\0').filter((f) => f.trim())) {
      const [head, ...rest] = frame.split('\n\n');
      const cmd = head.trim().split('\n')[0];
      if (cmd === 'CONNECTED') {
        clearTimeout(timer);
        send('SUBSCRIBE', { id: 'sub-0', destination: `/topic/chatroom/${chatRoomId}` });
        resolve();
      } else if (cmd === 'MESSAGE') {
        const m = JSON.parse(rest.join('\n\n'));
        const rec = pending.get(m.content);
        if (rec) { rec.id = m.id ?? null; pending.delete(m.content); appendFileSync(OUT, JSON.stringify(rec) + '\n'); }
      }
    }
  };
});
const hb = setInterval(() => ws.send('\n'), 10000);

let seq = 0;
const end = Date.now() + Number(SEC) * 1000;
while (Date.now() < end) {
  seq++;
  const content = `pitr-${run}-${seq}`;
  pending.set(content, { seq, content, sentAt: new Date().toISOString(), id: null });
  send('SEND', { destination: '/app/chat/message', 'content-type': 'application/json' }, JSON.stringify({ chatRoomId, type: 'TALK', content }));
  await new Promise((r) => setTimeout(r, Number(EVERY)));
}
await new Promise((r) => setTimeout(r, 3000)); // 마지막 브로드캐스트 대기
for (const rec of pending.values()) appendFileSync(OUT, JSON.stringify(rec) + '\n'); // 돌아오지 않은 것도 기록 (id null)
clearInterval(hb);
ws.close();
console.log(`보냄 ${seq}개, 브로드캐스트로 id 확인 ${seq - pending.size}개`);
process.exit(0);
