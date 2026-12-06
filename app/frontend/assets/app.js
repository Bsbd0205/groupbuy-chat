import { auth, get, post, del, api } from './api.js';
import { StompClient } from './stomp.js';

const $view = document.getElementById('view');
let cleanup = null; // 화면 전환 시 정리할 작업 (WebSocket 종료 등)
// 화면 전환 번호. 데이터를 기다리는 사이 다른 화면으로 이동하면, 늦게 온 응답이 새 화면을
// 덮어쓰거나(오류 메시지 포함) 보이지 않는 채팅 연결을 여는 일이 없게 각 화면이 await 뒤에 확인함
let navSeq = 0;
const stillHere = () => { const seq = navSeq; return () => seq === navSeq; };

// ---------- 유틸 ----------
const esc = (s) => String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const won = (n) => `${Number(n || 0).toLocaleString('ko-KR')}원`;
const fmtTime = (s) => (s ? new Date(s).toLocaleString('ko-KR', { month: 'numeric', day: 'numeric', hour: '2-digit', minute: '2-digit' }) : '');
const clock = (s) => (s ? new Date(s).toLocaleTimeString('ko-KR', { hour: '2-digit', minute: '2-digit' }) : '');

function dday(deadline) {
  const days = Math.ceil((new Date(deadline) - Date.now()) / 864e5);
  if (days < 0) return '마감';
  return days === 0 ? 'D-DAY' : `D-${days}`;
}

function toast(msg, kind = 'info') {
  const t = document.getElementById('toast');
  t.textContent = msg;
  t.className = `toast show ${kind}`;
  clearTimeout(toast.timer);
  toast.timer = setTimeout(() => (t.className = 'toast'), 2800);
}

function requireLogin() {
  if (auth.get()) return true;
  toast('로그인이 필요합니다.');
  location.hash = `#/login?next=${encodeURIComponent(location.hash)}`;
  return false;
}

function form(el) {
  return Object.fromEntries(new FormData(el).entries());
}

async function guarded(fn, btn) {
  if (btn) btn.disabled = true;
  try { await fn(); } catch (e) { toast(e.message, 'error'); } finally { if (btn) btn.disabled = false; }
}

function renderAccount() {
  const me = auth.get();
  document.getElementById('account').innerHTML = me
    ? `<span class="who">${esc(me.nickname)}</span><button class="link" id="logout">로그아웃</button>`
    : `<a href="#/login">로그인</a><a class="btn small" href="#/signup">회원가입</a>`;
  document.querySelectorAll('[data-auth="in"]').forEach((el) => (el.hidden = !me));
  document.getElementById('logout')?.addEventListener('click', () => {
    auth.clear();
    renderAccount();
    location.hash = '#/';
  });
}

const STATUS = { RECRUITING: '모집 중', COMPLETED: '모집 완료', CANCELLED: '취소' };

// ---------- 화면: 공동구매 목록 ----------
async function listView(params) {
  const here = stillHere();
  const region = params.get('region') || '';
  const status = params.get('status') || '';
  $view.innerHTML = `
    <section class="hero">
      <div>
        <h1>이웃과 나눠 사고, 바로 이야기해요</h1>
        <p>공동구매에 참여하면 참여자 채팅방에 자동으로 들어갑니다.</p>
      </div>
      <a class="btn" href="#/new">공동구매 열기</a>
    </section>
    <form class="filters" id="filters">
      <input name="region" placeholder="지역 (예: 수지구)" value="${esc(region)}">
      <select name="status">
        <option value="">전체 상태</option>
        ${Object.entries(STATUS).map(([k, v]) => `<option value="${k}" ${k === status ? 'selected' : ''}>${v}</option>`).join('')}
      </select>
      <button class="btn ghost">검색</button>
    </form>
    <div id="list" class="grid"><p class="muted">불러오는 중…</p></div>`;

  document.getElementById('filters').addEventListener('submit', (e) => {
    e.preventDefault();
    const q = new URLSearchParams(Object.entries(form(e.target)).filter(([, v]) => v));
    location.hash = `#/?${q}`;
  });

  const q = new URLSearchParams();
  if (region) q.set('region', region);
  if (status) q.set('status', status);
  // 20개씩 (서버가 최신순 페이지로 줌). 다음 페이지가 있으면 '더 보기'
  const $list = document.getElementById('list');
  let page = 0;
  const loadPage = async () => {
    q.set('page', page);
    const data = await get(`/api/v1/group-buying?${q}`);
    if (!here()) return;
    const posts = data.posts || [];
    $list.querySelector('.more')?.remove();
    if (page === 0) {
      $list.innerHTML = posts.length ? '' : `<div class="empty">아직 공동구매가 없어요. 첫 공동구매를 열어 보세요.</div>`;
    }
    $list.insertAdjacentHTML('beforeend', posts.map(card).join(''));
    if (data.hasNext) {
      $list.insertAdjacentHTML('beforeend', `<button class="btn ghost more">더 보기</button>`);
      $list.querySelector('.more').addEventListener('click', async (e) => {
        e.target.disabled = true;
        page += 1;
        try { await loadPage(); } catch (err) { e.target.disabled = false; page -= 1; toast(err.message, 'error'); }
      });
    }
  };
  try {
    await loadPage();
  } catch (e) {
    if (!here()) return;
    $list.innerHTML = `<div class="empty error">${esc(e.message)}</div>`;
  }
}

