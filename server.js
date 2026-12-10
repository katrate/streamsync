const express = require('express');
const crypto = require('crypto');
const fs = require('fs');
const http = require('http');
const path = require('path');
const { execFile } = require('child_process');
const { WebSocketServer, WebSocket } = require('ws');
const { Readable } = require('stream');

const PORT = process.env.PORT || 3000;
const MEMBER_GRACE_MS = 15 * 60 * 1000; // Keep member slot for 15 mins if phone sleeps/disconnects
const ROOM_EMPTY_GRACE_MS = 30 * 60 * 1000; // Keep empty room alive for 30 mins
const STREAM_CACHE_TTL_MS = 3 * 60 * 60 * 1000; // 3 hours
const MAX_ROOMS = 200;
const MAX_MEMBERS_PER_ROOM = 50;
const MAX_QUEUE_LENGTH = 50;

const app = express();
app.disable('x-powered-by');
app.set('trust proxy', 1);
app.use(express.json({ limit: '16kb' }));
app.use((req, res, next) => {
  res.setHeader('X-Content-Type-Options', 'nosniff');
  res.setHeader('X-Frame-Options', 'DENY');
  res.setHeader('Referrer-Policy', 'no-referrer');
  if (req.path.startsWith('/api/')) {
    res.setHeader('Access-Control-Allow-Origin', '*');
    res.setHeader('Access-Control-Allow-Methods', 'GET, OPTIONS');
    res.setHeader('Access-Control-Allow-Headers', 'Range, Content-Type');
  }
  if (req.method === 'OPTIONS') return res.status(204).end();
  next();
});

// In-memory sliding-window rate limiter
const rateBuckets = new Map();
function checkRateLimit(key, maxRequests, windowMs) {
  const now = Date.now();
  let bucket = rateBuckets.get(key);
  if (!bucket || bucket.resetAt <= now) {
    bucket = { count: 1, resetAt: now + windowMs };
    rateBuckets.set(key, bucket);
    return true;
  }
  if (bucket.count >= maxRequests) return false;
  bucket.count += 1;
  return true;
}
setInterval(() => {
  const now = Date.now();
  for (const [k, b] of rateBuckets.entries()) {
    if (b.resetAt <= now) rateBuckets.delete(k);
  }
}, 60 * 1000);

function getClientIp(req) {
  const fwd = req.headers['x-forwarded-for'];
  if (typeof fwd === 'string' && fwd.length > 0) {
    return fwd.split(',')[0].trim();
  }
  return req.socket?.remoteAddress || 'unknown';
}

function toPublicId(clientId) {
  return crypto.createHash('sha256').update(String(clientId)).digest('hex').slice(0, 12);
}

function isValidClientId(id) {
  return typeof id === 'string' && /^[a-zA-Z0-9_-]{8,64}$/.test(id);
}

function sanitizeTrack(raw) {
  if (!raw || typeof raw !== 'object') return null;
  const id = String(raw.id || '').trim();
  if (!/^[a-zA-Z0-9_-]{6,20}$/.test(id)) return null;

  const title = String(raw.title || 'Untitled Track').replace(/[\x00-\x1F\x7F]/g, '').trim().slice(0, 160) || 'Untitled Track';
  const author = String(raw.author || 'YouTube').replace(/[\x00-\x1F\x7F]/g, '').trim().slice(0, 80) || 'YouTube';
  const rawDur = Number(raw.durationSec ?? raw.duration ?? 0);
  const duration = Number.isFinite(rawDur) && rawDur >= 0 && rawDur <= 86400 ? Math.floor(rawDur) : 0;

  let thumbnail = `https://i.ytimg.com/vi/${id}/hqdefault.jpg`;
  const rawThumb = String(raw.thumbnailUrl ?? raw.thumbnail ?? '').trim();
  if (rawThumb) {
    try {
      const parsed = new URL(rawThumb);
      if (
        parsed.protocol === 'https:' &&
        (parsed.hostname.endsWith('.ytimg.com') ||
          parsed.hostname === 'i.ytimg.com' ||
          parsed.hostname.endsWith('.googleusercontent.com'))
      ) {
        thumbnail = rawThumb.slice(0, 300);
      }
    } catch {}
  }

  return {
    id,
    title,
    author,
    duration,
    durationSec: duration,
    durationText: formatDuration(duration),
    thumbnail,
    thumbnailUrl: thumbnail,
  };
}
// The website frontend is gone: everything the browser gets is the landing
// page that opens the installed app (or downloads the latest release).
const staticDir = path.join(__dirname, 'public');
app.use(
  express.static(staticDir, {
    etag: false,
    setHeaders: (res) => {
      res.setHeader('Cache-Control', 'no-store');
    },
  })
);

// Detect yt-dlp binary or python -m yt_dlp
let ytDlpCmd = null;
function detectYtDlp() {
  return new Promise((resolve) => {
    execFile('yt-dlp', ['--version'], { timeout: 5000 }, (err) => {
      if (!err) {
        ytDlpCmd = { bin: 'yt-dlp', prefix: [] };
        return resolve(ytDlpCmd);
      }
      execFile('python', ['-m', 'yt_dlp', '--version'], { timeout: 5000 }, (err2) => {
        if (!err2) {
          ytDlpCmd = { bin: 'python', prefix: ['-m', 'yt_dlp'] };
          return resolve(ytDlpCmd);
        }
        execFile('python3', ['-m', 'yt_dlp', '--version'], { timeout: 5000 }, (err3) => {
          if (!err3) {
            ytDlpCmd = { bin: 'python3', prefix: ['-m', 'yt_dlp'] };
            return resolve(ytDlpCmd);
          }
          resolve(null);
        });
      });
    });
  });
}

