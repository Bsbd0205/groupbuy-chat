// 소모임 채팅 UI 시나리오 (Playwright)
//   - 목록과 만들기 화면이 분리되어 있는지
//   - 이미 참여한 방에 여러 번 들어가도 입장 알림이 한 번만 생기는지
//   - 내 활동의 채팅방을 공동구매 / 소모임으로 거를 수 있는지
//   - 방장 넘기기·내보내기 (내보낸 사람 화면, 넘겨받은 사람 화면이 실시간으로 바뀌는지)
//   - 나가기, 방장 삭제 (채팅방에 있던 다른 사람도 목록으로 돌아가는지)
//   npm i playwright && npx playwright install chromium
//   BASE=http://<서비스 주소> node tests/ui-rooms.mjs
import { chromium } from 'playwright';
import { mkdirSync } from 'node:fs';

const BASE = process.env.BASE || 'http://localhost:8080';
const OUT = process.env.OUT || './ui-screenshots';
mkdirSync(OUT, { recursive: true });
const run = Date.now() % 100000;
const errors = [];
let failed = 0;
const check = (ok, name, detail = '') => {
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${name}${detail ? `  ${detail}` : ''}`);
  if (!ok) failed++;
};

const browser = await chromium.launch();

async function newUser(tag) {
  const ctx = await browser.newContext({ viewport: { width: 1200, height: 820 }, locale: 'ko-KR' });
  const page = await ctx.newPage();
  page.on('dialog', (d) => d.accept()); // 나가기·삭제 확인 창
  page.on('pageerror', (e) => errors.push(`${tag} pageerror: ${e.message}`));
  page.on('console', (m) => m.type() === 'error' && errors.push(`${tag} console: ${m.text()}`));
  await page.goto(`${BASE}/#/signup`);
  await page.fill('input[name=email]', `${tag}${run}@rooms.test`);
  await page.fill('input[name=password]', 'password1234');
  await page.fill('input[name=nickname]', `${tag}${run}`);
  await page.click('form button.btn');
  await page.waitForSelector('.who');
  return page;
}
const token = (page) => page.evaluate(() => JSON.parse(localStorage.getItem('gbchat.auth')).accessToken);
const apiGet = async (page, path) =>
  (await (await fetch(`${BASE}${path}`, { headers: { Authorization: `Bearer ${await token(page)}` } })).json());
const roomName = `등산모임${run}`;
const roomRow = (page) => page.locator('.room', { hasText: roomName });