function card(p) {
  const pct = Math.min(100, p.progressPercentage ?? 0);
  return `
    <a class="card" href="#/post/${p.id}">
      <div class="card-top">
        <span class="chip">${esc(p.category)}</span>
        <span class="chip ${p.status === 'RECRUITING' && !p.isExpired ? 'live' : 'off'}">${p.isExpired ? '마감' : esc(STATUS[p.status] || p.status)}</span>
      </div>
      <h3>${esc(p.title)}</h3>
      <p class="muted small">${esc(p.region)} · ${esc(p.creatorNickname || '')}</p>
      <div class="bar"><span style="width:${pct}%"></span></div>
      <div class="card-foot">
        <span><b>${won(p.currentAmount)}</b> / ${won(p.targetAmount)}</span>
        <span>${p.currentParticipants}/${p.targetParticipants}명 · ${dday(p.deadline)}</span>
      </div>
    </a>`;
}

// ---------- 화면: 공동구매 작성 ----------
function newView() {
  if (!requireLogin()) return;
  const tomorrow = new Date(Date.now() + 3 * 864e5);
  tomorrow.setMinutes(tomorrow.getMinutes() - tomorrow.getTimezoneOffset());
  $view.innerHTML = `
    <h2>공동구매 열기</h2>
    <form class="panel stack" id="f">
      <label>제목<input name="title" required maxlength="100" placeholder="예: 휴지 30롤 같이 사요"></label>
      <div class="row">
        <label>카테고리
          <select name="category">${['식품', '생활용품', '주방', '육아', '반려동물', '기타'].map((c) => `<option>${c}</option>`).join('')}</select>
        </label>
        <label>거래 지역<input name="region" required placeholder="예: 경기 용인시 수지구"></label>
      </div>
      <label>내용<textarea name="content" required rows="5" placeholder="상품, 나눌 방법, 만날 장소 등을 적어 주세요"></textarea></label>
      <div class="row">
        <label>목표 금액(원)<input name="targetAmount" type="number" min="1000" step="1000" required value="30000"></label>
        <label>모집 인원<input name="targetParticipants" type="number" min="2" max="100" required value="3"></label>
        <label>마감<input name="deadline" type="datetime-local" required value="${tomorrow.toISOString().slice(0, 16)}"></label>
      </div>
      <div class="row">
        <label>채팅방 이름<input name="chatRoomName" required maxlength="50" placeholder="예: 휴지 공구방"></label>
        <label>채팅방 최대 인원<input name="chatRoomMaxParticipants" type="number" min="2" max="100" required value="10"></label>
      </div>
      <div class="actions"><a class="btn ghost" href="#/">취소</a><button class="btn">만들기</button></div>
    </form>`;
  document.getElementById('f').addEventListener('submit', (e) => {
    e.preventDefault();
    const v = form(e.target);
    guarded(async () => {
      const p = await post('/api/v1/group-buying', {
        ...v,
        targetAmount: Number(v.targetAmount),
        targetParticipants: Number(v.targetParticipants),
        chatRoomMaxParticipants: Number(v.chatRoomMaxParticipants),
      });
      toast('공동구매를 열었어요.', 'ok');
      location.hash = `#/post/${p.id}`;
    }, e.submitter);
  });
}