function runYtDlp(args, timeout = 25000) {
  return new Promise((resolve, reject) => {
    if (!ytDlpCmd) {
      return reject(new Error('yt-dlp is not installed or not found on this server.'));
    }
    execFile(
      ytDlpCmd.bin,
      [...ytDlpCmd.prefix, ...args],
      { timeout, maxBuffer: 10 * 1024 * 1024 },
      (err, stdout, stderr) => {
        if (err) {
          return reject(new Error(stderr?.trim() || err.message));
        }
        resolve(stdout);
      }
    );
  });
}

function formatDuration(seconds) {
  if (!seconds || isNaN(seconds)) return '0:00';
  const s = Math.floor(seconds);
  const hrs = Math.floor(s / 3600);
  const mins = Math.floor((s % 3600) / 60);
  const secs = s % 60;
  if (hrs > 0) {
    return `${hrs}:${String(mins).padStart(2, '0')}:${String(secs).padStart(2, '0')}`;
  }
  return `${mins}:${String(secs).padStart(2, '0')}`;
}

// Stream URL cache: videoId -> { url, mimeType, headers, expiresAt }
const streamCache = new Map();

const COOKIES_PATH = process.env.YOUTUBE_COOKIES ? '/tmp/yt_cookies.txt' : null;
if (COOKIES_PATH) {
  try {
    fs.writeFileSync(COOKIES_PATH, process.env.YOUTUBE_COOKIES, 'utf8');
  } catch (e) {
    console.warn('Could not write YOUTUBE_COOKIES:', e.message);
  }
}

const PIPED_INSTANCES = [
  'https://pipedapi.kavin.rocks',
  'https://pipedapi.adminforge.de',
  'https://api.piped.private.coffee',
  'https://pipedapi.leptons.xyz',
];

async function resolveViaPiped(videoId) {
  for (const base of PIPED_INSTANCES) {
    try {
      const res = await fetch(`${base}/streams/${videoId}`, {
        signal: AbortSignal.timeout(6000),
      });
      if (!res.ok) continue;
      const data = await res.json();
      const audioStreams = Array.isArray(data.audioStreams) ? data.audioStreams : [];
      if (audioStreams.length === 0) continue;
      const m4a = audioStreams.find((s) => String(s.mimeType || '').includes('mp4')) || audioStreams[0];
      if (!m4a?.url) continue;
      return {
        url: m4a.url,
        mimeType: m4a.mimeType || 'audio/mp4',
        headers: {},
        expiresAt: Date.now() + STREAM_CACHE_TTL_MS,
      };
    } catch {}
  }
  return null;
}

async function resolveAudioStream(videoId) {
  const cached = streamCache.get(videoId);
  if (cached && cached.expiresAt > Date.now()) {
    return cached;
  }

  const targetUrl = `https://www.youtube.com/watch?v=${videoId}`;
  const cookieArgs = COOKIES_PATH ? ['--cookies', COOKIES_PATH] : [];
  let stdout = '';
  try {
    stdout = await runYtDlp(
      [
        '-f',
        'bestaudio[ext=m4a]/bestaudio[ext=webm]/bestaudio/best',
        '-g',
        '--no-warnings',
        '--no-playlist',
        '--force-ipv4',
        '--extractor-args',
        'youtube:player_client=android_vr',
        ...cookieArgs,
        targetUrl,
      ],
      20000
    );
  } catch {
    try {
      stdout = await runYtDlp(
        [
          '-f',
          'bestaudio[ext=m4a]/bestaudio[ext=webm]/bestaudio/best',
          '-g',
          '--no-warnings',
          '--no-playlist',
          '--force-ipv4',
          '--js-runtimes',
          'node',
          '--extractor-args',
          'youtube:player_client=tv,ios,web',
          ...cookieArgs,
          targetUrl,
        ],
        25000
      );
    } catch (ytErr) {
      const piped = await resolveViaPiped(videoId);
      if (piped) {
        streamCache.set(videoId, piped);
        return piped;
      }
      throw ytErr;
    }
  }

  const resolvedUrl = stdout
    .split(/\r?\n/)
    .map((line) => line.trim())
    .find((line) => line.startsWith('http'));

  if (!resolvedUrl) {
    const piped = await resolveViaPiped(videoId);
    if (piped) {
      streamCache.set(videoId, piped);
      return piped;
    }
    throw new Error('Could not resolve playable audio stream.');
  }

  const entry = {
    url: resolvedUrl,
    mimeType: resolvedUrl.includes('mime=audio%2Fwebm') ? 'audio/webm' : 'audio/mp4',
    headers: {},
    expiresAt: Date.now() + STREAM_CACHE_TTL_MS,
  };
  streamCache.set(videoId, entry);
  return entry;
}

// --- HTTP API ---

app.get('/api/health', (_req, res) => {
  res.json({ ok: true, ytDlpReady: Boolean(ytDlpCmd), serverTime: Date.now() });
});

const NON_MUSIC_RE = /\b(shorts?|podcast|interview|reaction|reacts|tutorial|unboxing|gameplay|walkthrough|trailer|full\s*movie|highlights|vlog|episode|review|audiobook)\b/i;

