// 장애 시험 E3: 브라우저 N개를 이번 부하 시험의 채팅방(사용자의 가장 최근 방)에 붙여 두고,
// HOLD 초 뒤 각 화면의 메시지 id 와 DB 의 메시지를 비교한다(누락·순서). k6-mixed.js 를 돌리는 중에 실행한다.
//   BASE=http://<서비스 주소> N=10 HOLD=240 node tests/chaos/chat-gap.mjs
import { chromium } from 'playwright';
const BASE = process.env.BASE, N = Number(process.env.N || 10), HOLD = Number(process.env.HOLD || 240) * 1000;
const browser = await chromium.launch(process.env.CHROME ? { executablePath: process.env.CHROME } : {});
const pages = [];
const api = async (path, token, init = {}) => (await fetch(`${BASE}${path}`, { ...init, headers: { 'Content-Type': 'application/json', ...(token ? { Authorization: `Bearer ${token}` } : {}) } })).json();
for (let i = 0; i < N; i++) {
  const login = await api('/api/v1/auth/login', null, { method: 'POST', body: JSON.stringify({ email: `load${i}@load.test`, password: 'loadtest1234' }) });
  const my = await api('/api/v1/chatrooms/my', login.data.accessToken);
  const room = Math.max(...(my.chatRooms || my.data?.chatRooms).map((r) => r.id));
  const ctx = await browser.newContext();
  await ctx.addInitScript((v) => localStorage.setItem('gbchat.auth', JSON.stringify(v)), login.data);
  const page = await ctx.newPage();
  await page.goto(`${BASE}/#/chat/${room}`);
  await page.waitForSelector('.conn[data-state=connected]');
  pages.push({ i, room, page, token: login.data.accessToken });
}
const start = Date.now();
console.log(`${new Date().toISOString()} 브라우저 ${N}개 연결됨 (방 ${[...new Set(pages.map((p) => p.room))].join(',')})`);
await new Promise((r) => setTimeout(r, HOLD));
const end = Date.now() - 5000; // 마지막 5초는 전달 중일 수 있어 제외
let total = 0, missing = 0, unordered = 0;
for (const p of pages) {
  const dom = await p.page.$$eval('#msgs [data-id]', (els) => els.map((e) => Number(e.dataset.id)));
  const db = await api(`/api/v1/chatrooms/${p.room}/messages?page=0&size=100`, p.token);
  const list = (db.data || db).content || [];
  const want = list.filter((m) => { const t = new Date(m.createdAt).getTime(); return t >= start && t <= end; }).map((m) => m.id);
  const have = new Set(dom);
  const miss = want.filter((id) => !have.has(id));
  const bad = dom.some((id, k) => k > 0 && dom[k - 1] > id);
  total += want.length; missing += miss.length; unordered += bad ? 1 : 0;
  console.log(`브라우저 ${p.i} (방 ${p.room}): 시험 중 메시지 ${want.length}개, 화면에 없음 ${miss.length}개${miss.length ? ' ' + JSON.stringify(miss) : ''}${bad ? ', 순서 뒤섞임' : ''}`);
}
console.log(`합계: 메시지 ${total}개 중 화면에 없음 ${missing}개, 순서가 뒤섞인 브라우저 ${unordered}개`);
await browser.close();