// ---------- 화면: 공동구매 상세 ----------
async function postView(id) {
  const here = stillHere();
  const p = await get(`/api/v1/group-buying/${id}`);
  const me = auth.get();
  let participants = [];
  if (me) {
    try { participants = await get(`/api/v1/group-buying/${id}/participants`); } catch { /* 권한 없음 */ }
  }
  if (!here()) return;
  const joined = me && participants.some((x) => x.memberId === me.id);
  const isOwner = me && p.creatorId === me.id;
  const open = p.status === 'RECRUITING' && !p.isExpired;
  const pct = Math.min(100, p.progressPercentage ?? 0);

  $view.innerHTML = `
    <a class="back" href="#/">← 목록</a>
    <article class="panel detail">
      <div class="card-top">
        <span class="chip">${esc(p.category)}</span>
        <span class="chip ${open ? 'live' : 'off'}">${p.isExpired ? '마감' : esc(STATUS[p.status] || p.status)}</span>
      </div>
      <h2>${esc(p.title)}</h2>
      <p class="muted">${esc(p.region)} · ${esc(p.creatorNickname || '')} · 마감 ${fmtTime(p.deadline)} (${dday(p.deadline)})</p>
      <div class="bar big"><span style="width:${pct}%"></span></div>
      <div class="stats">
        <div><small>모인 금액</small><b>${won(p.currentAmount)}</b><small>목표 ${won(p.targetAmount)}</small></div>
        <div><small>참여 인원</small><b>${p.currentParticipants}명</b><small>목표 ${p.targetParticipants}명</small></div>
        <div><small>달성률</small><b>${pct}%</b><small>조회 ${p.viewCount ?? 0}</small></div>
      </div>
      <p class="content">${esc(p.content).replace(/\n/g, '<br>')}</p>
      <div class="actions" id="actions"></div>
    </article>
    ${participants.length ? `
    <section class="panel">
      <h3>참여자 ${participants.length}명</h3>
      <ul class="people">${participants.map((x) => `<li><span>${esc(x.memberNickname)}</span><span class="muted">${won(x.contributedAmount)}</span></li>`).join('')}</ul>
    </section>` : ''}`;

  const $a = document.getElementById('actions');
  if (joined || isOwner) {
    $a.innerHTML = `<a class="btn" href="#/chat/${p.chatRoomId}">채팅방 입장</a>
      ${isOwner ? `<button class="btn danger ghost" id="delete">삭제</button>` : `<button class="btn ghost" id="leave">참여 취소</button>`}`;
  } else if (open) {
    $a.innerHTML = `<form id="join" class="inline">
        <input name="amount" type="number" min="1000" step="1000" required placeholder="참여 금액(원)" value="10000">
        <button class="btn">참여하기</button>
      </form>`;
  }

  document.getElementById('join')?.addEventListener('submit', (e) => {
    e.preventDefault();
    if (!requireLogin()) return;
    guarded(async () => {
      await post(`/api/v1/group-buying/${id}/join`, { contributedAmount: Number(form(e.target).amount) });
      toast('참여했어요. 채팅방에 들어갈 수 있어요.', 'ok');
      route();
    }, e.submitter);
  });
  document.getElementById('leave')?.addEventListener('click', (e) => guarded(async () => {
    await post(`/api/v1/group-buying/${id}/leave`);
    toast('참여를 취소했어요.');
    route();
  }, e.target));
  document.getElementById('delete')?.addEventListener('click', (e) => {
    if (!confirm('이 공동구매를 삭제할까요?')) return;
    guarded(async () => {
      await del(`/api/v1/group-buying/${id}`);
      toast('삭제했어요.');
      location.hash = '#/';
    }, e.target);
  });
}

