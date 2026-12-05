(() => {
  const STORAGE_KEYS = {
    clientId: 'streamsync_client_id',
    name: 'streamsync_display_name',
    room: 'streamsync_room_code',
  };

  function getOrCreateClientId() {
    let id = localStorage.getItem(STORAGE_KEYS.clientId);
    if (!id) {
      id = 'c_' + Math.random().toString(36).slice(2, 10) + Date.now().toString(36);
      localStorage.setItem(STORAGE_KEYS.clientId, id);
    }
    return id;
  }

  const clientId = getOrCreateClientId();

  // DOM Elements
  const lobbyView = document.getElementById('lobbyView');
  const roomView = document.getElementById('roomView');
  const displayNameInput = document.getElementById('displayNameInput');
  const createRoomBtn = document.getElementById('createRoomBtn');
  const joinForm = document.getElementById('joinForm');
  const roomCodeInput = document.getElementById('roomCodeInput');
  const lobbyError = document.getElementById('lobbyError');
  const rejoinBanner = document.getElementById('rejoinBanner');
  const rejoinCodeText = document.getElementById('rejoinCodeText');
  const rejoinBtn = document.getElementById('rejoinBtn');

  const connDot = document.getElementById('connDot');
  const copyCodeBtn = document.getElementById('copyCodeBtn');
  const roomCodeBadge = document.getElementById('roomCodeBadge');
  const memberCountPill = document.getElementById('memberCountPill');
  const leaveRoomBtn = document.getElementById('leaveRoomBtn');

  const tabBtns = document.querySelectorAll('.tab-btn');
  const searchPanel = document.getElementById('searchPanel');
  const queuePanel = document.getElementById('queuePanel');
  const peoplePanel = document.getElementById('peoplePanel');
  const queueBadge = document.getElementById('queueBadge');
  const peopleBadge = document.getElementById('peopleBadge');

  const searchForm = document.getElementById('searchForm');
  const searchInput = document.getElementById('searchInput');
  const searchBtn = document.getElementById('searchBtn');
  const searchStatus = document.getElementById('searchStatus');
  const searchResults = document.getElementById('searchResults');

  const queueCountText = document.getElementById('queueCountText');
  const queueEmpty = document.getElementById('queueEmpty');
  const queueList = document.getElementById('queueList');
  const membersList = document.getElementById('membersList');

  const audioUnlockBar = document.getElementById('audioUnlockBar');
  const unlockAudioBtn = document.getElementById('unlockAudioBtn');

  const audioEl = document.getElementById('audioEl');
  const seekSlider = document.getElementById('seekSlider');
  const playerThumb = document.getElementById('playerThumb');
  const playerThumbPlaceholder = document.getElementById('playerThumbPlaceholder');
  const playerTitle = document.getElementById('playerTitle');
  const playerArtist = document.getElementById('playerArtist');
  const timeDisplay = document.getElementById('timeDisplay');
  const syncBtn = document.getElementById('syncBtn');
  const playPauseBtn = document.getElementById('playPauseBtn');
  const playIcon = document.getElementById('playIcon');
  const pauseIcon = document.getElementById('pauseIcon');
  const nextBtn = document.getElementById('nextBtn');
  const volumeSlider = document.getElementById('volumeSlider');
  const toastEl = document.getElementById('toast');

  // State
  let ws = null;
  let reconnectTimer = null;
  let reconnectAttempts = 0;
  let pendingAction = null; // { type: 'create' | 'join', code?: string }
  let activeRoomCode = null;
  let roomState = null;
  let clockOffsetMs = 0; // serverTime - clientTime
  let loadedTrackId = null;
  let isSeeking = false;
  let toastTimer = null;

  // Register Service Worker for PWA support
  if ('serviceWorker' in navigator) {
    navigator.serviceWorker.register('/sw.js').catch(() => {});
  }

  // Restore saved name & check invite URL
  const savedName = localStorage.getItem(STORAGE_KEYS.name);
  if (savedName) displayNameInput.value = savedName;

  const urlParams = new URLSearchParams(window.location.search);
  const inviteCode = urlParams.get('room');
  if (inviteCode) {
    roomCodeInput.value = inviteCode.toUpperCase().slice(0, 6);
  }

  const savedRoom = localStorage.getItem(STORAGE_KEYS.room);
  if (savedRoom && !inviteCode) {
    rejoinCodeText.textContent = savedRoom;
    rejoinBanner.classList.remove('hidden');
  }

  audioEl.volume = Number(volumeSlider.value);

  // --- Utilities ---
  function showToast(msg) {
    if (!msg) return;
    toastEl.textContent = msg;
    toastEl.classList.remove('hidden');
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => toastEl.classList.add('hidden'), 2800);
  }

  function showLobbyError(msg) {
    if (!msg) {
      lobbyError.classList.add('hidden');
      lobbyError.textContent = '';
    } else {
      lobbyError.textContent = msg;
      lobbyError.classList.remove('hidden');
    }
  }

  function formatTime(sec) {
    if (!sec || isNaN(sec) || sec < 0) return '0:00';
    const s = Math.floor(sec);
    const hrs = Math.floor(s / 3600);
    const mins = Math.floor((s % 3600) / 60);
    const rem = s % 60;
    if (hrs > 0) {
      return `${hrs}:${String(mins).padStart(2, '0')}:${String(rem).padStart(2, '0')}`;
    }
    return `${mins}:${String(rem).padStart(2, '0')}`;
  }

  function getServerNow() {
    return Date.now() + clockOffsetMs;
  }

  function getExpectedPosition(state) {
    if (!state || !state.currentTrack) return 0;
    if (!state.isPlaying) return state.position || 0;
    const elapsed = (getServerNow() - state.updatedAt) / 1000;
    const pos = Math.max(0, (state.position || 0) + elapsed);
    if (state.currentTrack.duration > 0) {
      return Math.min(pos, state.currentTrack.duration);
    }
    return pos;
  }

  function getDisplayName() {
    const val = displayNameInput.value.trim() || 'Listener';
    localStorage.setItem(STORAGE_KEYS.name, val);
    return val;
  }

  // --- WebSocket Connection ---
  function setConnectionStatus(status) {
    connDot.classList.remove('online', 'offline');
    if (status === 'online') connDot.classList.add('online');
    else if (status === 'offline') connDot.classList.add('offline');
  }

  function sendWs(payload) {
    if (ws && ws.readyState === WebSocket.OPEN) {
      ws.send(JSON.stringify(payload));
      return true;
    }
    return false;
  }

  function connectWebSocket() {
    if (ws && (ws.readyState === WebSocket.OPEN || ws.readyState === WebSocket.CONNECTING)) {
      return;
    }

    const proto = window.location.protocol === 'https:' ? 'wss:' : 'ws:';
    ws = new WebSocket(`${proto}//${window.location.host}/ws`);
    setConnectionStatus('connecting');

    ws.addEventListener('open', () => {
      reconnectAttempts = 0;
      setConnectionStatus('online');
      sendWs({ type: 'ping', clientTime: Date.now() });

      if (pendingAction) {
        const name = getDisplayName();
        if (pendingAction.type === 'create') {
          sendWs({ type: 'create_room', clientId, name });
        } else if (pendingAction.type === 'join') {
          sendWs({ type: 'join_room', clientId, name, code: pendingAction.code });
        }
        pendingAction = null;
      } else if (activeRoomCode) {
        // Automatic seamless rejoin after phone sleep / network drop
        sendWs({
          type: 'join_room',
          clientId,
          name: getDisplayName(),
          code: activeRoomCode,
        });
      }
    });

    ws.addEventListener('message', (event) => {
      let msg;
      try {
        msg = JSON.parse(event.data);
      } catch {
        return;
      }

      if (msg.type === 'pong') {
        const rtt = Date.now() - msg.clientTime;
        const estimatedServerNow = msg.serverTime + rtt / 2;
        clockOffsetMs = estimatedServerNow - Date.now();
        return;
      }

      if (msg.type === 'error') {
        if (!activeRoomCode) {
          showLobbyError(msg.message);
        } else {
          showToast(msg.message);
          if (msg.message.includes('not found')) {
            exitToLobby();
          }
        }
        return;
      }

      if (msg.type === 'joined' || msg.type === 'room_state') {
        if (msg.state) {
          if (msg.state.serverTime) {
            clockOffsetMs = msg.state.serverTime - Date.now();
          }
          enterRoom(msg.state);
          applyRoomState(msg.state);
        }
        if (msg.notice) {
          showToast(msg.notice);
        }
      }
    });

    ws.addEventListener('close', () => {
      setConnectionStatus('offline');
      ws = null;
      if (activeRoomCode) {
        const delay = Math.min(1000 * Math.pow(1.6, reconnectAttempts), 10000);
        reconnectAttempts += 1;
        clearTimeout(reconnectTimer);
        reconnectTimer = setTimeout(connectWebSocket, delay);
      }
    });
  }

  // Reconnect immediately when phone wakes up or network returns
  document.addEventListener('visibilitychange', () => {
    if (document.visibilityState === 'visible' && activeRoomCode) {
      if (!ws || ws.readyState !== WebSocket.OPEN) {
        connectWebSocket();
      } else {
        sendWs({ type: 'ping', clientTime: Date.now() });
        sendWs({ type: 'sync_request' });
      }
    }
  });

  window.addEventListener('online', () => {
    if (activeRoomCode) connectWebSocket();
  });

  // Periodic clock ping every 30s
  setInterval(() => {
    if (ws && ws.readyState === WebSocket.OPEN) {
      sendWs({ type: 'ping', clientTime: Date.now() });
    }
  }, 30000);

  // --- Room Transitions ---
  function enterRoom(state) {
    activeRoomCode = state.code;
    localStorage.setItem(STORAGE_KEYS.room, state.code);
    showLobbyError('');
    lobbyView.classList.add('hidden');
    roomView.classList.remove('hidden');
    roomCodeBadge.textContent = state.code;

    const url = new URL(window.location.href);
    url.searchParams.set('room', state.code);
    window.history.replaceState({}, '', url.toString());
  }

  function exitToLobby() {
    sendWs({ type: 'leave_room' });
    activeRoomCode = null;
    roomState = null;
    loadedTrackId = null;
    localStorage.removeItem(STORAGE_KEYS.room);
    audioEl.pause();
    audioEl.removeAttribute('src');
    audioEl.load();
    audioUnlockBar.classList.add('hidden');
    roomView.classList.add('hidden');
    lobbyView.classList.remove('hidden');
    rejoinBanner.classList.add('hidden');

    const url = new URL(window.location.href);
    url.searchParams.delete('room');
    window.history.replaceState({}, '', url.toString());
  }

  // --- Lobby Events ---
  createRoomBtn.addEventListener('click', () => {
    showLobbyError('');
    pendingAction = { type: 'create' };
    if (ws && ws.readyState === WebSocket.OPEN) {
      sendWs({ type: 'create_room', clientId, name: getDisplayName() });
      pendingAction = null;
    } else {
      connectWebSocket();
    }
  });

  joinForm.addEventListener('submit', (e) => {
    e.preventDefault();
    const code = roomCodeInput.value.trim().toUpperCase();
    if (code.length < 4) {
      showLobbyError('Please enter a valid room code.');
      return;
    }
    showLobbyError('');
    pendingAction = { type: 'join', code };
    if (ws && ws.readyState === WebSocket.OPEN) {
      sendWs({ type: 'join_room', clientId, name: getDisplayName(), code });
      pendingAction = null;
    } else {
      connectWebSocket();
    }
  });

  rejoinBtn.addEventListener('click', () => {
    const code = localStorage.getItem(STORAGE_KEYS.room);
    if (!code) return;
    pendingAction = { type: 'join', code };
    if (ws && ws.readyState === WebSocket.OPEN) {
      sendWs({ type: 'join_room', clientId, name: getDisplayName(), code });
      pendingAction = null;
    } else {
      connectWebSocket();
    }
  });

  leaveRoomBtn.addEventListener('click', exitToLobby);

  copyCodeBtn.addEventListener('click', async () => {
    if (!activeRoomCode) return;
    const shareUrl = `${window.location.origin}/?room=${activeRoomCode}`;
    try {
      await navigator.clipboard.writeText(shareUrl);
      showToast(`Invite link copied (${activeRoomCode})`);
    } catch {
      showToast(`Room code: ${activeRoomCode}`);
    }
  });

  // --- Mobile Tabs ---
  tabBtns.forEach((btn) => {
    btn.addEventListener('click', () => {
      const target = btn.dataset.tab;
      tabBtns.forEach((b) => b.classList.toggle('active', b === btn));
      searchPanel.classList.toggle('active-panel', target === 'search');
      queuePanel.classList.toggle('active-panel', target === 'queue');
      peoplePanel.classList.toggle('active-panel', target === 'people');
    });
  });

  // --- Music Search ---
  searchForm.addEventListener('submit', async (e) => {
    e.preventDefault();
    const q = searchInput.value.trim();
    if (!q) return;

    searchBtn.disabled = true;
    searchStatus.textContent = `Searching for "${q}"...`;
    searchResults.innerHTML = '';

    try {
      const res = await fetch(`/api/search?q=${encodeURIComponent(q)}`);
      const data = await res.json();
      if (!res.ok) throw new Error(data.error || 'Search failed');

      const results = data.results || [];
      if (results.length === 0) {
        searchStatus.textContent = `No results found for "${q}".`;
        return;
      }

      searchStatus.textContent = `Showing ${results.length} results`;
      renderSearchResults(results);
    } catch (err) {
      searchStatus.textContent = err.message || 'Search failed. Please try again.';
    } finally {
      searchBtn.disabled = false;
    }
  });

  function renderSearchResults(results) {
    searchResults.innerHTML = '';
    results.forEach((track) => {
      const li = document.createElement('li');
      li.className = 'track-card';

      const img = document.createElement('img');
      img.className = 'track-thumb';
      img.src = track.thumbnail;
      img.alt = '';
      img.loading = 'lazy';

      const info = document.createElement('div');
      info.className = 'track-info';
      const title = document.createElement('div');
      title.className = 'track-card-title';
      title.textContent = track.title;
      const sub = document.createElement('div');
      sub.className = 'track-card-sub';
      sub.textContent = `${track.author} • ${track.durationText}`;
      info.append(title, sub);

      const actions = document.createElement('div');
      actions.className = 'track-actions';

      const playNowBtn = document.createElement('button');
      playNowBtn.className = 'btn btn-primary btn-sm';
      playNowBtn.type = 'button';
      playNowBtn.textContent = 'Play';
      playNowBtn.addEventListener('click', () => {
        sendWs({ type: 'play_track', track });
      });

      const queueBtn = document.createElement('button');
      queueBtn.className = 'btn btn-secondary btn-sm';
      queueBtn.type = 'button';
      queueBtn.textContent = '+ Queue';
      queueBtn.addEventListener('click', () => {
        sendWs({ type: 'add_to_queue', track });
      });

      actions.append(playNowBtn, queueBtn);
      li.append(img, info, actions);
      searchResults.appendChild(li);
    });
  }

  // --- Room State & Sync Playback ---
  function applyRoomState(state) {
    roomState = state;
    renderMembers(state.members || []);
    renderQueue(state.queue || []);
    syncAudioPlayer(state);
  }

  function renderMembers(members) {
    const onlineCount = members.filter((m) => m.connected).length;
    memberCountPill.textContent = `${members.length} in room`;
    peopleBadge.textContent = String(members.length);

    membersList.innerHTML = '';
    members.forEach((m) => {
      const li = document.createElement('li');
      li.className = 'member-item';

      const left = document.createElement('div');
      left.className = 'member-left';
      const dot = document.createElement('span');
      dot.className = 'status-dot' + (m.connected ? '' : ' away');
      const nameSpan = document.createElement('span');
      nameSpan.textContent = m.name + (m.clientId === clientId ? ' (You)' : '');
      left.append(dot, nameSpan);

      const role = document.createElement('span');
      role.className = 'member-role';
      if (!m.connected) role.textContent = 'Away / Screen off';
      else if (m.isHost) role.textContent = 'Host';
      else role.textContent = `Listening (${onlineCount} online)`;

      li.append(left, role);
      membersList.appendChild(li);
    });
  }

  function renderQueue(queue) {
    queueCountText.textContent = `${queue.length} track${queue.length === 1 ? '' : 's'}`;
    queueBadge.textContent = String(queue.length);
    queueBadge.classList.toggle('hidden', queue.length === 0);
    queueEmpty.classList.toggle('hidden', queue.length > 0);
    nextBtn.disabled = queue.length === 0 && !roomState?.currentTrack;

    queueList.innerHTML = '';
    queue.forEach((track, idx) => {
      const li = document.createElement('li');
      li.className = 'track-card';

      const img = document.createElement('img');
      img.className = 'track-thumb';
      img.src = track.thumbnail;
      img.alt = '';

      const info = document.createElement('div');
      info.className = 'track-info';
      const title = document.createElement('div');
      title.className = 'track-card-title';
      title.textContent = track.title;
      const sub = document.createElement('div');
      sub.className = 'track-card-sub';
      sub.textContent = `${track.author} • ${track.durationText}`;
      info.append(title, sub);

      const removeBtn = document.createElement('button');
      removeBtn.className = 'btn btn-ghost btn-sm';
      removeBtn.type = 'button';
      removeBtn.textContent = 'Remove';
      removeBtn.addEventListener('click', () => {
        sendWs({ type: 'remove_from_queue', index: idx });
      });

      li.append(img, info, removeBtn);
      queueList.appendChild(li);
    });
  }

  async function tryPlayAudio() {
    try {
      await audioEl.play();
      audioUnlockBar.classList.add('hidden');
    } catch (err) {
      if (err.name === 'NotAllowedError') {
        audioUnlockBar.classList.remove('hidden');
      }
    }
  }

  function updateMediaSession(track, isPlaying) {
    if (!('mediaSession' in navigator) || !track) return;
    navigator.mediaSession.metadata = new MediaMetadata({
      title: track.title,
      artist: track.author,
      album: `StreamSync • ${activeRoomCode || ''}`,
      artwork: track.thumbnail ? [{ src: track.thumbnail, sizes: '480x360', type: 'image/jpeg' }] : [],
    });
    navigator.mediaSession.playbackState = isPlaying ? 'playing' : 'paused';
  }

  function syncAudioPlayer(state) {
    const track = state.currentTrack;

    if (!track) {
      loadedTrackId = null;
      playerTitle.textContent = 'Nothing playing';
      playerArtist.textContent = 'Search a song to start';
      playerThumb.classList.add('hidden');
      playerThumbPlaceholder.classList.remove('hidden');
      playPauseBtn.disabled = true;
      seekSlider.disabled = true;
      nextBtn.disabled = true;
      timeDisplay.textContent = '0:00 / 0:00';
      updatePlayPauseIcons(false);
      audioEl.pause();
      return;
    }

    playerTitle.textContent = track.title;
    playerArtist.textContent = track.author;
    if (track.thumbnail) {
      playerThumb.src = track.thumbnail;
      playerThumb.classList.remove('hidden');
      playerThumbPlaceholder.classList.add('hidden');
    }
    playPauseBtn.disabled = false;
    seekSlider.disabled = false;
    nextBtn.disabled = false;

    const expectedPos = getExpectedPosition(state);

    if (loadedTrackId !== track.id) {
      loadedTrackId = track.id;
      audioEl.src = `/api/stream/${encodeURIComponent(track.id)}`;
      audioEl.load();

      const onMeta = () => {
        audioEl.removeEventListener('loadedmetadata', onMeta);
        const livePos = getExpectedPosition(roomState);
        if (livePos > 0.5 && isFinite(audioEl.duration)) {
          audioEl.currentTime = Math.min(livePos, audioEl.duration);
        }
        if (roomState?.isPlaying) tryPlayAudio();
      };
      audioEl.addEventListener('loadedmetadata', onMeta);
    } else {
      if (!isSeeking && audioEl.readyState >= 1) {
        const diff = Math.abs(audioEl.currentTime - expectedPos);
        if (diff > 0.75) {
          audioEl.currentTime = expectedPos;
        }
      }
      if (state.isPlaying && audioEl.paused) {
        tryPlayAudio();
      } else if (!state.isPlaying && !audioEl.paused) {
        audioEl.pause();
      }
    }

    updatePlayPauseIcons(state.isPlaying);
    updateMediaSession(track, state.isPlaying);
  }

  function updatePlayPauseIcons(isPlaying) {
    playIcon.classList.toggle('hidden', isPlaying);
    pauseIcon.classList.toggle('hidden', !isPlaying);
  }

  // --- Player Controls ---
  playPauseBtn.addEventListener('click', () => {
    if (!roomState || !roomState.currentTrack) return;
    if (roomState.isPlaying) {
      sendWs({ type: 'pause', position: audioEl.currentTime });
    } else {
      sendWs({ type: 'play', position: audioEl.currentTime });
    }
  });

  nextBtn.addEventListener('click', () => {
    sendWs({ type: 'next_track' });
  });

  syncBtn.addEventListener('click', () => {
    sendWs({ type: 'ping', clientTime: Date.now() });
    sendWs({ type: 'sync_request' });
    showToast('Synced with room');
  });

  unlockAudioBtn.addEventListener('click', async () => {
    if (roomState) {
      const livePos = getExpectedPosition(roomState);
      if (audioEl.readyState >= 1) {
        audioEl.currentTime = livePos;
      }
      await tryPlayAudio();
    }
  });

  seekSlider.addEventListener('input', () => {
    isSeeking = true;
    const duration = audioEl.duration || roomState?.currentTrack?.duration || 0;
    const previewTime = (Number(seekSlider.value) / 100) * duration;
    timeDisplay.textContent = `${formatTime(previewTime)} / ${formatTime(duration)}`;
  });

  seekSlider.addEventListener('change', () => {
    isSeeking = false;
    const duration = audioEl.duration || roomState?.currentTrack?.duration || 0;
    const target = (Number(seekSlider.value) / 100) * duration;
    audioEl.currentTime = target;
    sendWs({ type: 'seek', position: target });
  });

  volumeSlider.addEventListener('input', () => {
    audioEl.volume = Number(volumeSlider.value);
  });

  audioEl.addEventListener('timeupdate', () => {
    if (isSeeking) return;
    const duration = audioEl.duration || roomState?.currentTrack?.duration || 0;
    const current = audioEl.currentTime || 0;
    if (duration > 0) {
      seekSlider.value = String((current / duration) * 100);
    }
    timeDisplay.textContent = `${formatTime(current)} / ${formatTime(duration)}`;
  });

  audioEl.addEventListener('ended', () => {
    if (roomState?.currentTrack) {
      sendWs({ type: 'track_ended', trackId: roomState.currentTrack.id });
    }
  });

  // Drift correction check every 2 seconds while playing
  setInterval(() => {
    if (!roomState || !roomState.isPlaying || !roomState.currentTrack || isSeeking) return;
    if (audioEl.readyState < 2 || audioEl.paused) return;
    const expected = getExpectedPosition(roomState);
    const drift = Math.abs(audioEl.currentTime - expected);
    if (drift > 0.85) {
      audioEl.currentTime = expected;
    }
  }, 2000);

  // Lock-screen Media Session controls (for background / phone-sleep playback)
  if ('mediaSession' in navigator) {
    navigator.mediaSession.setActionHandler('play', () => {
      sendWs({ type: 'play', position: audioEl.currentTime });
    });
    navigator.mediaSession.setActionHandler('pause', () => {
      sendWs({ type: 'pause', position: audioEl.currentTime });
    });
    navigator.mediaSession.setActionHandler('nexttrack', () => {
      sendWs({ type: 'next_track' });
    });
    navigator.mediaSession.setActionHandler('seekto', (details) => {
      if (typeof details.seekTime === 'number') {
        audioEl.currentTime = details.seekTime;
        sendWs({ type: 'seek', position: details.seekTime });
      }
    });
  }

  // Auto-join if invite URL had ?room=CODE
  if (inviteCode && inviteCode.trim().length >= 4) {
    pendingAction = { type: 'join', code: inviteCode.trim().toUpperCase() };
    connectWebSocket();
  }
})();
