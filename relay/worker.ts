import { DurableObject } from "cloudflare:workers";

interface Env { ROOMS: DurableObjectNamespace<Table>; TABLE_KEY?: string }
interface Room { born: number; last: number; next: number }
interface Peer { id: number; opened: number; last: number; window: number; count: number }
const PROTOCOL = "twentynine-relay-v1";
const IDLE = 10 * 60_000;
const LIFETIME = 6 * 60 * 60_000;
const DEAD = 14_000;
const DATA = 1;
const SELF = 2;
const JOINED = 3;
const LEFT = 4;
const MAX_FRAME = 32_768;
// Per socket and second. The host answers every move once per guest and sends the standby its save.
const MAX_RATE = 160;

const missing = () => new Response(null, { status: 404 });

// Opening a table needs the owner's key, joining one needs only its room. Without a configured key nobody can open a table.
async function allowed(request: Request, env: Env): Promise<boolean> {
  if (!env.TABLE_KEY || env.TABLE_KEY.length < 24) return false;
  const text = new TextEncoder();
  const [given, wanted] = await Promise.all([request.headers.get("Authorization") ?? "", "Bearer " + env.TABLE_KEY]
    .map(value => crypto.subtle.digest("SHA-256", text.encode(value))));
  return crypto.subtle.timingSafeEqual(given, wanted);
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);
    const match = /^\/v1\/(create|join)\/([a-f0-9]{32})$/.exec(url.pathname);
    if (!match || url.search || request.method !== "GET" ||
        request.headers.get("Upgrade")?.toLowerCase() !== "websocket" ||
        request.headers.get("Sec-WebSocket-Protocol") !== PROTOCOL) return missing();
    if (match[1] === "create" && !await allowed(request, env)) return missing();
    // Only the operation is needed inside the object.
    return env.ROOMS.getByName(match[2]).fetch("http://room/" + match[1], {
      headers: { Upgrade: "websocket" }
    });
  }
} satisfies ExportedHandler<Env>;

function packet(op: number, sender: number, target?: number): Uint8Array<ArrayBuffer> {
  const frame = new Uint8Array(target === undefined ? 8 : 12);
  frame.set([0x54, 0x39, 1, op]);
  const view = new DataView(frame.buffer);
  view.setUint32(4, sender);
  if (target !== undefined) view.setUint32(8, target);
  return frame;
}

