import { createHash } from 'node:crypto';
import { get, put } from '@vercel/blob';
import { getCache, metric } from '@vercel/functions';

const ROOM_RE = /^[A-Za-z0-9_-]{12,64}$/;
const UUID_RE = /^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$/;
const MIN_TS = Date.UTC(2000, 0, 1);
const MAX_BODY_BYTES = 4096;
const CACHE_TTL_SECONDS = 86400;
const BLOB_WRITE_INTERVAL_MS = 180_000;

function json(data, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      'content-type': 'application/json; charset=utf-8',
      'cache-control': 'no-store',
    },
  });
}

function getRoomHash(request) {
  const raw = (request.headers.get('x-room-code') || '').trim();
  if (!ROOM_RE.test(raw)) return null;
  return createHash('sha256').update(raw).digest('hex');
}

function isValidUSD(value) {
  return value === null || (typeof value === 'number' && Number.isFinite(value) && value >= 0 && value < 1e12);
}

function validateTotals(input) {
  if (!input || typeof input !== 'object' || Array.isArray(input)) return null;
  const { todayUSD = null, sinceResetUSD = null, fiveHourUSD = null, totalUSD = null, updatedAt } = input;
  if (!isValidUSD(todayUSD) || !isValidUSD(sinceResetUSD) || !isValidUSD(fiveHourUSD) || !isValidUSD(totalUSD)) {
    return null;
  }
  if (typeof updatedAt !== 'string') return null;
  const ts = Date.parse(updatedAt);
  if (!Number.isFinite(ts) || ts < MIN_TS || ts > Date.now() + 300_000) return null;
  return {
    todayUSD,
    sinceResetUSD,
    fiveHourUSD,
    totalUSD,
    updatedAt: new Date(ts).toISOString(),
  };
}

function sameAmounts(a, b) {
  if (!a || !b) return false;
  return (
    a.todayUSD === b.todayUSD &&
    a.sinceResetUSD === b.sinceResetUSD &&
    a.fiveHourUSD === b.fiveHourUSD &&
    a.totalUSD === b.totalUSD
  );
}

async function loadRoom(roomHash) {
  const cache = getCache();
  const cacheKey = `room:${roomHash}`;
  try {
    const cached = await cache.get(cacheKey);
    if (cached && typeof cached === 'object' && cached.members && typeof cached.members === 'object') {
      return cached;
    }
  } catch {
    // Fall through to Blob.
  }

  try {
    const blob = await get(`rooms/${roomHash}.json`, { access: 'private', useCache: false });
    if (blob && blob.statusCode === 200) {
      const text = await new Response(blob.stream).text();
      const parsed = JSON.parse(text);
      if (parsed && typeof parsed === 'object' && parsed.members && typeof parsed.members === 'object') {
        const room = { members: parsed.members, lastBlobWrite: Date.now() };
        try {
          await cache.set(cacheKey, room, { ttl: CACHE_TTL_SECONDS });
        } catch {
          // Ignore cache write errors.
        }
        return room;
      }
    }
  } catch {
    // Treat missing/unreadable blob as an empty room.
  }

  return { members: {}, lastBlobWrite: 0 };
}

async function saveRoom(roomHash, room, shouldPersistBlob) {
  const cache = getCache();
  const cacheKey = `room:${roomHash}`;
  try {
    await cache.set(cacheKey, room, { ttl: CACHE_TTL_SECONDS });
  } catch {
    // Ignore cache write errors.
  }
  if (shouldPersistBlob) {
    try {
      await put(`rooms/${roomHash}.json`, JSON.stringify({ members: room.members }), {
        access: 'private',
        allowOverwrite: true,
        addRandomSuffix: false,
        contentType: 'application/json',
      });
    } catch {
      // Keep serving from Runtime Cache if Blob write fails or hits quota.
    }
  }
}

export async function GET() {
  return json({ ok: true, service: 'antigravity-ledger-sync' });
}

