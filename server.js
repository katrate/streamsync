const express = require('express');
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

const app = express();
app.use(express.json());
app.use((req, res, next) => {
  res.setHeader('Access-Control-Allow-Origin', '*');
  res.setHeader('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
  res.setHeader('Access-Control-Allow-Headers', 'Range, Content-Type');
  if (req.method === 'OPTIONS') return res.status(204).end();
  next();
});
const flutterWebDir = path.join(__dirname, 'app', 'build', 'web');
const staticDir = fs.existsSync(flutterWebDir) ? flutterWebDir : path.join(__dirname, 'public');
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

async function resolveAudioStream(videoId) {
  const cached = streamCache.get(videoId);
  if (cached && cached.expiresAt > Date.now()) {
    return cached;
  }

  const targetUrl = `https://www.youtube.com/watch?v=${videoId}`;
  const raw = await runYtDlp([
    '-f',
    'bestaudio[ext=m4a]/bestaudio[ext=webm]/bestaudio/best',
    '-j',
    '--no-warnings',
    '--no-playlist',
    '--skip-download',
    targetUrl,
  ]);

  const info = JSON.parse(raw);
  if (!info.url) {
    throw new Error('Could not resolve playable audio stream.');
  }

  const ext = (info.ext || 'm4a').toLowerCase();
  const mimeMap = {
    m4a: 'audio/mp4',
    mp4: 'audio/mp4',
    webm: 'audio/webm',
    opus: 'audio/opus',
    ogg: 'audio/ogg',
    mp3: 'audio/mpeg',
  };

  const entry = {
    url: info.url,
    mimeType: mimeMap[ext] || 'audio/mp4',
    headers: info.http_headers || {},
    expiresAt: Date.now() + STREAM_CACHE_TTL_MS,
  };
  streamCache.set(videoId, entry);
  return entry;
}

// --- HTTP API ---

app.get('/api/health', (_req, res) => {
  res.json({ ok: true, ytDlpReady: Boolean(ytDlpCmd), serverTime: Date.now() });
});

app.get('/api/search', async (req, res) => {
  const q = String(req.query.q || '').trim();
  if (!q) {
    return res.status(400).json({ error: 'Search query is required.' });
  }

  try {
    const raw = await runYtDlp([
      `ytsearch8:${q}`,
      '--dump-single-json',
      '--flat-playlist',
      '--no-warnings',
      '--skip-download',
    ]);

    const data = JSON.parse(raw);
    const entries = Array.isArray(data.entries) ? data.entries : [];

    const results = entries
      .filter((item) => item && item.id)
      .map((item) => {
        const thumb =
          (Array.isArray(item.thumbnails) && item.thumbnails.length > 0
            ? item.thumbnails[item.thumbnails.length - 1].url
            : null) || `https://i.ytimg.com/vi/${item.id}/hqdefault.jpg`;

        const duration = Number(item.duration) || 0;
        return {
          id: item.id,
          title: item.title || 'Untitled Track',
          author: item.channel || item.uploader || 'YouTube',
          duration,
          durationText: formatDuration(duration),
          thumbnail: thumb,
        };
      });

    res.json({ results });
  } catch (err) {
    console.error('Search error:', err.message);
    res.status(500).json({ error: 'Failed to search music. Please try again.' });
  }
});

app.get('/api/stream/:videoId', async (req, res) => {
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
    if (req.headers.range) {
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
      res.status(500).json({ error: 'Could not stream audio.' });
    }
  }
});

// --- Room & WebSocket Sync ---

const rooms = new Map();

