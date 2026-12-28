/**
 * Syncly 6-Digit Private Room Relay (Cloudflare Workers + Hibernatable Durable Objects)
 * - Ephemeral in-memory WebSocket relay only: ZERO database, ZERO disk storage, ZERO IP/URL logging.
 * - Uses Cloudflare WebSocket Hibernation (`state.acceptWebSocket`) so idle rooms incur $0 duration billing.
 * - Strictly validates JSON envelope (`type === "sync"`), blocks `presence` spoofing, enforces UTF-8 byte cap,
 *   rate-limits abusive bursts, and stamps `serverReceivedAtUnix` to eliminate cross-device clock skew.
 */

export interface Env {
  ROOMS: DurableObjectNamespace;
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

interface RateBucket {
  windowStartMs: number;
  count: number;
}

export class RoomDurableObject {
  private readonly state: DurableObjectState;
  private readonly encoder = new TextEncoder();
  private readonly rateLimits = new WeakMap<WebSocket, RateBucket>();

  private static readonly MAX_PEERS_PER_ROOM = 8;
  private static readonly MAX_PAYLOAD_BYTES = 8192;
  private static readonly MAX_MSGS_PER_SECOND = 30;

  constructor(state: DurableObjectState) {
    this.state = state;
  }

  async fetch(request: Request): Promise<Response> {
    const activeSockets = this.state.getWebSockets();
    if (activeSockets.length >= RoomDurableObject.MAX_PEERS_PER_ROOM) {
      return new Response("Room full", { status: 429 });
    }

    const pair = new WebSocketPair();
    const client = pair[0];
    const server = pair[1];
    this.state.acceptWebSocket(server);
    this.broadcastPresence();

    return new Response(null, { status: 101, webSocket: client });
  }

  async webSocketMessage(ws: WebSocket, message: string | ArrayBuffer): Promise<void> {
    if (typeof message !== "string") return;
    if (message.length > RoomDurableObject.MAX_PAYLOAD_BYTES) return;
    if (this.encoder.encode(message).byteLength > RoomDurableObject.MAX_PAYLOAD_BYTES) return;

    // Per-socket burst rate limit
    const nowMs = Date.now();
    const bucket = this.rateLimits.get(ws) ?? { windowStartMs: nowMs, count: 0 };
    if (nowMs - bucket.windowStartMs >= 1000) {
      bucket.windowStartMs = nowMs;
      bucket.count = 0;
    }
    bucket.count += 1;
    this.rateLimits.set(ws, bucket);
    if (bucket.count > RoomDurableObject.MAX_MSGS_PER_SECOND) return;

    // Strictly validate JSON schema and reject spoofed control frames (e.g. type === "presence")
    let parsed: { type?: unknown; packet?: Record<string, unknown> };
    try {
      parsed = JSON.parse(message);
    } catch {
      return;
    }
    if (
      !parsed ||
      parsed.type !== "sync" ||
      !parsed.packet ||
      typeof parsed.packet !== "object" ||
      typeof parsed.packet.senderID !== "string" ||
      parsed.packet.senderID.length === 0 ||
      parsed.packet.senderID.length > 64 ||
      typeof parsed.packet.kind !== "string"
    ) {
      return;
    }

    // Re-serialize sanitized envelope with authoritative server arrival timestamp (eliminates device clock skew)
    const outbound = JSON.stringify({
      type: "sync",
      serverReceivedAtUnix: nowMs / 1000,
      packet: parsed.packet,
    });

    for (const peer of this.state.getWebSockets()) {
      if (peer !== ws) {
        try {
          peer.send(outbound);
        } catch {
          try { peer.close(1011, "send failed"); } catch {}
        }
      }
    }
  }

  async webSocketClose(ws: WebSocket, code: number, reason: string): Promise<void> {
    const safeCode = (code === 1005 || code === 1006 || code < 1000 || code > 4999) ? 1000 : code;
    try { ws.close(safeCode, reason); } catch {}
    this.broadcastPresence(ws);
  }

  async webSocketError(ws: WebSocket): Promise<void> {
    try { ws.close(1011, "error"); } catch {}
    this.broadcastPresence(ws);
  }

  private broadcastPresence(excluding?: WebSocket) {
    const peers = this.state.getWebSockets().filter((s) => s !== excluding);
    const payload = JSON.stringify({
      type: "presence",
      peerCount: peers.length,
    });
    for (const peer of peers) {
      try {
        peer.send(payload);
      } catch {
        try { peer.close(1011, "presence failed"); } catch {}
      }
    }
  }
}