export async function POST(request) {
  const startedAt = performance.now();
  const roomHash = getRoomHash(request);
  if (!roomHash) {
    metric('ledger_sync.requests', 1, { method: 'POST', outcome: 'invalid_room' });
    return json({ error: 'invalid_room' }, 400);
  }

  let rawBody;
  try {
    rawBody = await request.text();
  } catch {
    metric('ledger_sync.requests', 1, { method: 'POST', outcome: 'bad_body' });
    return json({ error: 'invalid_body' }, 400);
  }
  if (Buffer.byteLength(rawBody, 'utf8') > MAX_BODY_BYTES) {
    metric('ledger_sync.requests', 1, { method: 'POST', outcome: 'too_large' });
    return json({ error: 'payload_too_large' }, 413);
  }

  let payload;
  try {
    payload = JSON.parse(rawBody);
  } catch {
    metric('ledger_sync.requests', 1, { method: 'POST', outcome: 'bad_json' });
    return json({ error: 'invalid_json' }, 400);
  }

  const member = typeof payload?.member === 'string' ? payload.member.trim() : '';
  if (!UUID_RE.test(member)) {
    metric('ledger_sync.requests', 1, { method: 'POST', outcome: 'invalid_member' });
    return json({ error: 'invalid_member' }, 400);
  }

  let totals = null;
  if (payload?.totals !== null && payload?.totals !== undefined) {
    totals = validateTotals(payload.totals);
    if (!totals) {
      metric('ledger_sync.requests', 1, { method: 'POST', outcome: 'invalid_totals' });
      return json({ error: 'invalid_totals' }, 400);
    }
  }

  const room = await loadRoom(roomHash);
  if (!room.members || typeof room.members !== 'object') room.members = {};

  if (totals !== null) {
    const existingKeys = Object.keys(room.members);
    if (!room.members[member] && existingKeys.length >= 2) {
      metric('ledger_sync.requests', 1, { method: 'POST', outcome: 'crowded' });
      return json({ error: 'crowded' }, 409);
    }
    const previous = room.members[member];
    const amountsChanged = !sameAmounts(previous, totals);
    room.members[member] = totals;
    const now = Date.now();
    const shouldPersistBlob =
      !room.lastBlobWrite ||
      Boolean(payload?.force) ||
      (amountsChanged && now - room.lastBlobWrite >= BLOB_WRITE_INTERVAL_MS);
    if (shouldPersistBlob) room.lastBlobWrite = now;
    await saveRoom(roomHash, room, shouldPersistBlob);
  }

  let partner = null;
  for (const [id, value] of Object.entries(room.members)) {
    if (id !== member) {
      partner = value;
      break;
    }
  }

  metric('ledger_sync.requests', 1, { method: 'POST', outcome: 'success' });
  metric('ledger_sync.duration_ms', performance.now() - startedAt, { method: 'POST' });
  return json({ ok: true, partner, written: totals ? totals.updatedAt : null });
}

export async function DELETE(request) {
  const startedAt = performance.now();
  const roomHash = getRoomHash(request);
  if (!roomHash) {
    metric('ledger_sync.requests', 1, { method: 'DELETE', outcome: 'invalid_room' });
    return json({ error: 'invalid_room' }, 400);
  }
  const url = new URL(request.url);
  const member = (url.searchParams.get('member') || '').trim();
  if (!UUID_RE.test(member)) {
    metric('ledger_sync.requests', 1, { method: 'DELETE', outcome: 'invalid_member' });
    return json({ error: 'invalid_member' }, 400);
  }

  const room = await loadRoom(roomHash);
  if (room.members && room.members[member]) {
    delete room.members[member];
    room.lastBlobWrite = Date.now();
    await saveRoom(roomHash, room, true);
  }

  metric('ledger_sync.requests', 1, { method: 'DELETE', outcome: 'success' });
  metric('ledger_sync.duration_ms', performance.now() - startedAt, { method: 'DELETE' });
  return json({ ok: true });
}