function generateRoomCode() {
  const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  let code = '';
  for (let i = 0; i < 6; i++) {
    code += chars[Math.floor(Math.random() * chars.length)];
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

function advanceRoomTrack(room, actorName = 'System') {
  clearAutoAdvance(room);
  if (room.queue.length > 0) {
    room.currentTrack = room.queue.shift();
    room.position = 0;
    room.isPlaying = true;
    room.updatedAt = Date.now();
    scheduleAutoAdvance(room);
    broadcastRoom(room, `${actorName} started next track`);
  } else {
    room.isPlaying = false;
    room.position = room.currentTrack?.duration || 0;
    room.updatedAt = Date.now();
    broadcastRoom(room, 'Queue finished');
  }
}

function serializeRoom(room) {
  const members = Array.from(room.members.values()).map((m) => ({
    clientId: m.clientId,
    name: m.name,
    connected: m.connected,
    isHost: m.clientId === room.hostClientId,
  }));

  return {
    code: room.code,
    hostClientId: room.hostClientId,
    currentTrack: room.currentTrack,
    queue: room.queue,
    isPlaying: room.isPlaying,
    position: room.position,
    updatedAt: room.updatedAt,
    serverTime: Date.now(),
    members,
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

function scheduleRoomCleanupIfEmpty(room) {
  if (room.cleanupTimer) {
    clearTimeout(room.cleanupTimer);
    room.cleanupTimer = null;
  }
  if (room.members.size === 0) {
    room.cleanupTimer = setTimeout(() => {
      if (room.members.size === 0) {
        clearAutoAdvance(room);
        rooms.delete(room.code);
      }
    }, ROOM_EMPTY_GRACE_MS);
  }
}

function removeMemberFromRoom(room, clientId, reason = null) {
  const member = room.members.get(clientId);
  if (!member) return;
  if (member.disconnectTimer) clearTimeout(member.disconnectTimer);
  room.members.delete(clientId);

  if (room.hostClientId === clientId && room.members.size > 0) {
    const nextOnline = Array.from(room.members.values()).find((m) => m.connected);
    const nextAny = nextOnline || room.members.values().next().value;
    if (nextAny) room.hostClientId = nextAny.clientId;
  }

  scheduleRoomCleanupIfEmpty(room);
  if (room.members.size > 0) {
    broadcastRoom(room, reason);
  }
}

const server = http.createServer(app);
const wss = new WebSocketServer({ server, path: '/ws' });

wss.on('connection', (ws) => {
  ws.isAlive = true;
  ws.clientId = null;
  ws.roomCode = null;

  ws.on('pong', () => {
    ws.isAlive = true;
  });

  ws.on('message', (raw) => {
    let msg;
    try {
      msg = JSON.parse(raw.toString());
    } catch {
      return;
    }

    if (msg.type === 'ping') {
      ws.send(JSON.stringify({ type: 'pong', clientTime: msg.clientTime, serverTime: Date.now() }));
      return;
    }

    if (msg.type === 'create_room') {
      const name = String(msg.name || 'Listener').trim().slice(0, 24) || 'Listener';
      const clientId = String(msg.clientId || '').trim();
      if (!clientId) return;

      const code = generateRoomCode();
      const room = {
        code,
        hostClientId: clientId,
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

      ws.send(JSON.stringify({ type: 'joined', state: serializeRoom(room) }));
      return;
    }

    if (msg.type === 'join_room') {
      const code = String(msg.code || '').trim().toUpperCase();
      const name = String(msg.name || 'Listener').trim().slice(0, 24) || 'Listener';
      const clientId = String(msg.clientId || '').trim();
      if (!clientId || !code) return;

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

      ws.send(JSON.stringify({ type: 'joined', state: serializeRoom(room) }));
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
          removeMemberFromRoom(room, ws.clientId, `${name} left the room`);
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

    switch (msg.type) {
      case 'sync_request': {
        ws.send(JSON.stringify({ type: 'room_state', state: serializeRoom(room) }));
        break;
      }
      case 'play_track': {
        const track = msg.track;
        if (!track || !track.id) break;
        room.currentTrack = track;
        room.position = 0;
        room.isPlaying = true;
        room.updatedAt = Date.now();
        scheduleAutoAdvance(room);
        broadcastRoom(room, `${actorName} played "${track.title}"`);
        // Pre-warm audio stream cache in background
        resolveAudioStream(track.id).catch(() => {});
        break;
      }
      case 'add_to_queue': {
        const track = msg.track;
        if (!track || !track.id) break;
        if (!room.currentTrack) {
          room.currentTrack = track;
          room.position = 0;
          room.isPlaying = true;
          room.updatedAt = Date.now();
          scheduleAutoAdvance(room);
          broadcastRoom(room, `${actorName} started "${track.title}"`);
        } else {
          room.queue.push(track);
          broadcastRoom(room, `${actorName} queued "${track.title}"`);
        }
        resolveAudioStream(track.id).catch(() => {});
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
        // Guard against duplicate track_ended from multiple clients
        if (
          room.currentTrack &&
          msg.trackId === room.currentTrack.id &&
          room.isPlaying &&
          Date.now() - room.updatedAt > 2000
        ) {
          advanceRoomTrack(room, 'Auto-advance');
        }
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