// ---------- 화면: 소모임 채팅방 목록 ----------
async function roomsView(params) {
  const here = stillHere();
  const region = params.get('region') || '';
  $view.innerHTML = `
    <section class="hero">
      <div><h1>소모임 채팅</h1><p>동네 이웃과 관심사로 모이는 채팅방이에요.</p></div>
      <a class="btn" href="#/rooms/new">소모임 만들기</a>
    </section>
    <form class="filters" id="filters">
      <input name="region" placeholder="지역 (예: 수지구)" value="${esc(region)}">
      <button class="btn ghost">검색</button>
    </form>
    <div id="rooms" class="list"><p class="muted">불러오는 중…</p></div>`;

  document.getElementById('filters').addEventListener('submit', (e) => {
    e.preventDefault();
    const v = form(e.target).region.trim();
    location.hash = v ? `#/rooms?region=${encodeURIComponent(v)}` : '#/rooms';
  });

  // 지역은 부분 일치로 거름 (서버 검색은 문자열이 완전히 같아야만 찾음)
  const [data, mine] = await Promise.all([
    get('/api/v1/chatrooms?type=SMALL_GROUP'),
    auth.get() ? get('/api/v1/chatrooms/my').catch(() => ({})) : {},
  ]);
  if (!here()) return;
  const joined = new Set((mine.chatRooms || []).map((r) => r.id));
  const rooms = (data.chatRooms || []).filter((r) => !region || (r.region || '').includes(region));

  document.getElementById('rooms').innerHTML = rooms.length
    ? rooms.map((r) => {
      const isIn = joined.has(r.id);
      const full = r.currentParticipants >= r.maxParticipants;
      const action = isIn
        ? `<a class="btn small" href="#/chat/${r.id}">들어가기</a>`
        : full
          ? `<button class="btn small" disabled>가득 참</button>`
          : `<button class="btn small" data-join="${r.id}">참여하기</button>`;
      return `
      <div class="room">
        <div>
          <b>${esc(r.name)}</b> ${isIn ? '<span class="chip live">참여 중</span>' : ''}
          <p class="muted small">${esc(r.region)} · ${esc(r.creatorNickname || '')}${r.description ? ` · ${esc(r.description)}` : ''}</p>
        </div>
        <div class="room-right"><span class="muted small">${r.currentParticipants}/${r.maxParticipants}명</span>${action}</div>
      </div>`;
    }).join('')
    : `<div class="empty">${region ? '조건에 맞는 소모임이 없어요.' : '아직 소모임이 없어요. 첫 소모임을 만들어 보세요.'}</div>`;

  // 참여하지 않은 방만 참여 요청을 보냄 (이미 참여 중이면 바로 '들어가기' 링크)
  document.querySelectorAll('[data-join]').forEach((b) => b.addEventListener('click', () => {
    if (!requireLogin()) return;
    const rid = b.dataset.join;
    guarded(async () => {
      try { await post(`/api/v1/chatrooms/${rid}/join`); } catch (e) {
        if (!/이미/.test(e.message)) throw e;
      }
      location.hash = `#/chat/${rid}`;
    }, b);
  }));
}

// ---------- 화면: 소모임 만들기 ----------
function roomNewView() {
  if (!requireLogin()) return;
  $view.innerHTML = `
    <h2>소모임 만들기</h2>
    <form class="panel stack" id="f">
      <label>이름<input name="name" required maxlength="50" placeholder="예: 주말 아침 등산"></label>
      <div class="row">
        <label>지역<input name="region" required placeholder="예: 경기 용인시 수지구"></label>
        <label>최대 인원<input name="maxParticipants" type="number" min="2" max="50" value="10" required></label>
      </div>
      <label>소개<textarea name="description" rows="3" maxlength="200" placeholder="어떤 모임인지 적어 주세요"></textarea></label>
      <div class="actions"><a class="btn ghost" href="#/rooms">취소</a><button class="btn">만들기</button></div>
    </form>`;
  document.getElementById('f').addEventListener('submit', (e) => {
    e.preventDefault();
    const v = form(e.target);
    guarded(async () => {
      const r = await post('/api/v1/chatrooms', { ...v, type: 'SMALL_GROUP', maxParticipants: Number(v.maxParticipants) });
      toast('소모임을 만들었어요.', 'ok');
      location.hash = `#/chat/${r.id}`;
    }, e.submitter);
  });
}

