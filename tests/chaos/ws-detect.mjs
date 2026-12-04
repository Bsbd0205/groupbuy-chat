// 장애 시험 E2: 브라우저 N개를 채팅방에 붙여 두고 연결 상태(#conn data-state)가 바뀐 시각을 기록한다.
// 실행 중에 앱 서버 하나를 차단하고, 끝나면 OUTF 의 시각에서 차단 시각을 빼서 감지·재연결 시간을 본다.
//   npm i playwright && npx playwright install chromium
//   BASE=http://<서비스 주소> N=10 HOLD=170 OUTF=events.json node tests/chaos/ws-detect.mjs
// 사용자: 부하 테스트 계정 load{i}@load.test (k6-mixed.js setup 이 만든 계정)
import { chromium } from 'playwright';
import { writeFileSync } from 'node:fs';
const BASE = process.env.BASE, N = Number(process.env.N || 10), HOLD = Number(process.env.HOLD || 170) * 1000;
const browser = await chromium.launch(process.env.CHROME ? { executablePath: process.env.CHROME } : {});
const events = [];
for (let i = 0; i < N; i++) {
  const login = await (await fetch(`${BASE}/api/v1/auth/login`, { method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ email: `load${i}@load.test`, password: 'loadtest1234' }) })).json();
  const my = await (await fetch(`${BASE}/api/v1/chatrooms/my`, { headers: { Authorization: `Bearer ${login.data.accessToken}` } })).json();
  const rooms = my.chatRooms || my.data?.chatRooms || [];
  const room = rooms[0].id;
  const ctx = await browser.newContext();
  await ctx.addInitScript((v) => localStorage.setItem('gbchat.auth', JSON.stringify(v)), login.data);
  const page = await ctx.newPage();
  await page.exposeFunction('report', (s) => events.push({ page: i, state: s, t: Date.now() }));
  await page.goto(`${BASE}/#/chat/${room}`);
  await page.waitForSelector('.conn[data-state=connected]');
  await page.evaluate(() => {
    const el = document.getElementById('conn');
    new MutationObserver(() => window.report(el.dataset.state)).observe(el, { attributes: true, attributeFilter: ['data-state'] });
  });
}
console.log(`${new Date().toISOString()} 브라우저 ${N}개 연결됨`);
await new Promise((r) => setTimeout(r, HOLD));
writeFileSync(process.env.OUTF, JSON.stringify(events));
await browser.close();