async function searchTracks(q) {
  const raw = await runYtDlp([
    `ytsearch16:${q}`,
    '--dump-single-json',
    '--flat-playlist',
    '--no-warnings',
    '--skip-download',
  ]);

  const data = JSON.parse(raw);
  const entries = Array.isArray(data.entries) ? data.entries : [];
  const allowNonMusic = NON_MUSIC_RE.test(q);

  return entries
    .filter((item) => {
      if (!item || !item.id) return false;
      const duration = Number(item.duration) || 0;
      if (duration < 30 || duration > 900) return false;
      const title = String(item.title || '');
      const author = String(item.channel || item.uploader || '');
      if (!allowNonMusic && (NON_MUSIC_RE.test(title) || NON_MUSIC_RE.test(author))) {
        return false;
      }
      return true;
    })
    .map((item) => {
      const thumb =
        (Array.isArray(item.thumbnails) && item.thumbnails.length > 0
          ? item.thumbnails[item.thumbnails.length - 1].url
          : null) || `https://i.ytimg.com/vi/${item.id}/hqdefault.jpg`;

      const duration = Number(item.duration) || 0;
      const title = item.title || 'Untitled Track';
      const author = item.channel || item.uploader || 'YouTube';
      let score = 0;
      if (/-\s*Topic$/i.test(author) || /VEVO/i.test(author)) score += 3;
      if (/\b(official\s*(audio|music\s*video|lyric)|lyrics?)\b/i.test(title)) score += 2;
      if (duration >= 90 && duration <= 420) score += 1;

      return {
        id: item.id,
        title,
        author,
        duration,
        durationText: formatDuration(duration),
        thumbnail: thumb,
        _score: score,
      };
    })
    .sort((a, b) => b._score - a._score)
    .slice(0, 10)
    .map(({ _score, ...rest }) => rest);
}

/// Asks YouTube's autocomplete for a spelling correction, mirroring the app's
/// `_suggestedQuery`. Used to retry a search that came back empty.
async function suggestCorrectedQuery(q) {
  try {
    const url =
      'https://suggestqueries.google.com/complete/search' +
      `?client=firefox&ds=yt&hl=en&q=${encodeURIComponent(q)}`;
    const res = await fetch(url, { signal: AbortSignal.timeout(4000) });
    if (!res.ok) return null;
    const data = await res.json();
    const suggestions = Array.isArray(data) && Array.isArray(data[1]) ? data[1] : [];
    const typed = q.trim().toLowerCase();
    for (const entry of suggestions) {
      const value = typeof entry === 'string' ? entry.trim() : '';
      if (value && value.toLowerCase() !== typed) return value;
    }
  } catch (_) {}
  return null;
}

app.get('/api/search', async (req, res) => {
  const ip = getClientIp(req);
  if (!checkRateLimit(`search:${ip}`, 20, 60 * 1000)) {
    return res.status(429).json({ error: 'Too many searches. Please wait a moment.' });
  }
  const q = String(req.query.q || '').replace(/[\x00-\x1F\x7F]/g, '').trim().slice(0, 120);
  if (!q) {
    return res.status(400).json({ error: 'Search query is required.' });
  }

  try {
    let results = await searchTracks(q);
    if (results.length === 0) {
      // Likely a misspelling: retry once with YouTube's suggested spelling.
      const corrected = await suggestCorrectedQuery(q);
      if (corrected) {
        try {
          results = await searchTracks(corrected);
        } catch (_) {}
      }
    }
    res.json({ results });
  } catch (err) {
    console.error('Search error:', err.message);
    res.status(500).json({ error: 'Failed to search music. Please try again.' });
  }
});

app.get('/api/stream/:videoId', async (req, res) => {
  const ip = getClientIp(req);
  if (!checkRateLimit(`stream:${ip}`, 60, 60 * 1000)) {
    return res.status(429).json({ error: 'Too many stream requests.' });
  }
  const { videoId } = req.params;
  if (!/^[a-zA-Z0-9_-]{6,20}$/.test(videoId)) {
    return res.status(400).json({ error: 'Invalid video ID.' });
  }

  try {
    let streamInfo = await resolveAudioStream(videoId);

    const fetchHeaders = {
      'User-Agent':
        streamInfo.headers['User-Agent'] ||
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
    };
    if (req.headers.range && /^bytes=\d+-\d*$/.test(req.headers.range)) {
      fetchHeaders.Range = req.headers.range;
    }

    let upstream = await fetch(streamInfo.url, { headers: fetchHeaders });

    // Retry once with fresh URL if cached URL expired early (403/410)
    if (upstream.status === 403 || upstream.status === 410) {
      streamCache.delete(videoId);
      streamInfo = await resolveAudioStream(videoId);
      upstream = await fetch(streamInfo.url, { headers: fetchHeaders });
    }

    if (!upstream.ok && upstream.status !== 206) {
      return res.status(upstream.status).end();
    }

    res.status(upstream.status);
    res.setHeader('Content-Type', upstream.headers.get('content-type') || streamInfo.mimeType);
    res.setHeader('Accept-Ranges', upstream.headers.get('accept-ranges') || 'bytes');
    res.setHeader('Cache-Control', 'no-store');

    const contentLength = upstream.headers.get('content-length');
    if (contentLength) res.setHeader('Content-Length', contentLength);

    const contentRange = upstream.headers.get('content-range');
    if (contentRange) res.setHeader('Content-Range', contentRange);

    if (!upstream.body) {
      return res.end();
    }

    const nodeStream = Readable.fromWeb(upstream.body);
    nodeStream.on('error', (err) => {
      if (!res.headersSent) res.status(500);
      res.end();
      console.error('Stream pipe error:', err.message);
    });
    req.on('close', () => {
      nodeStream.destroy();
    });
    nodeStream.pipe(res);
  } catch (err) {
    console.error('Stream error:', err.message);
    if (!res.headersSent) {
      const safeDetail = String(err.message || '').split('\n')[0].slice(0, 180);
      res.status(500).json({ error: 'Could not stream audio.', detail: safeDetail });
    }
  }
});