export class Table extends DurableObject<Env> {
  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    ctx.setWebSocketAutoResponse(new WebSocketRequestResponsePair("T9/1 ping", "T9/1 pong"));
  }

  async fetch(request: Request): Promise<Response> {
    const now = Date.now();
    let room = await this.ctx.storage.get<Room>("room");
    if (room && this.expired(room, now)) {
      await this.endRoom();
      room = undefined;
    }
    const create = new URL(request.url).pathname === "/create";
    if (create === Boolean(room)) return missing();
    const peers = this.peers();
    if (peers.length >= 6) return new Response(null, { status: 409 });

    room ??= { born: now, last: now, next: 0x80000000 };
    const id = room.next++;
    await this.ctx.storage.put("room", room);
    const { 0: client, 1: server } = new WebSocketPair();
    this.ctx.acceptWebSocket(server);
    server.serializeAttachment({ id, opened: now, last: 0, window: now, count: 0 } satisfies Peer);
    await this.schedule(room, now);
    for (const [, peer] of peers) server.send(packet(JOINED, peer.id));
    server.send(packet(SELF, id));
    for (const [socket] of peers) this.deliver(socket, packet(JOINED, id));
    return new Response(null, { status: 101, webSocket: client,
      headers: { "Sec-WebSocket-Protocol": PROTOCOL } });
  }

  async webSocketMessage(socket: WebSocket, message: string | ArrayBuffer): Promise<void> {
    const peer = socket.deserializeAttachment() as Peer | null;
    if (!peer) return;
    if (!(message instanceof ArrayBuffer) || message.byteLength <= 8 ||
        message.byteLength > MAX_FRAME - 4) {
      await this.depart(socket, 1008);
      return;
    }
    const data = new DataView(message);
    if (data.getUint32(0) !== 0x54390101) {
      await this.depart(socket, 1008);
      return;
    }
    const now = Date.now();
    if (now - peer.window >= 1000) {
      peer.window = now;
      peer.count = 0;
    }
    if (++peer.count > MAX_RATE) {
      await this.depart(socket, 1008);
      return;
    }
    const room = await this.ctx.storage.get<Room>("room");
    if (!room || this.expired(room, now)) {
      await this.endRoom();
      return;
    }
    peer.last = now;
    socket.serializeAttachment(peer);
    const target = data.getUint32(4);
    const forward = new Uint8Array(message.byteLength + 4);
    forward.set(packet(DATA, peer.id, target));
    forward.set(new Uint8Array(message, 8), 12);
    for (const [recipient, remote] of this.peers()) {
      if (recipient !== socket && (target === 0 || target === remote.id)) {
        this.deliver(recipient, forward);
      }
    }
  }

  async webSocketClose(socket: WebSocket): Promise<void> {
    await this.depart(socket);
  }

  async webSocketError(socket: WebSocket): Promise<void> {
    await this.depart(socket, 1011);
  }

  async alarm(): Promise<void> {
    const now = Date.now();
    const room = await this.ctx.storage.get<Room>("room");
    if (!room || this.expired(room, now)) {
      await this.endRoom();
      return;
    }
    for (const [socket, peer] of this.peers()) {
      if (now >= this.deadline(socket, peer)) await this.depart(socket, 1001);
    }
    await this.schedule(room, now);
  }

  private peers(): [WebSocket, Peer][] {
    const peers: [WebSocket, Peer][] = [];
    for (const socket of this.ctx.getWebSockets()) {
      const peer = socket.deserializeAttachment() as Peer | null;
      if (peer) peers.push([socket, peer]);
    }
    return peers;
  }

  private idleAt(room: Room): number {
    return Math.max(room.last, ...this.peers().map(([, peer]) => peer.last)) + IDLE;
  }

  private expired(room: Room, now: number): boolean {
    return now >= Math.min(room.born + LIFETIME, this.idleAt(room));
  }

  private deadline(socket: WebSocket, peer: Peer): number {
    return Math.max(peer.opened, peer.last, this.ctx.getWebSocketAutoResponseTimestamp(socket)?.getTime() ?? 0) + DEAD;
  }

  private async schedule(room: Room, now: number): Promise<void> {
    const next = Math.max(now + 1, Math.min(room.born + LIFETIME, this.idleAt(room),
      ...this.peers().map(([socket, peer]) => this.deadline(socket, peer))));
    const pending = await this.ctx.storage.getAlarm();
    if (pending === null || next < pending) await this.ctx.storage.setAlarm(next);
  }

  private async depart(socket: WebSocket, code?: number): Promise<void> {
    const peer = socket.deserializeAttachment() as Peer | null;
    if (!peer) return;
    socket.serializeAttachment(null);
    if (code !== undefined) socket.close(code);
    for (const [recipient] of this.peers()) this.deliver(recipient, packet(LEFT, peer.id));
    const room = await this.ctx.storage.get<Room>("room");
    if (room && peer.last > room.last) {
      await this.ctx.storage.put("room", { ...room, last: peer.last });
    }
  }

  private async endRoom(): Promise<void> {
    for (const [socket] of this.peers()) {
      socket.serializeAttachment(null);
      socket.close(4000);
    }
    await this.ctx.storage.delete("room");
    await this.ctx.storage.deleteAlarm();
  }

  private deliver(socket: WebSocket, frame: Uint8Array<ArrayBuffer>): boolean {
    try {
      socket.send(frame);
      return true;
    } catch {
      return false; // The close/error event removes the attachment and announces departure.
    }
  }
}