// ---------- 화면: 채팅방 ----------
async function chatView(roomId) {
  if (!requireLogin()) return;
  const me = auth.get();
  const here = stillHere();
  let room = await get(`/api/v1/chatrooms/${roomId}`);
  if (!here()) return;
  // 방장 넘기기·내보내기·나가기·삭제는 소모임에서만.
  // (공동구매 방에서 하면 글 주최자·참여 금액과 어긋남. 공동구매는 글에서 참여 취소·삭제)
  const small = room.type === 'SMALL_GROUP';
  $view.innerHTML = `
    <div class="chat">
      <div class="chat-head">
        <a class="back" href="javascript:history.back()">←</a>
        <div><b>${esc(room.name)}</b><div class="muted small">${esc(room.region)} ·
          <button class="link people-toggle" data-act="people">참여자 <span id="count">${room.currentParticipants}</span>명 ▾</button></div></div>
        <span class="conn" id="conn">연결 중</span>
        <span class="chat-actions" id="actions"></span>
      </div>
      <div class="people-panel" id="people" hidden></div>
      <div class="messages" id="msgs"></div>
      <form class="composer" id="send">
        <input name="content" autocomplete="off" maxlength="1000" placeholder="메시지 입력" required>
        <button class="btn">보내기</button>
      </form>
    </div>`;

  const $msgs = document.getElementById('msgs');
  const $people = document.getElementById('people');
  let participants = [];
  const isOwner = () => room.creatorId === me.id;

  // 방장 여부·참여자는 넘기기·내보내기·입퇴장으로 바뀌므로 다시 그림
  const renderActions = () => {
    document.getElementById('actions').innerHTML = small
      ? `<button class="link" data-act="leave">나가기</button>${isOwner() ? '<button class="link danger" data-act="delete">삭제</button>' : ''}`
      : '';
  };
  const renderPeople = () => {
    document.getElementById('count').textContent = room.currentParticipants;
    $people.innerHTML = `<ul class="people">${participants.map((p) => {
      const self = p.memberId === me.id;
      const manage = small && isOwner() && !self
        ? `<span class="people-actions">
            <button class="btn small ghost" data-act="transfer" data-id="${p.memberId}" data-name="${esc(p.nickname)}">방장 넘기기</button>
            <button class="btn small danger ghost" data-act="kick" data-id="${p.memberId}" data-name="${esc(p.nickname)}">내보내기</button>
          </span>`
        : '';
      return `<li><span>${esc(p.nickname)}${p.isCreator ? ' <span class="chip live">방장</span>' : ''}${self ? ' <span class="muted small">(나)</span>' : ''}</span>${manage}</li>`;
    }).join('')}</ul>`;
  };
  const refresh = async () => {
    try {
      [room, participants] = await Promise.all([get(`/api/v1/chatrooms/${roomId}`), get(`/api/v1/chatrooms/${roomId}/participants`)]);
      if (!here()) return;
      renderActions();
      renderPeople();
    } catch { /* 방이 삭제된 경우 등: DELETED 알림이 처리 */ }
  };
  renderActions();
  refresh();

  const seen = new Set();
  const add = (m) => {
    if (m.id && seen.has(m.id)) return;
    if (m.id) seen.add(m.id);
    const el = document.createElement('div');
    if (m.type === 'TALK') {
      const mine = m.senderId === me.id;
      el.className = `msg ${mine ? 'mine' : ''}`;
      el.innerHTML = `${mine ? '' : `<div class="nick">${esc(m.senderNickname)}</div>`}
        <div class="bubble">${esc(m.content)}</div><time>${clock(m.createdAt)}</time>`;
    } else {
      el.className = 'sys';
      el.textContent = m.content;
    }
    const atBottom = $msgs.scrollHeight - $msgs.scrollTop - $msgs.clientHeight < 80;
    // 재연결·재동기화로 뒤늦게 받은 메시지는 id 순서 자리에 넣음 (맨 아래에 붙이면 순서가 뒤섞임)
    if (m.id) el.dataset.id = m.id;
    const next = m.id && [...$msgs.querySelectorAll('[data-id]')].find((x) => Number(x.dataset.id) > m.id);
    $msgs.insertBefore(el, next || null);
    if (atBottom || m.senderId === me.id) $msgs.scrollTop = $msgs.scrollHeight;
  };

  // 최근 메시지 (DB). 재연결·재동기화(RESYNC) 뒤에도 다시 불러 놓친 메시지를 채움 (id 로 중복 제거)
  const loadRecent = async () => {
    const recent = await get(`/api/v1/chatrooms/${roomId}/messages/recent?count=50`);
    if (!here()) return;
    [...recent].sort((a, b) => new Date(a.createdAt) - new Date(b.createdAt)).forEach(add);
  };
  try {
    await loadRecent();
    $msgs.scrollTop = $msgs.scrollHeight;
  } catch (e) {
    $msgs.innerHTML = `<div class="sys">${esc(e.message)}</div>`;
  }
  if (!here()) return; // 이미 다른 화면이면 WebSocket 을 열지 않음

  const $conn = document.getElementById('conn');
  const LABEL = { connecting: '연결 중', reconnecting: '재연결 중', connected: '실시간', disconnected: '연결 끊김', error: '오류', rejected: '연결 거부' };
  const client = new StompClient({
    token: auth.token(),
    onMessage: (m) => {
      if (m.type === 'RESYNC') { // Redis 장애로 이 서버에 전달되지 못한 메시지가 있음 → 다시 불러옴
        loadRecent().catch(() => {});
        return;
      }
      if (m.type === 'DELETED') { // 방장이 방을 삭제함 → 목록으로
        toast('방장이 소모임을 삭제했어요.');
        if (here()) location.hash = '#/rooms';
        return;
      }
      if (m.type === 'KICK' && m.senderId === me.id) { // 내가 내보내짐 (KICK 의 senderId 는 내보내진 사람)
        toast('방장이 이 소모임에서 내보냈어요.', 'error');
        if (here()) location.hash = '#/rooms';
        return;
      }
      add(m);
      if (m.type !== 'TALK') refresh();
    },
    onStatus: (s, info) => {
      $conn.textContent = LABEL[s] || s;
      $conn.dataset.state = s;
      if (info?.reconnected) { loadRecent().catch(() => {}); refresh(); } // 끊긴 동안의 메시지·참여자 변화 반영
      // 서버가 연결을 거부함 → 토큰이 아직 유효한지 REST 로 확인. 401 이면 api() 가 로그아웃 후 로그인 화면으로 보내고,
      // 화면 전환이 cleanup 으로 WebSocket 을 닫는다. 무효 토큰으로 끝없이 재연결하지 않게 함 (2026-12-05 S4 JWT 교체 훈련)
      if (s === 'rejected') api('GET', '/api/v1/auth/me').catch(() => {});
    },
  });
  client.subscribe(`/topic/chatroom/${roomId}`);
  client.connect();
  cleanup = () => client.close();

  // 헤더·참여자 목록의 버튼 (다시 그려지므로 위임으로 처리)
  document.querySelector('.chat').addEventListener('click', (e) => {
    const b = e.target.closest('[data-act]');
    if (!b) return;
    const { act, id, name } = b.dataset;
    if (act === 'people') {
      $people.hidden = !$people.hidden;
      return;
    }
    if (act === 'leave') {
      if (isOwner() && room.currentParticipants > 2) {
        toast('방장은 참여자 목록에서 방장을 넘긴 뒤 나갈 수 있어요.');
        $people.hidden = false;
        return;
      }
      if (!confirm('이 소모임에서 나갈까요?')) return;
      guarded(async () => {
        await post(`/api/v1/chatrooms/${roomId}/leave`);
        toast('소모임에서 나왔어요.', 'ok');
        location.hash = '#/rooms';
      }, b);
    } else if (act === 'delete') {
      if (!confirm('소모임을 삭제할까요?\n대화 내용도 모두 지워지고 되돌릴 수 없어요.')) return;
      guarded(async () => {
        await del(`/api/v1/chatrooms/${roomId}`);
        toast('소모임을 삭제했어요.', 'ok');
        location.hash = '#/rooms';
      }, b);
    } else if (act === 'transfer') {
      if (!confirm(`${name}님에게 방장을 넘길까요?`)) return;
      guarded(async () => {
        await post(`/api/v1/chatrooms/${roomId}/transfer/${id}`);
        toast(`${name}님이 방장이 되었어요.`, 'ok');
        await refresh();
      }, b);
    } else if (act === 'kick') {
      if (!confirm(`${name}님을 내보낼까요?\n내보낸 사람은 이 소모임에 다시 들어올 수 없어요.`)) return;
      guarded(async () => {
        await post(`/api/v1/chatrooms/${roomId}/kick/${id}`);
        toast(`${name}님을 내보냈어요.`, 'ok');
        await refresh();
      }, b);
    }
  });

  document.getElementById('send').addEventListener('submit', (e) => {
    e.preventDefault();
    const input = e.target.content;
    const content = input.value.trim();
    if (!content) return;
    if (!client.send('/app/chat/message', { chatRoomId: Number(roomId), type: 'TALK', content })) {
      toast('연결이 끊겨 있어요. 잠시 후 다시 시도해 주세요.', 'error');
      return;
    }
    input.value = '';
  });
}

