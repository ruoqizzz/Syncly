/**
 * Syncly 6-Digit Private Room Relay (Cloudflare Workers + Hibernatable Durable Objects)
 * - Ephemeral in-memory WebSocket relay only: ZERO database, ZERO disk storage, ZERO IP/URL logging.
 * - Uses Cloudflare WebSocket Hibernation (`state.acceptWebSocket`) so idle rooms incur $0 duration billing.
 * - Strictly enforces 2-person private room capacity, collision-safe `?action=create` (409 if occupied),
 *   strict SyncPacket schema allowlisting & bounds clamping, safe close codes, stale-socket pruning,
 *   and authoritative `serverReceivedAtUnix` to eliminate cross-device clock skew.
 */

export interface Env {
  ROOMS: DurableObjectNamespace;
}

const ALLOWED_KINDS = new Set([
  "navigate",
  "scroll",
  "pointer",
  "videoState",
  "heartbeat",
  "requestSync",
]);

interface SocketMeta {
  connectedAtMs: number;
  lastSeenMs: number;
}

interface RateBucket {
  windowStartMs: number;
  count: number;
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);
    if (url.pathname === "/health") {
      return new Response("ok", { status: 200 });
    }
    const match = url.pathname.match(/^\/room\/(\d{6})$/);
    if (!match) {
      return new Response("Not Found", { status: 404 });
    }
    if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") {
      return new Response("Expected WebSocket", { status: 426 });
    }
    const roomCode = match[1];
    const id = env.ROOMS.idFromName(roomCode);
    const stub = env.ROOMS.get(id);
    return stub.fetch(request);
  },
};

export class RoomDurableObject {
  private readonly state: DurableObjectState;
  private readonly encoder = new TextEncoder();
  private readonly rateLimits = new WeakMap<WebSocket, RateBucket>();

  private static readonly MAX_PEERS_PER_ROOM = 2;
  private static readonly MAX_PAYLOAD_BYTES = 8192;
  private static readonly MAX_MSGS_PER_SECOND = 30;
  private static readonly STALE_SOCKET_MS = 120_000;
  private static readonly MAX_URL_LENGTH = 2048;
  private static readonly MAX_TITLE_LENGTH = 300;
  private static readonly MAX_VIDEO_SECONDS = 604_800; // 7 days

  constructor(state: DurableObjectState) {
    this.state = state;
    if (typeof state.setWebSocketAutoResponse === "function") {
      state.setWebSocketAutoResponse(new WebSocketRequestResponsePair("ping", "pong"));
    }
  }

  async fetch(request: Request): Promise<Response> {
    const nowMs = Date.now();
    this.pruneStaleSockets(nowMs);

    const url = new URL(request.url);
    const action = url.searchParams.get("action");
    const activeSockets = this.state.getWebSockets();

    // Prevent birthday-paradox collisions when creating a brand-new 6-digit private room.
    if (action === "create" && activeSockets.length > 0) {
      return new Response("Room occupied", { status: 409 });
    }

    if (activeSockets.length >= RoomDurableObject.MAX_PEERS_PER_ROOM) {
      return new Response("Room full", { status: 429 });
    }

    const pair = new WebSocketPair();
    const client = pair[0];
    const server = pair[1];
    this.state.acceptWebSocket(server);
    this.writeMeta(server, { connectedAtMs: nowMs, lastSeenMs: nowMs });
    this.broadcastPresence();

    return new Response(null, { status: 101, webSocket: client });
  }

  async webSocketMessage(ws: WebSocket, message: string | ArrayBuffer): Promise<void> {
    if (typeof message !== "string") return;
    if (message.length > RoomDurableObject.MAX_PAYLOAD_BYTES) return;
    if (this.encoder.encode(message).byteLength > RoomDurableObject.MAX_PAYLOAD_BYTES) return;

    const nowMs = Date.now();
    const prevMeta = this.readMeta(ws);
    this.writeMeta(ws, { connectedAtMs: prevMeta?.connectedAtMs ?? nowMs, lastSeenMs: nowMs });

    // Per-socket burst rate limit
    const bucket = this.rateLimits.get(ws) ?? { windowStartMs: nowMs, count: 0 };
    if (nowMs - bucket.windowStartMs >= 1000) {
      bucket.windowStartMs = nowMs;
      bucket.count = 0;
    }
    bucket.count += 1;
    this.rateLimits.set(ws, bucket);
    if (bucket.count > RoomDurableObject.MAX_MSGS_PER_SECOND) return;

    // Strictly validate JSON envelope and sanitize every allowed SyncPacket field
    let parsed: { type?: unknown; packet?: unknown };
    try {
      parsed = JSON.parse(message);
    } catch {
      return;
    }
    if (!parsed || parsed.type !== "sync") return;

    const sanitized = this.sanitizePacket(parsed.packet, nowMs / 1000);
    if (!sanitized) return;

    // Re-serialize strictly sanitized envelope with authoritative server arrival timestamp
    const outbound = JSON.stringify({
      type: "sync",
      serverReceivedAtUnix: nowMs / 1000,
      packet: sanitized,
    });

    let droppedAnyPeer = false;
    for (const peer of this.state.getWebSockets()) {
      if (peer !== ws) {
        try {
          peer.send(outbound);
        } catch {
          droppedAnyPeer = true;
          try { peer.close(1011, "send failed"); } catch {}
        }
      }
    }
    if (droppedAnyPeer) {
      this.broadcastPresence();
    }
  }