// --- Room audio relay -------------------------------------------------------
// Render's datacenter IP is bot-flagged, so this server cannot resolve YouTube
// itself. The room's host device uploads the current track's bytes over its
// WebSocket instead, and this serves them back to every client with Range
// support: a joiner plays straight out of the room rather than resolving
// YouTube on their own device.

const MAX_ROOM_AUDIO_BYTES = 32 * 1024 * 1024;
const ROOM_AUDIO_CHUNK_LIMIT = 24 * 1024; // WebSocket maxPayload is 32KB

function dropRoomAudio(room) {
  room.audio = null;
}

function feedRoomAudio(ws, data) {
  const room = rooms.get(ws.roomCode);
  const audio = room && room.audio;
  if (!audio || audio.complete || audio.skipped) return;
  if (ws.clientId !== room.hostClientId) return;
  const buf = Buffer.from(data);
  // Every frame is tagged "<videoId>\n" so a late frame from the previous
  // track can never be written into this track's buffer.
  const nl = buf.indexOf(0x0a);
  if (nl <= 0) return;
  if (buf.subarray(0, nl).toString('utf8') !== audio.videoId) return;
  const chunk = buf.subarray(nl + 1);
  if (chunk.length === 0) return;
  audio.chunks.push(chunk);
  audio.received += chunk.length;
  if (audio.received >= audio.byteLength) {
    audio.received = audio.byteLength;
    audio.complete = true;
    broadcastRoom(room);
  }
}

function sliceRoomAudio(audio, start, endInclusive) {
  const parts = [];
  let offset = 0;
  for (const chunk of audio.chunks) {
    const chunkStart = offset;
    const chunkEnd = offset + chunk.length - 1;
    offset = chunkEnd + 1;
    if (chunkEnd < start) continue;
    if (chunkStart > endInclusive) break;
    const from = Math.max(0, start - chunkStart);
    const to = Math.min(chunk.length - 1, endInclusive - chunkStart);
    parts.push(chunk.subarray(from, to + 1));
  }
  return Buffer.concat(parts);
}

app.get('/api/room-audio/:code', (req, res) => {
  // Generous on purpose: players issue a request per seek, but a runaway
  // client must not be able to stream the buffer out in a tight loop.
  if (!checkRateLimit(`roomaudio:${getClientIp(req)}`, 240, 60 * 1000)) {
    return res.status(429).json({ error: 'Too many room audio requests.' });
  }
  const code = String(req.params.code || '').toUpperCase();
  const room = rooms.get(code);
  const audio = room && room.audio;
  if (!audio || !audio.complete || !room.currentTrack || audio.videoId !== room.currentTrack.id) {
    return res.status(404).json({ error: 'Room audio is not ready yet.' });
  }

  const total = audio.byteLength;
  res.setHeader('Content-Type', audio.mimeType);
  res.setHeader('Accept-Ranges', 'bytes');
  res.setHeader('Cache-Control', 'no-store');

  let start = 0;
  let end = total - 1;
  const range = req.headers.range;
  if (range && /^bytes=\d*-\d*$/.test(range)) {
    const [, rawStart, rawEnd] = range.match(/^bytes=(\d*)-(\d*)$/);
    if (rawStart) start = Number(rawStart);
    if (rawEnd) end = Number(rawEnd);
    if (start >= total || start > end) {
      res.status(416);
      res.setHeader('Content-Range', `bytes */${total}`);
      return res.end();
    }
    end = Math.min(end, total - 1);
    res.status(206);
    res.setHeader('Content-Range', `bytes ${start}-${end}/${total}`);
  } else {
    res.status(200);
  }

  const length = end - start + 1;
  res.setHeader('Content-Length', length);
  if (req.method === 'HEAD') return res.end();
  res.end(sliceRoomAudio(audio, start, end));
});

// --- Room & WebSocket Sync ---

const rooms = new Map();

function generateRoomCode() {
  const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  let code = '';
  for (let i = 0; i < 6; i++) {
    code += chars[crypto.randomInt(chars.length)];
  }
  return rooms.has(code) ? generateRoomCode() : code;
}

function getLivePosition(room) {
  if (!room.currentTrack) return 0;
  if (!room.isPlaying) return room.position;
  const elapsed = (Date.now() - room.updatedAt) / 1000;
  const pos = room.position + elapsed;
  if (room.currentTrack.duration > 0) {
    return Math.min(pos, room.currentTrack.duration);
  }
  return pos;
}

function clearAutoAdvance(room) {
  if (room.autoAdvanceTimer) {
    clearTimeout(room.autoAdvanceTimer);
    room.autoAdvanceTimer = null;
  }
}

function scheduleAutoAdvance(room) {
  clearAutoAdvance(room);
  if (!room.isPlaying || !room.currentTrack || !room.currentTrack.duration) return;

  const remainingSec = Math.max(0, room.currentTrack.duration - getLivePosition(room));
  const delayMs = Math.ceil((remainingSec + 1.5) * 1000);

  room.autoAdvanceTimer = setTimeout(() => {
    advanceRoomTrack(room, 'Auto-advance');
  }, delayMs);
}

function hashPin(pin) {
  return crypto.createHash('sha256').update(String(pin)).digest('hex');
}

async function fetchAutoplayTrack(currentTrack) {
  if (!currentTrack || !ytDlpCmd) return null;
  const query = `${currentTrack.author || ''} ${currentTrack.title || ''}`.trim().slice(0, 80);
  if (!query) return null;
  try {
    const raw = await runYtDlp([
      `ytsearch5:${query}`,
      '--dump-single-json',
      '--flat-playlist',
      '--no-warnings',
      '--skip-download',
    ]);
    const data = JSON.parse(raw);
    const entries = Array.isArray(data.entries) ? data.entries : [];
    const candidate = entries.find((item) => item && item.id && item.id !== currentTrack.id);
    if (!candidate) return null;
    return sanitizeTrack({
      id: candidate.id,
      title: candidate.title,
      author: candidate.channel || candidate.uploader,
      duration: candidate.duration,
      thumbnail: `https://i.ytimg.com/vi/${candidate.id}/hqdefault.jpg`,
    });
  } catch {
    return null;
  }
}