// ---------- 화면: 내 활동 ----------
const ROOM_TABS = { '': '전체', GROUP_PURCHASE: '공동구매', SMALL_GROUP: '소모임' };

async function myView(params) {
  if (!requireLogin()) return;
  const tab = ROOM_TABS[params.get('room')] ? params.get('room') : '';
  const here = stillHere();
  const [posts, rooms] = await Promise.all([get('/api/v1/group-buying/my'), get('/api/v1/chatrooms/my')]);
  if (!here()) return;
  const all = rooms.chatRooms || [];
  const count = (t) => (t ? all.filter((r) => r.type === t).length : all.length);
  const shown = tab ? all.filter((r) => r.type === tab) : all;
  $view.innerHTML = `
    <h2>내 활동</h2>
    <h3>내 공동구매</h3>
    <div class="grid">${(posts.posts || []).map(card).join('') || '<div class="empty">없어요.</div>'}</div>
    <h3>내 채팅방</h3>
    <nav class="tabs">${Object.entries(ROOM_TABS).map(([k, v]) =>
      `<a href="#/my${k ? `?room=${k}` : ''}" class="${k === tab ? 'active' : ''}">${v} <span>${count(k)}</span></a>`).join('')}</nav>
    <div class="list">${shown.map((r) => `
      <a class="room" href="#/chat/${r.id}"><div><b>${esc(r.name)}</b>
      <p class="muted small">${r.type === 'SMALL_GROUP' ? '소모임' : '공동구매'} · ${esc(r.region)}</p></div>
      <span class="muted small">${r.currentParticipants}명</span></a>`).join('') || '<div class="empty">없어요.</div>'}</div>`;
}