  async webSocketClose(ws: WebSocket, code: number, reason: string): Promise<void> {
    const safeCode = (code === 1000 || (code >= 3000 && code <= 4999)) ? code : 1000;
    const safeReason = this.truncateUtf8(typeof reason === "string" ? reason : "", 123);
    try { ws.close(safeCode, safeReason); } catch {}
    this.broadcastPresence(ws);
  }

  async webSocketError(ws: WebSocket): Promise<void> {
    try { ws.close(1011, "error"); } catch {}
    this.broadcastPresence(ws);
  }

  private sanitizePacket(raw: unknown, fallbackUnix: number): Record<string, unknown> | null {
    if (!raw || typeof raw !== "object" || Array.isArray(raw)) return null;
    const p = raw as Record<string, unknown>;

    if (typeof p.senderID !== "string" || p.senderID.length === 0 || p.senderID.length > 64) {
      return null;
    }
    if (typeof p.kind !== "string" || !ALLOWED_KINDS.has(p.kind)) {
      return null;
    }

    let pageURL = "";
    if (typeof p.pageURL === "string" && p.pageURL.length > 0) {
      const trimmed = p.pageURL.trim();
      if (trimmed.length > RoomDurableObject.MAX_URL_LENGTH) return null;
      const lower = trimmed.toLowerCase();
      if (!lower.startsWith("http://") && !lower.startsWith("https://")) return null;
      pageURL = trimmed;
    }

    const title = typeof p.title === "string"
      ? p.title.slice(0, RoomDurableObject.MAX_TITLE_LENGTH)
      : "";

    const scrollRatioY = this.clampNumber(p.scrollRatioY, 0, 1, 0);
    const pointerNormX = this.clampNumber(p.pointerNormX, -1, 1, -1);
    const pointerNormY = this.clampNumber(p.pointerNormY, -1, 1, -1);
    const hasVideo = typeof p.hasVideo === "boolean" ? p.hasVideo : (p.kind === "videoState");
    const currentTime = this.clampNumber(p.currentTime, 0, RoomDurableObject.MAX_VIDEO_SECONDS, 0);
    const isPaused = typeof p.isPaused === "boolean" ? p.isPaused : false;
    const playbackRate = this.clampNumber(p.playbackRate, 0.5, 3.0, 1.0);
    const senderIsPro = typeof p.senderIsPro === "boolean" ? p.senderIsPro : false;
    const sentAtUnix = (typeof p.sentAtUnix === "number" && Number.isFinite(p.sentAtUnix) && p.sentAtUnix > 0)
      ? p.sentAtUnix
      : fallbackUnix;

    return {
      senderID: p.senderID,
      kind: p.kind,
      pageURL,
      title,
      scrollRatioY,
      pointerNormX,
      pointerNormY,
      hasVideo,
      currentTime,
      isPaused,
      playbackRate,
      senderIsPro,
      sentAtUnix,
    };
  }

  private clampNumber(value: unknown, min: number, max: number, fallback: number): number {
    if (typeof value !== "number" || !Number.isFinite(value)) return fallback;
    return Math.min(Math.max(value, min), max);
  }

  private truncateUtf8(str: string, maxBytes: number): string {
    if (this.encoder.encode(str).byteLength <= maxBytes) return str;
    let out = str;
    while (out.length > 0 && this.encoder.encode(out).byteLength > maxBytes) {
      out = out.slice(0, -1);
    }
    return out;
  }

  private readMeta(ws: WebSocket): SocketMeta | null {
    try {
      const att = ws.deserializeAttachment() as SocketMeta | null;
      if (att && typeof att.lastSeenMs === "number") return att;
    } catch {}
    return null;
  }

  private writeMeta(ws: WebSocket, meta: SocketMeta) {
    try {
      ws.serializeAttachment(meta);
    } catch {}
  }

  private pruneStaleSockets(nowMs: number) {
    for (const sock of this.state.getWebSockets()) {
      const meta = this.readMeta(sock);
      if (meta && (nowMs - meta.lastSeenMs) > RoomDurableObject.STALE_SOCKET_MS) {
        try { sock.close(1000, "stale"); } catch {}
      }
    }
  }

  private broadcastPresence(excluding?: WebSocket) {
    const excluded = new Set<WebSocket>();
    if (excluding) excluded.add(excluding);

    let pass = 0;
    while (pass < 2) {
      pass += 1;
      const peers = this.state.getWebSockets().filter((s) => !excluded.has(s));
      const payload = JSON.stringify({
        type: "presence",
        peerCount: peers.length,
      });
      let failedThisPass = false;
      for (const peer of peers) {
        try {
          peer.send(payload);
        } catch {
          excluded.add(peer);
          failedThisPass = true;
          try { peer.close(1011, "presence failed"); } catch {}
        }
      }
      if (!failedThisPass) break;
    }
  }
}
