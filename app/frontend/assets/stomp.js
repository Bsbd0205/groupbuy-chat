// 최소 STOMP 1.2 클라이언트 (외부 라이브러리 없음)
// - 서버의 SockJS 엔드포인트 중 raw WebSocket 경로(/ws/websocket)를 사용
// - 연결이 끊기면 지수 백오프로 자동 재연결 → 서버 1대 장애(페일오버) 시에도 다른 서버로 다시 붙음
// - heart-beat 10초: LB 가 50초 동안 조용한 연결을 끊으므로 신호를 주고받고,
//   서버 신호가 끊기면(죽은 서버) 기다리지 않고 끊은 뒤 다시 연결
const HEARTBEAT_MS = 10000; // 서버 신호가 25초(2.5배) 없으면 끊고 재연결 → 응답 없는 서버를 30초 안에 벗어남
export class StompClient {
  constructor({ token, onMessage, onStatus }) {
    this.token = token;
    this.onMessage = onMessage;
    this.onStatus = onStatus || (() => {});
    this.subs = new Map(); // destination -> id
    this.retry = 0;
    this.closed = false;
    this.connected = false;
    this.everConnected = false;
  }

  get url() {
    const proto = location.protocol === 'https:' ? 'wss' : 'ws';
    return `${proto}://${location.host}/ws/websocket`;
  }

  connect() {
    this.onStatus(this.retry ? 'reconnecting' : 'connecting');
    const ws = new WebSocket(this.url);
    this.ws = ws;
    ws.onopen = () => this.frame('CONNECT', {
      'accept-version': '1.2', 'heart-beat': `${HEARTBEAT_MS},${HEARTBEAT_MS}`, Authorization: `Bearer ${this.token}`,
    });
    ws.onmessage = (ev) => { this.lastRx = Date.now(); this.handle(String(ev.data)); };
    ws.onclose = () => this.lost();
  }

  // 연결을 잃음 → 지수 백오프로 재연결
  lost() {
    this.connected = false;
    clearInterval(this.beat);
    if (this.closed) return;
    this.onStatus('disconnected');
    const delay = Math.min(1000 * 2 ** this.retry++, 10000);
    this.timer = setTimeout(() => this.connect(), delay);
  }

  // 응답 없는 서버: 닫기 응답(close handshake)은 오지 않으므로 기다리지 않고 버린 뒤 바로 재연결
  abandon() {
    const ws = this.ws;
    ws.onclose = null;
    ws.onmessage = null;
    try { ws.close(); } catch { /* ignore */ }
    this.lost();
  }

  handle(data) {
    for (const raw of data.split('\0')) {
      if (!raw.trim()) continue;
      const sep = raw.indexOf('\n\n');
      const head = raw.slice(0, sep).replace(/^\n+/, '').split('\n');
      const body = raw.slice(sep + 2);
      const cmd = head[0];
      if (cmd === 'CONNECTED') {
        this.connected = true;
        this.retry = 0;
        this.startHeartbeat(head);
        this.onStatus('connected', { reconnected: this.everConnected });
        this.everConnected = true;
        for (const [dest, id] of this.subs) this.frame('SUBSCRIBE', { id, destination: dest });
      } else if (cmd === 'MESSAGE') {
        try { this.onMessage(JSON.parse(body)); } catch { /* ignore */ }
      } else if (cmd === 'ERROR') {
        // CONNECTED 전의 ERROR = 서버가 연결을 거부함(대개 토큰 무효). 서버 문구로는 인증 실패와 DB 오류를 구분할 수 없어
        // 여기서 로그아웃하지 않고 화면에 알린다(화면이 REST 로 토큰을 확인). 재연결은 백오프로 계속된다
        this.onStatus(this.connected ? 'error' : 'rejected');
      }
    }
  }

  // 서버가 CONNECTED 에 적어 준 heart-beat(sx,sy) 에 맞춰 보내고, 서버 신호가 2.5배 넘게 없으면 끊음
  startHeartbeat(head) {
    const hb = (head.find((h) => h.startsWith('heart-beat:')) || 'heart-beat:0,0').slice(11).split(',').map(Number);
    const [sx, sy] = hb;
    const sendEvery = sy > 0 ? Math.max(HEARTBEAT_MS, sy) : 0;
    const expectEvery = sx > 0 ? Math.max(HEARTBEAT_MS, sx) : 0;
    clearInterval(this.beat);
    if (!sendEvery && !expectEvery) return;
    let lastTx = Date.now();
    this.lastRx = Date.now();
    this.beat = setInterval(() => {
      if (this.ws?.readyState !== WebSocket.OPEN) return;
      if (sendEvery && Date.now() - lastTx >= sendEvery - 1000) { this.ws.send('\n'); lastTx = Date.now(); }
      if (expectEvery && Date.now() - this.lastRx > expectEvery * 2.5) this.abandon();
    }, 2000); // 확인 주기가 길면 감지가 그만큼 늦어짐
  }

  frame(cmd, headers, body = '') {
    if (this.ws?.readyState !== WebSocket.OPEN) return false;
    const h = Object.entries(headers).map(([k, v]) => `${k}:${v}`).join('\n');
    this.ws.send(`${cmd}\n${h}\n\n${body}\0`);
    return true;
  }

  subscribe(destination) {
    const id = `sub-${this.subs.size}`;
    this.subs.set(destination, id);
    if (this.connected) this.frame('SUBSCRIBE', { id, destination });
  }

  send(destination, payload) {
    return this.frame('SEND', { destination, 'content-type': 'application/json' }, JSON.stringify(payload));
  }

  close() {
    this.closed = true;
    clearTimeout(this.timer);
    clearInterval(this.beat);
    this.ws?.close();
  }
}