// ---------- 화면: 로그인 / 회원가입 ----------
function authView(mode, params) {
  const signup = mode === 'signup';
  $view.innerHTML = `
    <form class="panel stack narrow" id="f">
      <h2>${signup ? '회원가입' : '로그인'}</h2>
      <label>이메일<input name="email" type="email" required autocomplete="email"></label>
      <label>비밀번호<input name="password" type="password" required minlength="${signup ? 8 : 1}" autocomplete="${signup ? 'new-password' : 'current-password'}"></label>
      ${signup ? '<label>닉네임<input name="nickname" required minlength="2" maxlength="20"></label>' : ''}
      <button class="btn">${signup ? '가입하기' : '로그인'}</button>
      <p class="muted small center">${signup ? '이미 계정이 있나요? <a href="#/login">로그인</a>' : '처음이신가요? <a href="#/signup">회원가입</a>'}</p>
    </form>`;
  document.getElementById('f').addEventListener('submit', (e) => {
    e.preventDefault();
    const v = form(e.target);
    guarded(async () => {
      if (signup) await post('/api/v1/auth/signup', v);
      const res = await api('POST', '/api/v1/auth/login', { email: v.email, password: v.password });
      auth.set(res.data);
      renderAccount();
      toast(`${res.data.nickname}님 반가워요.`, 'ok');
      location.hash = params.get('next') || '#/';
    }, e.submitter);
  });
}

// ---------- 라우터 ----------
async function route() {
  cleanup?.();
  cleanup = null;
  navSeq++;
  // 401 로 강제 로그아웃되면(api.js 가 토큰을 지우고 화면만 이동) 상단 메뉴가 로그인 상태로 남았음 → 화면을 바꿀 때마다 맞춤
  renderAccount();
  const here = stillHere();
  const [path, qs] = (location.hash.slice(1) || '/').split('?');
  const params = new URLSearchParams(qs);
  const parts = path.split('/').filter(Boolean);
  document.querySelectorAll('.nav a').forEach((a) => a.classList.toggle('active', a.getAttribute('href') === `#/${parts[0] || ''}`));
  window.scrollTo(0, 0);
  try {
    switch (parts[0]) {
      case undefined: return await listView(params);
      case 'new': return newView();
      case 'post': return await postView(parts[1]);
      case 'rooms': return parts[1] === 'new' ? roomNewView() : await roomsView(params);
      case 'chat': return await chatView(parts[1]);
      case 'my': return await myView(params);
      case 'login': return authView('login', params);
      case 'signup': return authView('signup', params);
      default: $view.innerHTML = '<div class="empty">페이지를 찾을 수 없어요.</div>';
    }
  } catch (e) {
    if (here()) $view.innerHTML = `<div class="empty error">${esc(e.message)}</div>`;
  }
}

window.addEventListener('hashchange', route);
renderAccount();
route();