function clearPrepareBarrier(room) {
  if (room.prepareTimer) {
    clearTimeout(room.prepareTimer);
    room.prepareTimer = null;
  }
  room.preparingTrackId = null;
  room.readyClients = null;
}

function commitTrackStart(room) {
  if (!room.currentTrack) return;
  clearPrepareBarrier(room);
  room.position = 0;
  room.isPlaying = true;
  room.updatedAt = Date.now() + 200;
  scheduleAutoAdvance(room);
  broadcastRoom(room);
}

function checkSyncBarrier(room) {
  if (!room.preparingTrackId || !room.readyClients) return;
  const connected = Array.from(room.members.values()).filter((m) => m.connected);
  if (connected.length === 0) {
    clearPrepareBarrier(room);
    return;
  }
  const allReady = connected.every((m) => room.readyClients.has(m.clientId));
  if (allReady) {
    commitTrackStart(room);
  }
}

function startTrackWithSyncBarrier(room, track, notice) {
  clearAutoAdvance(room);
  clearPrepareBarrier(room);
  dropRoomAudio(room);
  room.currentTrack = track;
  room.position = 0;
  room.updatedAt = Date.now();

  const connectedCount = Array.from(room.members.values()).filter((m) => m.connected).length;
  if (connectedCount <= 1) {
    room.isPlaying = true;
    scheduleAutoAdvance(room);
    broadcastRoom(room, notice);
  } else {
    room.isPlaying = false;
    room.preparingTrackId = track.id;
    room.readyClients = new Set();
    room.prepareTimer = setTimeout(() => {
      if (room.preparingTrackId === track.id) {
        commitTrackStart(room);
      }
    }, 6000);
    broadcastRoom(room, notice);
  }
  resolveAudioStream(track.id).catch(() => {});
}

async function advanceRoomTrack(room, actorName = 'System') {
  clearAutoAdvance(room);
  clearPrepareBarrier(room);
  const finished = room.currentTrack;

  if (room.loopMode === 'track' && finished) {
    room.position = 0;
    room.isPlaying = true;
    room.updatedAt = Date.now();
    scheduleAutoAdvance(room);
    broadcastRoom(room, 'Looping current track');
    return;
  }

  if (room.loopMode === 'queue' && finished) {
    room.queue.push(finished);
  }

  if (room.queue.length > 0) {
    const next = room.queue.shift();
    startTrackWithSyncBarrier(room, next, `${actorName} started next track`);
    return;
  }

  if (room.autoplay && finished) {
    const next = await fetchAutoplayTrack(finished);
    if (next && rooms.has(room.code)) {
      startTrackWithSyncBarrier(room, next, `Autoplay: "${next.title}"`);
      return;
    }
  }

  room.isPlaying = false;
  room.position = finished?.duration || 0;
  room.updatedAt = Date.now();
  broadcastRoom(room, 'Queue finished');
}

function serializeRoom(room) {
  const members = Array.from(room.members.values()).map((m) => ({
    clientId: toPublicId(m.clientId),
    name: m.name,
    connected: m.connected,
    isHost: m.clientId === room.hostClientId,
  }));

  return {
    code: room.code,
    hostClientId: toPublicId(room.hostClientId),
    currentTrack: room.currentTrack,
    queue: room.queue,
    isPlaying: room.isPlaying,
    position: room.position,
    updatedAt: room.updatedAt,
    serverTime: Date.now(),
    members,
    hostOnlyControls: room.hostOnlyControls,
    hasPin: Boolean(room.pinHash),
    loopMode: room.loopMode,
    autoplay: room.autoplay,
    // True once the host device has finished uploading the current track, so
    // clients can play out of the room instead of resolving YouTube themselves.
    audioReady: Boolean(
      room.audio &&
      room.audio.complete &&
      room.currentTrack &&
      room.audio.videoId === room.currentTrack.id,
    ),
    // The host announced it will not relay this track (it is a web client,
    // or its upload failed), so clients should stop waiting for one.
    audioSkip: Boolean(
      room.audio &&
      room.audio.skipped &&
      room.currentTrack &&
      room.audio.videoId === room.currentTrack.id,
    ),
  };
}

function broadcastRoom(room, notice = null) {
  const payload = JSON.stringify({
    type: 'room_state',
    state: serializeRoom(room),
    notice,
  });

  for (const member of room.members.values()) {
    if (member.ws && member.ws.readyState === WebSocket.OPEN) {
      member.ws.send(payload);
    }
  }
}

function deleteRoom(room) {
  clearAutoAdvance(room);
  clearPrepareBarrier(room);
  if (room.cleanupTimer) {
    clearTimeout(room.cleanupTimer);
    room.cleanupTimer = null;
  }
  for (const member of room.members.values()) {
    if (member.disconnectTimer) clearTimeout(member.disconnectTimer);
  }
  room.members.clear();
  room.audio = null;
  room.queue = [];
  room.currentTrack = null;
  rooms.delete(room.code);
}

function scheduleRoomCleanupIfEmpty(room) {
  if (room.cleanupTimer) {
    clearTimeout(room.cleanupTimer);
    room.cleanupTimer = null;
  }
  if (room.members.size === 0) {
    room.cleanupTimer = setTimeout(() => {
      if (room.members.size === 0) {
        deleteRoom(room);
      }
    }, ROOM_EMPTY_GRACE_MS);
  }
}