// 1. 목록 → 만들기 화면 (별도 페이지)
const host = await newUser('host');
await host.goto(`${BASE}/#/rooms`);
await host.waitForSelector('.hero');
check(await host.locator('form input[name=name]').count() === 0, '목록 화면에 만들기 입력칸이 없음');
await host.click('a[href="#/rooms/new"]');
await host.waitForSelector('form#f input[name=name]');
check(host.url().endsWith('#/rooms/new'), '만들기 화면 주소', host.url().split('#')[1]);
await host.fill('input[name=name]', roomName);
await host.fill('input[name=region]', '경기 용인시 수지구');
await host.fill('textarea[name=description]', '주말 아침 광교산');
await host.screenshot({ path: `${OUT}/rooms-1-new.png` });
await host.click('form#f button.btn:not(.ghost)');
await host.waitForURL(/#\/chat\/\d+/);
const roomId = host.url().match(/#\/chat\/(\d+)/)[1];
check(true, '만들면 채팅방으로 이동', `#/chat/${roomId}`);

// 2. 다른 사용자: 참여하기 → 나갔다가 '들어가기'로 여러 번 재입장
const guest = await newUser('guest');
await guest.goto(`${BASE}/#/rooms?region=${encodeURIComponent('수지구')}`);
await roomRow(guest).waitFor();
check(await roomRow(guest).count() === 1, '지역 부분 일치 검색 (수지구 → 경기 용인시 수지구)');
check(await roomRow(guest).locator('button', { hasText: '참여하기' }).count() === 1, '참여 전에는 "참여하기" 버튼');
await roomRow(guest).locator('button', { hasText: '참여하기' }).click();
await guest.waitForURL(/#\/chat\//);
for (let i = 0; i < 3; i++) {
  await guest.goto(`${BASE}/#/rooms`);
  await roomRow(guest).waitFor();
  await roomRow(guest).locator('a', { hasText: '들어가기' }).click();
  await guest.waitForURL(/#\/chat\//);
  await guest.waitForSelector('.conn[data-state=connected]');
}
await guest.goto(`${BASE}/#/rooms`);
await roomRow(guest).waitFor();
check(await roomRow(guest).locator('.chip', { hasText: '참여 중' }).count() === 1, '참여한 방에 "참여 중" 표시');
await guest.screenshot({ path: `${OUT}/rooms-2-list.png` });

const msgs = await apiGet(guest, `/api/v1/chatrooms/${roomId}/messages?size=100`);
const enters = (msgs.content || []).filter((m) => m.type === 'ENTER' && m.senderNickname === `guest${run}`).length;
check(enters === 1, '재입장 3번 후 입장 알림 개수', `${enters}개`);

// 3. 내 활동: 공동구매 채팅방도 하나 만들고 탭으로 거르기
const deadline = new Date(Date.now() + 3 * 864e5).toISOString().slice(0, 16);
await fetch(`${BASE}/api/v1/group-buying`, {
  method: 'POST',
  headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${await token(guest)}` },
  body: JSON.stringify({ title: '쌀 나눠요', category: '식품', region: '수지구', content: '20kg', targetAmount: 30000,
    targetParticipants: 3, deadline, chatRoomName: `쌀공구방${run}`, chatRoomMaxParticipants: 10 }),
});
const tabCount = async (label) => Number(await guest.locator('.tabs a', { hasText: label }).locator('span').textContent());
await guest.goto(`${BASE}/#/my`);
await guest.waitForSelector('.tabs');
check(await tabCount('전체') === 2 && await tabCount('공동구매') === 1 && await tabCount('소모임') === 1,
  '내 채팅방 탭 개수 (전체 2 / 공동구매 1 / 소모임 1)');
await guest.click('.tabs a:has-text("소모임")');
await guest.waitForSelector('.tabs a.active[href="#/my?room=SMALL_GROUP"]'); // 다시 그려진 뒤에 읽음
const smallOnly = await guest.locator('.list .room').allTextContents();
check(smallOnly.length === 1 && smallOnly[0].includes(roomName), '소모임 탭은 소모임만');
await guest.screenshot({ path: `${OUT}/rooms-3-my-small.png` });
await guest.click('.tabs a:has-text("공동구매")');
await guest.waitForSelector('.tabs a.active[href="#/my?room=GROUP_PURCHASE"]'); // 다시 그려진 뒤에 읽음
const gpOnly = await guest.locator('.list .room').allTextContents();
check(gpOnly.length === 1 && gpOnly[0].includes(`쌀공구방${run}`), '공동구매 탭은 공동구매만');

// 3-1. 방장 관리: 참여자 3명일 때 방장 나가기 안내, 내보내기, 방장 넘기기
const third = await newUser('third');
await third.goto(`${BASE}/#/rooms`);
await roomRow(third).waitFor();
await roomRow(third).locator('button', { hasText: '참여하기' }).click();
await third.waitForSelector('.conn[data-state=connected]');
await guest.goto(`${BASE}/#/chat/${roomId}`);
await guest.waitForSelector('.conn[data-state=connected]');
await host.goto(`${BASE}/#/chat/${roomId}`);
await host.waitForSelector('.conn[data-state=connected]');
await host.waitForFunction(() => document.querySelector('#count')?.textContent === '3');

await host.click('#actions [data-act=leave]');
await host.waitForTimeout(500);
check(/#\/chat\//.test(host.url()) && await host.locator('#people').isVisible(),
  '방장(3명 이상)이 나가기 → 나가지 않고 참여자 목록을 열어 안내');
await host.screenshot({ path: `${OUT}/rooms-5-people.png` });
check(await guest.locator('[data-act=kick], [data-act=transfer]').count() === 0, '참여자에게는 넘기기·내보내기 버튼이 없음');

await host.click(`#people [data-act=kick][data-name="third${run}"]`);
let kicked = true;
try { await third.waitForURL(/#\/rooms$/, { timeout: 10000 }); } catch { kicked = false; }
check(kicked, '내보낸 사람 화면은 목록으로 이동');
await host.waitForFunction(() => document.querySelector('#count')?.textContent === '2');
check(true, '내보낸 뒤 참여자 수 2명');
await roomRow(third).waitFor();
await roomRow(third).locator('button', { hasText: '참여하기' }).click();
await third.waitForFunction(() => /강퇴/.test(document.getElementById('toast').textContent), null, { timeout: 10000 }).catch(() => {});
check(/강퇴/.test(await third.textContent('#toast')), '내보내진 사람은 다시 참여할 수 없음', await third.textContent('#toast'));
// 위 거절(403)은 의도한 것이라 브라우저 오류 목록에서 뺌
for (let i = errors.length - 1; i >= 0; i--) if (/^third console: .*status of 403/.test(errors[i])) errors.splice(i, 1);

await host.click(`#people [data-act=transfer][data-name="guest${run}"]`);
let gotOwner = true;
try { await guest.waitForSelector('#actions [data-act=delete]', { timeout: 10000 }); } catch { gotOwner = false; }
check(gotOwner, '방장을 넘겨받은 사람 화면에 삭제 버튼이 생김 (실시간)');
await host.waitForFunction(() => !document.querySelector('#actions [data-act=delete]'));
check(true, '넘긴 사람 화면에서는 삭제 버튼이 사라짐');

// 다음 단계(참여자 나가기, 방장 삭제)를 위해 다시 host 에게 넘김 (새 방장도 넘기기 가능한지)
await guest.click('[data-act=people]');
await guest.click(`#people [data-act=transfer][data-name="host${run}"]`);
await host.waitForSelector('#actions [data-act=delete]', { timeout: 10000 });
check(true, '새 방장이 다시 방장을 넘길 수 있음');

// 4. 나가기 (참여자)
await guest.goto(`${BASE}/#/chat/${roomId}`);
await guest.waitForSelector('.conn[data-state=connected]');
check(await guest.locator('#actions [data-act=delete]').count() === 0, '참여자에게는 삭제 버튼이 없음');
await guest.click('#actions [data-act=leave]');
await guest.waitForURL(/#\/rooms$/);
await roomRow(guest).waitFor();
check(await roomRow(guest).locator('button', { hasText: '참여하기' }).count() === 1, '나간 뒤 목록에서 다시 "참여하기"');

// 5. 방장 삭제: 채팅방에 있던 참여자 화면도 목록으로 이동
await roomRow(guest).locator('button', { hasText: '참여하기' }).click();
await guest.waitForSelector('.conn[data-state=connected]');
await host.goto(`${BASE}/#/chat/${roomId}`);
await host.waitForSelector('.conn[data-state=connected]');
await host.screenshot({ path: `${OUT}/rooms-4-chat-owner.png` });
await host.click('#actions [data-act=delete]');
await host.waitForURL(/#\/rooms$/);
let moved = true;
try { await guest.waitForURL(/#\/rooms$/, { timeout: 10000 }); } catch { moved = false; }
check(moved, '삭제 시 채팅방에 있던 참여자도 목록으로 이동');
await host.waitForSelector('#rooms .room, #rooms .empty');
check(await roomRow(host).count() === 0, '삭제한 방이 목록에서 사라짐');
const gone = await fetch(`${BASE}/api/v1/chatrooms/${roomId}`);
// 없는 방 조회는 기존 API 규약상 400(IllegalArgumentException)
check(gone.status === 400 || gone.status === 404, '삭제한 방은 조회되지 않음', String(gone.status));

check(errors.length === 0, '브라우저 오류 없음', errors.join(' | '));
await browser.close();
console.log(`\n실패 ${failed}건`);
process.exit(failed ? 1 : 0);
