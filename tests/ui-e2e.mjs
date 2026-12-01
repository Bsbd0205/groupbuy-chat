// 브라우저 UI 시나리오 테스트 (Playwright). 사용자 2명이 가입 → 공동구매 작성·참여 → 실시간 채팅
//   npm i playwright && npx playwright install chromium
//   BASE=http://<서비스 주소> node tests/ui-e2e.mjs
import { chromium } from 'playwright';
const BASE = process.env.BASE || 'http://localhost:8080';
const OUT = process.env.OUT || './ui-screenshots';
import { mkdirSync } from 'node:fs';
mkdirSync(OUT, { recursive: true });
const run = Date.now() % 100000;
const errors = [];
const log = (...a) => console.log(...a);

const browser = await chromium.launch();
async function newUser(tag, id) {
  const ctx = await browser.newContext({ viewport: { width: 1200, height: 820 }, locale: 'ko-KR' });
  const page = await ctx.newPage();
  page.on('pageerror', (e) => errors.push(`${tag} pageerror: ${e.message}`));
  page.on('console', (m) => m.type() === 'error' && errors.push(`${tag} console: ${m.text()}`));
  await page.goto(`${BASE}/#/signup`);
  await page.fill('input[name=email]', `${id}${run}@ui.test`);
  await page.fill('input[name=password]', 'password1234');
  await page.fill('input[name=nickname]', `${tag}${run}`);
  await page.click('form button.btn');
  await page.waitForSelector('.who');
  log(`PASS signup+login ${tag}:`, await page.textContent('.who'));
  return page;
}

const host = await newUser("주최", "host");
await host.screenshot({ path: `${OUT}/1-list-empty.png` });

// 공동구매 작성
await host.click('a[href="#/new"]');
await host.fill('input[name=title]', '휴지 30롤 같이 사요');
await host.fill('input[name=region]', '경기 용인시 수지구');
await host.fill('textarea[name=content]', '대용량 휴지 나눠요.\n죽전역 2번 출구에서 나눔');
await host.fill('input[name=chatRoomName]', '휴지 공구방');
await host.screenshot({ path: `${OUT}/2-new.png` });
await host.click('form#f button.btn:not(.ghost)');
await host.waitForSelector('.detail h2');
log('PASS create post:', await host.textContent('.detail h2'));
const postUrl = host.url();

// 참여자: 목록 → 상세 → 참여
const guest = await newUser("참여", "guest");
await guest.goto(`${BASE}/#/`);
await guest.waitForSelector('.card');
await guest.screenshot({ path: `${OUT}/3-list.png` });
await guest.goto(postUrl);
await guest.waitForSelector('#join');
await guest.click('#join button');
await guest.waitForSelector('a[href^="#/chat/"]');
log('PASS join post');
await guest.screenshot({ path: `${OUT}/4-detail-joined.png`, fullPage: true });

// 채팅: 둘 다 입장
await host.reload();
await host.click('a[href^="#/chat/"]');
await guest.click('a[href^="#/chat/"]');
for (const p of [host, guest]) await p.waitForSelector('#conn[data-state="connected"]', { timeout: 15000 });
log('PASS websocket connected (both)');

await host.fill('.composer input', '안녕하세요! 내일 7시 어떠세요?');
await host.press('.composer input', 'Enter');
await guest.waitForSelector('.msg .bubble:has-text("내일 7시")', { timeout: 10000 });
log('PASS guest received host message');
await guest.fill('.composer input', '좋아요 <b>xss</b> 테스트');
await guest.press('.composer input', 'Enter');
await host.waitForSelector('.msg .bubble:has-text("xss")', { timeout: 10000 });
const html = await host.innerHTML('.msg:last-child .bubble');
log(html.includes('<b>') ? 'FAIL xss: html rendered' : 'PASS xss escaped');
await host.waitForTimeout(300);
await host.screenshot({ path: `${OUT}/5-chat-host.png` });
await guest.screenshot({ path: `${OUT}/6-chat-guest.png` });

// 새로고침 후 최근 메시지(Redis) 유지
await guest.reload();
await guest.waitForSelector('.msg .bubble:has-text("내일 7시")');
log('PASS history after reload');

// 모바일 화면
const m = await browser.newContext({ viewport: { width: 390, height: 780 }, isMobile: true });
const mp = await m.newPage();
await mp.goto(`${BASE}/#/`);
await mp.waitForSelector('.card');
await mp.screenshot({ path: `${OUT}/7-mobile.png` });

log(errors.length ? `ERRORS:\n${errors.join('\n')}` : 'no page errors');
await browser.close();