function removeMemberFromRoom(
  room,
  clientId,
  reason = null,
  { deleteWhenEmpty = false } = {},
) {
  const member = room.members.get(clientId);
  if (!member) return;
  if (member.disconnectTimer) clearTimeout(member.disconnectTimer);
  room.members.delete(clientId);

  if (room.hostClientId === clientId && room.members.size > 0) {
    const nextOnline = Array.from(room.members.values()).find((m) => m.connected);
    const nextAny = nextOnline || room.members.values().next().value;
    if (nextAny) room.hostClientId = nextAny.clientId;
  }

  if (room.members.size === 0) {
    // An explicit leave wipes the room immediately. The grace timer above
    // is only for sockets that dropped without saying goodbye.
    if (deleteWhenEmpty) deleteRoom(room);
    else scheduleRoomCleanupIfEmpty(room);
  } else {
    broadcastRoom(room, reason);
  }
}

// Detaches a socket from whatever room it is in, deleting that room when it
// was the last member. Without this, creating or joining a second room left
// a ghost room (with its queue and host slot) behind for up to 30 minutes.
function detachSocketFromRoom(ws) {
  if (!ws.roomCode) return;
  const oldRoom = rooms.get(ws.roomCode);
  if (oldRoom) {
    removeMemberFromRoom(oldRoom, ws.clientId, null, { deleteWhenEmpty: true });
  }
  ws.roomCode = null;
}

const server = http.createServer(app);
const wss = new WebSocketServer({ server, path: '/ws', maxPayload: 32 * 1024 });

wss.on('connection', (ws, req) => {
  ws.isAlive = true;
  ws.clientId = null;
  ws.roomCode = null;
  ws.remoteIp = getClientIp(req);
  ws.msgWindowStart = Date.now();
  ws.msgCount = 0;

  ws.on('pong', () => {
    ws.isAlive = true;
  });

  ws.on('message', (raw, isBinary) => {
    // Audio relay frames from the room host. Handled before the JSON rate
    // limiter, which exists to throttle chat-shaped traffic — a 5MB track
    // would trip it instantly.
    if (isBinary) {
      feedRoomAudio(ws, raw);
      return;
    }

    const now = Date.now();
    if (now - ws.msgWindowStart > 5000) {
      ws.msgWindowStart = now;
      ws.msgCount = 1;
    } else {
      ws.msgCount += 1;
      if (ws.msgCount > 25) {
        ws.send(JSON.stringify({ type: 'error', message: 'Rate limit exceeded.' }));
        return;
      }
    }

    let msg;
    try {
      msg = JSON.parse(raw.toString());
    } catch {
      return;
    }
    if (!msg || typeof msg !== 'object') return;

    if (msg.type === 'ping') {
      ws.send(JSON.stringify({ type: 'pong', clientTime: msg.clientTime, serverTime: Date.now() }));
      return;
    }

    if (msg.type === 'audio_meta') {
      const room = rooms.get(ws.roomCode);
      if (!room || ws.clientId !== room.hostClientId) return;
      const videoId = String(msg.videoId || '');
      const byteLength = Number(msg.byteLength) || 0;
      if (!room.currentTrack || room.currentTrack.id !== videoId) return;
      if (byteLength <= 0 || byteLength > MAX_ROOM_AUDIO_BYTES) return;
      if (room.audio && room.audio.videoId === videoId && room.audio.received > 0) return;
      room.audio = {
        videoId,
        byteLength,
        mimeType: String(msg.mimeType || 'audio/mp4'),
        chunks: [],
        received: 0,
        complete: false,
      };
      return;
    }

    if (msg.type === 'audio_end') {
      const room = rooms.get(ws.roomCode);
      const audio = room && room.audio;
      if (!audio || ws.clientId !== room.hostClientId) return;
      if (audio.received >= audio.byteLength) {
        if (!audio.complete) {
          audio.complete = true;
          broadcastRoom(room);
        }
      } else {
        // Truncated upload — drop it so clients resolve directly instead of
        // playing a file that stops half way.
        dropRoomAudio(room);
        broadcastRoom(room);
      }
      return;
    }

    if (msg.type === 'audio_skip') {
      const room = rooms.get(ws.roomCode);
      if (!room || ws.clientId !== room.hostClientId) return;
      const videoId = String(msg.videoId || '');
      if (!room.currentTrack || room.currentTrack.id !== videoId) return;
      room.audio = {
        videoId,
        skipped: true,
        chunks: [],
        received: 0,
        byteLength: 0,
        complete: false,
      };
      broadcastRoom(room);
      return;
    }

    if (msg.type === 'create_room') {
      if (!checkRateLimit(`create:${ws.remoteIp}`, 10, 60 * 1000)) {
        ws.send(JSON.stringify({ type: 'error', message: 'Too many rooms created. Try again shortly.' }));
        return;
      }
      if (rooms.size >= MAX_ROOMS) {
        ws.send(JSON.stringify({ type: 'error', message: 'Server room capacity reached. Try again later.' }));
        return;
      }
      const name = String(msg.name || 'Listener').replace(/[\x00-\x1F\x7F]/g, '').trim().slice(0, 24) || 'Listener';
      const clientId = String(msg.clientId || '').trim();
      if (!isValidClientId(clientId)) {
        ws.send(JSON.stringify({ type: 'error', message: 'Invalid client session ID.' }));
        return;
      }

      const rawPin = String(msg.pin || '').trim().slice(0, 12);
      const code = generateRoomCode();
      // Moving here from another room must not leave that one behind.
      detachSocketFromRoom(ws);
      const room = {
        code,
        hostClientId: clientId,
        pinHash: rawPin ? hashPin(rawPin) : null,
        hostOnlyControls: false,
        loopMode: 'off',
        autoplay: false,
        createdAt: Date.now(),
        members: new Map(),
        currentTrack: null,
        queue: [],
        isPlaying: false,
        position: 0,
        updatedAt: Date.now(),
        cleanupTimer: null,
        autoAdvanceTimer: null,
      };

      room.members.set(clientId, {
        clientId,
        name,
        connected: true,
        ws,
        lastSeen: Date.now(),
        disconnectTimer: null,
      });

      rooms.set(code, room);
      ws.clientId = clientId;
      ws.roomCode = code;

      ws.send(JSON.stringify({ type: 'joined', selfId: toPublicId(clientId), state: serializeRoom(room) }));
      return;
    }

    if (msg.type === 'join_room') {
      const code = String(msg.code || '').trim().toUpperCase();
      const name = String(msg.name || 'Listener').replace(/[\x00-\x1F\x7F]/g, '').trim().slice(0, 24) || 'Listener';
      const clientId = String(msg.clientId || '').trim();
      if (!isValidClientId(clientId) || !/^[A-Z0-9]{4,8}$/.test(code)) {
        ws.send(JSON.stringify({ type: 'error', message: 'Invalid room code or session ID.' }));
        return;
      }

      const room = rooms.get(code);
      if (!room) {
        ws.send(JSON.stringify({ type: 'error', message: `Room "${code}" not found.` }));
        return;
      }

      if (room.cleanupTimer) {
        clearTimeout(room.cleanupTimer);
        room.cleanupTimer = null;
      }

      const existing = room.members.get(clientId);
      let notice = null;
      if (existing) {
        // A ghost slot in this room must not keep the socket attached to a
        // different room it was in a moment ago.
        if (ws.roomCode && ws.roomCode !== code) detachSocketFromRoom(ws);
        if (existing.disconnectTimer) clearTimeout(existing.disconnectTimer);
        if (existing.ws && existing.ws !== ws && existing.ws.readyState === WebSocket.OPEN) {
          existing.ws.close(4000, 'Replaced by new connection');
        }
        existing.ws = ws;
        existing.name = name;
        existing.connected = true;
        existing.lastSeen = Date.now();
        existing.disconnectTimer = null;
      } else {
        if (room.pinHash) {
          const rawPin = String(msg.pin || '').trim().slice(0, 12);
          if (!rawPin) {
            ws.send(JSON.stringify({ type: 'error', code: 'PIN_REQUIRED', message: 'This room requires a PIN.' }));
            return;
          }
          if (hashPin(rawPin) !== room.pinHash) {
            ws.send(JSON.stringify({ type: 'error', code: 'INVALID_PIN', message: 'Incorrect room PIN.' }));
            return;
          }
        }
        if (room.members.size >= MAX_MEMBERS_PER_ROOM) {
          ws.send(JSON.stringify({ type: 'error', message: 'Room is full.' }));
          return;
        }
        // Only after the join is known to be valid: leave the previous room.
        if (ws.roomCode && ws.roomCode !== code) detachSocketFromRoom(ws);
        room.members.set(clientId, {
          clientId,
          name,
          connected: true,
          ws,
          lastSeen: Date.now(),
          disconnectTimer: null,
        });
        notice = `${name} joined the room`;
      }

      ws.clientId = clientId;
      ws.roomCode = code;

      ws.send(JSON.stringify({ type: 'joined', selfId: toPublicId(clientId), state: serializeRoom(room) }));
      if (notice) broadcastRoom(room, notice);
      else broadcastRoom(room);
      return;
    }

    if (msg.type === 'leave_room') {
      if (ws.roomCode && ws.clientId) {
        const room = rooms.get(ws.roomCode);
        if (room) {
          const member = room.members.get(ws.clientId);
          const name = member?.name || 'Someone';
          removeMemberFromRoom(room, ws.clientId, `${name} left the room`, {
            deleteWhenEmpty: true,
          });
        }
      }
      ws.roomCode = null;
      return;
    }

    // All remaining actions require an active room
    const room = ws.roomCode ? rooms.get(ws.roomCode) : null;
    if (!room) {
      ws.send(JSON.stringify({ type: 'error', message: 'Not connected to a room.' }));
      return;
    }
    const member = room.members.get(ws.clientId);
    const actorName = member?.name || 'Someone';
    const isHost = ws.clientId === room.hostClientId;
    const hostLockedOut = room.hostOnlyControls && !isHost;

    if (
      hostLockedOut &&
      [
        'play_track',
        'play_from_queue',
        'remove_from_queue',
        'reorder_queue',
        'play',
        'pause',
        'seek',
        'next_track',
        'set_loop_mode',
        'set_autoplay',
      ].includes(msg.type)
    ) {
      ws.send(JSON.stringify({ type: 'error', message: 'Host-only playback lock is enabled.' }));
      return;
    }

    switch (msg.type) {
      case 'set_host_only': {
        if (!isHost) break;
        room.hostOnlyControls = Boolean(msg.enabled);
        broadcastRoom(room, room.hostOnlyControls ? 'Host locked playback controls' : 'Everyone can control playback');
        break;
      }
      case 'set_loop_mode': {
        const mode = msg.mode;
        if (mode === 'off' || mode === 'track' || mode === 'queue') {
          room.loopMode = mode;
          broadcastRoom(room, `Loop: ${mode}`);
        }
        break;
      }
      case 'set_autoplay': {
        room.autoplay = Boolean(msg.enabled);
        broadcastRoom(room, room.autoplay ? 'Autoplay enabled' : 'Autoplay disabled');
        break;
      }
      case 'reorder_queue': {
        const oldIdx = Number(msg.oldIndex);
        let newIdx = Number(msg.newIndex);
        if (
          Number.isInteger(oldIdx) &&
          Number.isInteger(newIdx) &&
          oldIdx >= 0 &&
          oldIdx < room.queue.length
        ) {
          if (newIdx > oldIdx) newIdx -= 1;
          newIdx = Math.max(0, Math.min(newIdx, room.queue.length - 1));
          const [moved] = room.queue.splice(oldIdx, 1);
          room.queue.splice(newIdx, 0, moved);
          broadcastRoom(room);
        }
        break;
      }
      case 'sync_request': {
        ws.send(JSON.stringify({ type: 'room_state', state: serializeRoom(room) }));
        break;
      }
      case 'play_track': {
        const track = sanitizeTrack(msg.track);
        if (!track) break;
        startTrackWithSyncBarrier(room, track, `${actorName} played "${track.title}"`);
        break;
      }
      case 'add_to_queue': {
        const track = sanitizeTrack(msg.track);
        if (!track) break;
        if (!room.currentTrack) {
          startTrackWithSyncBarrier(room, track, `${actorName} started "${track.title}"`);
        } else {
          if (room.queue.length >= MAX_QUEUE_LENGTH) {
            ws.send(JSON.stringify({ type: 'error', message: `Queue limit (${MAX_QUEUE_LENGTH}) reached.` }));
            break;
          }
          room.queue.push(track);
          broadcastRoom(room, `${actorName} queued "${track.title}"`);
          resolveAudioStream(track.id).catch(() => {});
        }
        break;
      }
      case 'track_ready': {
        if (room.preparingTrackId && msg.trackId === room.preparingTrackId && room.readyClients) {
          room.readyClients.add(ws.clientId);
          checkSyncBarrier(room);
        }
        break;
      }
      case 'play_from_queue': {
        const idx = Number(msg.index);
        if (Number.isInteger(idx) && idx >= 0 && idx < room.queue.length) {
          const track = room.queue[idx];
          room.queue.splice(0, idx + 1);
          startTrackWithSyncBarrier(room, track, `${actorName} jumped to "${track.title}"`);
        }
        break;
      }
      case 'remove_from_queue': {
        const idx = Number(msg.index);
        if (Number.isInteger(idx) && idx >= 0 && idx < room.queue.length) {
          const [removed] = room.queue.splice(idx, 1);
          broadcastRoom(room, `${actorName} removed "${removed.title}"`);
        }
        break;
      }
      case 'play': {
        if (!room.currentTrack) break;
        clearPrepareBarrier(room);
        if (typeof msg.position === 'number' && !isNaN(msg.position)) {
          room.position = Math.max(0, msg.position);
        } else {
          room.position = getLivePosition(room);
        }
        room.isPlaying = true;
        room.updatedAt = Date.now();
        scheduleAutoAdvance(room);
        broadcastRoom(room);
        break;
      }
      case 'pause': {
        if (!room.currentTrack) break;
        room.position =
          typeof msg.position === 'number' && !isNaN(msg.position)
            ? Math.max(0, msg.position)
            : getLivePosition(room);
        room.isPlaying = false;
        room.updatedAt = Date.now();
        clearAutoAdvance(room);
        broadcastRoom(room);
        break;
      }
      case 'seek': {
        if (!room.currentTrack) break;
        const target = Math.max(0, Number(msg.position) || 0);
        room.position =
          room.currentTrack.duration > 0
            ? Math.min(target, room.currentTrack.duration)
            : target;
        room.updatedAt = Date.now();
        scheduleAutoAdvance(room);
        broadcastRoom(room);
        break;
      }
      case 'next_track': {
        advanceRoomTrack(room, actorName);
        break;
      }
      case 'track_ended': {
        // Guard against duplicate track_ended from multiple clients, and
        // against a device whose decoder "finishes" the stream instantly:
        // only advance when the room has actually reached the end of the
        // track this client is reporting on.
        if (!room.currentTrack || msg.trackId !== room.currentTrack.id || !room.isPlaying) break;
        const duration = room.currentTrack.duration;
        const atEnd =
          duration > 0
            ? getLivePosition(room) >= duration - 4
            : Date.now() - room.updatedAt > 2000;
        if (atEnd) advanceRoomTrack(room, 'Auto-advance');
        break;
      }
    }
  });

  ws.on('close', () => {
    if (!ws.roomCode || !ws.clientId) return;
    const room = rooms.get(ws.roomCode);
    if (!room) return;

    const member = room.members.get(ws.clientId);
    if (!member || member.ws !== ws) return;

    // Grace period: do NOT kick user when phone sleeps / screen locks!
    member.connected = false;
    member.ws = null;
    member.lastSeen = Date.now();
    member.disconnectTimer = setTimeout(() => {
      removeMemberFromRoom(room, member.clientId, `${member.name} timed out`);
    }, MEMBER_GRACE_MS);

    broadcastRoom(room);
    checkSyncBarrier(room);
  });
});

// Keep-alive ping for dead TCP sockets
const heartbeatInterval = setInterval(() => {
  wss.clients.forEach((ws) => {
    if (ws.isAlive === false) return ws.terminate();
    ws.isAlive = false;
    ws.ping();
  });
}, 25000);

wss.on('close', () => clearInterval(heartbeatInterval));

detectYtDlp().then((cmd) => {
  if (cmd) {
    console.log(`yt-dlp ready via: ${cmd.bin} ${cmd.prefix.join(' ')}`);
  } else {
    console.warn('WARNING: yt-dlp not found! Search & playback will fail until yt-dlp is installed.');
  }
  server.listen(PORT, '0.0.0.0', () => {
    console.log(`StreamSync running on http://localhost:${PORT}`);
  });
});
