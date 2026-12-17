// 測速照相提醒：畫面、GPS、提示音
(function () {
  'use strict';
  const C = window.SpeedCore;
  const $ = (id) => document.getElementById(id);
  const DEFAULTS = { sound: 'chime', under: 'soft', margin: 0, dirFilter: true, vol: 0.6 };
  const PASSED_MS = 120000; // 通過後 2 分鐘內不再提醒同一支

  const load = (k, d) => { try { return JSON.parse(localStorage.getItem(k)) ?? d; } catch (e) { return d; } };
  const settings = Object.assign({}, DEFAULTS, load('scSettings', {}));
  const muted = new Set(load('scMuted', []));
  const history = [];
  let cams = [], dataMeta = null, status = null;

  // ---------- 資料 ----------
  async function loadData() {
    try {
      const r = await fetch('data/cameras.json', { cache: 'no-cache' });
      if (!r.ok) throw new Error(r.status);
      dataMeta = await r.json();
      cams = dataMeta.cams || [];
    } catch (e) { cams = []; dataMeta = null; }
    try {
      const r = await fetch('data/status.json', { cache: 'no-cache' });
      status = r.ok ? await r.json() : null;
    } catch (e) { status = null; }
    renderData();
  }

  function renderData() {
    let line;
    if (!cams.length) line = '還沒有測速資料（剛建好時，第一次自動更新完成後才會有）';
    else line = `測速照相 ${cams.length} 處，官方資料 ${dataMeta.changed.slice(0, 10)} 更新`;
    if (status && status.checked) line += `，最近檢查 ${status.checked}`;
    $('dataLine').textContent = line;
    $('dataInfo').textContent = cams.length ? `${cams.length} 處 · ${(status && status.checked || dataMeta.changed).slice(5, 10)}` : '無資料';
    $('dataDetail').textContent = line + (dataMeta ? '。來源：' + dataMeta.source : '');
    const checked = status && status.checked ? new Date(status.checked.replace(' ', 'T') + ':00+08:00') : null;
    const days = checked ? (Date.now() - checked) / 864e5 : 99;
    if (!cams.length) showBanner('沒有測速資料，不會提醒。');
    else if (status && !status.ok) showBanner(`今天官方資料抓取失敗，先用 ${dataMeta.changed.slice(0, 10)} 的資料。`);
    else if (days > 3) showBanner(`資料已 ${Math.floor(days)} 天沒檢查更新，可能不是最新。`);
    else showBanner('');
  }

  function showBanner(text) {
    $('banner').textContent = text;
    $('banner').classList.toggle('hidden', !text);
  }

  // ---------- 聲音（藍牙會自動從車上音響出來）----------
  let ctx = null;
  function unlockAudio() {
    try { if (navigator.audioSession) navigator.audioSession.type = 'ambient'; } catch (e) { /* 舊版 iOS 沒有 */ }
    if (!ctx) {
      const AC = window.AudioContext || window.webkitAudioContext;
      if (AC) ctx = new AC();
    }
    if (ctx) {
      ctx.resume();
      const b = ctx.createBuffer(1, 1, 22050), s = ctx.createBufferSource();
      s.buffer = b; s.connect(ctx.destination); s.start(0);
    }
    if (settings.sound === 'voice' && window.speechSynthesis) speechSynthesis.speak(new SpeechSynthesisUtterance(''));
  }

  function tone(freq, at, dur, gain, type) {
    const o = ctx.createOscillator(), g = ctx.createGain();
    o.type = type; o.frequency.value = freq;
    g.gain.setValueAtTime(0.0001, at);
    g.gain.exponentialRampToValueAtTime(gain, at + 0.02);
    g.gain.exponentialRampToValueAtTime(0.0001, at + dur);
    o.connect(g); g.connect(ctx.destination);
    o.start(at); o.stop(at + dur + 0.05);
  }

  function speak(text) {
    if (!window.speechSynthesis) return false;
    speechSynthesis.cancel();
    const u = new SpeechSynthesisUtterance(text);
    u.lang = 'zh-TW'; u.rate = 1.05; u.volume = settings.vol;
    const v = speechSynthesis.getVoices().find((x) => x.lang === 'zh-TW');
    if (v) u.voice = v;
    speechSynthesis.speak(u);
    return true;
  }

  // kind: notice（前方測速，沒超速）／over（超速）
  function playAlert(kind, limit) {
    const lim = limit ? `速限${limit}` : '';
    (window.__alertLog = window.__alertLog || []).push(kind); // 給自動測試看
    if (settings.sound === 'voice' && speak(kind === 'over' ? `超速，請減速，${lim}` : `前方測速，${lim}`)) return;
    if (!ctx) return;
    if (ctx.state !== 'running') ctx.resume();
    const t = ctx.currentTime + 0.25; // 預留藍牙喚醒時間，避免開頭被吃掉
    const v = settings.vol;
    if (kind === 'over') {
      for (let i = 0; i < 2; i++) for (let j = 0; j < 3; j++) tone(1480, t + i * 0.9 + j * 0.2, 0.13, 0.5 * v, 'triangle');
    } else {
      tone(1318.5, t, 0.4, 0.35 * v, 'sine');
      tone(1046.5, t + 0.25, 0.6, 0.35 * v, 'sine');
    }
  }

  // ---------- GPS 與判斷 ----------
  let watchId = null, prev = null, anchor = null, heading = null, active = null, wakeLock = null;
  const passed = new Map();
  const skip = { has: (id) => muted.has(id) || (passed.has(id) && Date.now() - passed.get(id) < PASSED_MS) };

  function onPos(p) {
    const c = p.coords, now = p.timestamp || Date.now();
    const here = { lat: c.latitude, lon: c.longitude, t: now };
    let kmh = c.speed != null && c.speed >= 0 ? c.speed * 3.6 : null;
    if (kmh == null && prev && now > prev.t) kmh = (C.distance(prev.lat, prev.lon, here.lat, here.lon) / ((now - prev.t) / 1000)) * 3.6;
    prev = here;
    kmh = kmh || 0;
    // 行進方向：iPhone 有給就用；沒有就用移動超過 15 公尺的兩點計算
    if (!anchor) anchor = here;
    else if (C.distance(anchor.lat, anchor.lon, here.lat, here.lon) >= 15) {
      heading = C.bearing(anchor.lat, anchor.lon, here.lat, here.lon);
      anchor = here;
    }
    if (c.heading != null && c.heading >= 0 && kmh > 5) heading = c.heading;

    $('speed').textContent = Math.round(kmh);
    $('gps').textContent = c.accuracy > 50 ? `GPS 訊號弱（±${Math.round(c.accuracy)} 公尺）` : `GPS ±${Math.round(c.accuracy)} 公尺`;
    update({ lat: c.latitude, lon: c.longitude, heading, kmh, acc: c.accuracy });
  }

  function update(pos) {
    const moving = pos.kmh >= 8 && pos.heading != null && pos.acc <= 80;
    const next = moving ? C.findNext(cams, pos, { dirFilter: settings.dirFilter, muted: skip, range: 1200 }) : null;

    if (next && (!active || active.id !== next.id)) {
      if (active && active.stage > 0) passed.set(active.id, Date.now());
      active ={ id: next.id, cam: next.cam, hits: 0, stage: 0, minD: next.d, miss: 0, overAlerted: false };
    }
    if (active && next && active.id === next.id) {
      active.hits++; active.miss = 0; active.d = next.d; active.minD = Math.min(active.minD, next.d);
      const lim = active.cam[2], over = C.isOver(pos.kmh, lim, settings.margin);
      if (active.stage === 0 && active.hits >= 2 && next.d <= C.alertDistance(pos.kmh)) {
        active.stage = 1;
        addHistory(active.cam);
        if (over) { playAlert('over', lim); active.overAlerted = true; }
        else if (settings.under === 'soft') playAlert('notice', lim);
      } else if (active.stage >= 1 && over && next.d > 40 && (!active.overAlerted || (active.stage === 1 && next.d <= 150))) {
        if (next.d <= 150) active.stage = 2;
        active.overAlerted = true;
        playAlert('over', lim);
      }
      render(pos, over);
    } else if (active && moving) {
      // 照相機已不在前方：通過了，或連續 3 次判斷不符（轉彎離開）
      if (++active.miss >= 3 || active.minD < 150) {
        if (active.stage > 0) passed.set(active.id, Date.now());
        active = null;
      }
      render(pos, false);
    } else {
      render(pos, false);
    }
  }

  function render(pos, over) {
    const card = $('card');
    $('speed').classList.toggle('over', !!(active && active.stage > 0 && over));
    if (!active || active.stage === 0) {
      card.className = 'card idle';
      $('sign').classList.add('hidden');
      $('camTitle').textContent = cams.length ? '前方沒有測速照相' : '沒有測速資料';
      $('camDist').textContent = '';
      $('camAddr').textContent = pos.kmh < 8 ? '停車或低速中，暫不判斷' : '';
      return;
    }
    const lim = active.cam[2];
    card.className = 'card ' + (over ? 'over' : 'notice');
    $('sign').classList.remove('hidden');
    $('limit').textContent = lim || '?';
    $('camTitle').textContent = over ? '超速！請減速' : '前方測速照相';
    $('camDist').textContent = `${Math.round(active.d / 10) * 10} 公尺`;
    $('camAddr').textContent = active.cam[4] + (active.cam[5] ? `（${active.cam[5]}）` : '');
  }

  function addHistory(cam) {
    history.unshift({ id: C.camId(cam), cam, time: new Date() });
    history.length = Math.min(history.length, 20);
  }

  function onErr(e) {
    if (e.code === 1) {
      showBanner('沒有定位權限：iPhone「設定 → 隱私權與安全性 → 定位服務 → Safari 網站」改成「使用 App 期間」，再重新開始。');
    } else {
      $('gps').textContent = 'GPS 訊號弱，等待中…';
    }
  }

  async function keepAwake() {
    try {
      if ('wakeLock' in navigator) wakeLock = await navigator.wakeLock.request('screen');
    } catch (e) { wakeLock = null; }
  }

  function start() {
    unlockAudio();
    if (!navigator.geolocation) { alert('這支手機的瀏覽器不支援定位'); return; }
    $('start').classList.add('hidden');
    $('main').classList.remove('hidden');
    renderData();
    keepAwake();
    watchId = navigator.geolocation.watchPosition(onPos, onErr, { enableHighAccuracy: true, maximumAge: 0, timeout: 20000 });
  }

  function stop() {
    if (watchId != null) navigator.geolocation.clearWatch(watchId);
    watchId = null; active = null; prev = null; anchor = null;
    if (wakeLock) { wakeLock.release().catch(() => {}); wakeLock = null; }
    $('main').classList.add('hidden');
    $('start').classList.remove('hidden');
  }

  let hiddenAt = 0;
  document.addEventListener('visibilitychange', () => {
    if (document.visibilityState === 'hidden') { hiddenAt = Date.now(); return; }
    if (watchId != null) { keepAwake(); if (ctx) ctx.resume(); }
    if (hiddenAt && Date.now() - hiddenAt > 6 * 3600e3) loadData(); // 隔很久回來就重抓資料
  });

  // ---------- 設定 ----------
  function saveSettings() { localStorage.setItem('scSettings', JSON.stringify(settings)); }
  function saveMuted() { localStorage.setItem('scMuted', JSON.stringify([...muted])); }

  function openSettings() {
    $('optSound').value = settings.sound;
    $('optUnder').value = settings.under;
    $('optMargin').value = String(settings.margin);
    $('optDir').checked = settings.dirFilter;
    $('optVol').value = settings.vol;
    renderHistory();
    $('settings').classList.remove('hidden');
  }

  function renderHistory() {
    const ul = $('history');
    ul.innerHTML = '';
    if (!history.length) ul.innerHTML = '<li class="muted">這次開車還沒有提醒</li>';
    for (const h of history) {
      const li = document.createElement('li');
      const span = document.createElement('span');
      span.textContent = `${h.time.toTimeString().slice(0, 5)} ${h.cam[4]}（速限 ${h.cam[2] || '?'}）`;
      li.appendChild(span);
      const b = document.createElement('button');
      b.textContent = muted.has(h.id) ? '已標記' : '不準';
      b.disabled = muted.has(h.id);
      b.onclick = () => { muted.add(h.id); saveMuted(); renderHistory(); };
      li.appendChild(b);
      ul.appendChild(li);
    }
    $('mutedCount').textContent = muted.size;
  }

  $('btnStart').onclick = start;
  $('btnStop').onclick = stop;
  $('btnSettings').onclick = openSettings;
  $('btnSettings0').onclick = () => { unlockAudio(); openSettings(); };
  $('btnClose').onclick = () => $('settings').classList.add('hidden');
  $('optSound').onchange = (e) => { settings.sound = e.target.value; saveSettings(); };
  $('optUnder').onchange = (e) => { settings.under = e.target.value; saveSettings(); };
  $('optMargin').onchange = (e) => { settings.margin = Number(e.target.value); saveSettings(); };
  $('optDir').onchange = (e) => { settings.dirFilter = e.target.checked; saveSettings(); };
  $('optVol').onchange = (e) => { settings.vol = Number(e.target.value); saveSettings(); };
  $('testNotice').onclick = () => { unlockAudio(); playAlert('notice', 60); };
  $('testOver').onclick = () => { unlockAudio(); playAlert('over', 60); };
  $('btnUnmute').onclick = () => { if (confirm('恢復全部標為不準的點？')) { muted.clear(); saveMuted(); renderHistory(); } };

  // ---------- 安裝 App 版：複製 AltStore／SideStore 來源網址 ----------
  $('srcUrl').onfocus = (e) => e.target.select();
  $('btnCopySrc').onclick = async () => {
    const input = $('srcUrl');
    let ok = false;
    try { await navigator.clipboard.writeText(input.value); ok = true; } catch (e) {
      input.focus(); input.setSelectionRange(0, input.value.length);
      try { ok = document.execCommand('copy'); } catch (e2) { ok = false; }
    }
    $('btnCopySrc').textContent = ok ? '已複製' : '請長按網址複製';
    setTimeout(() => { $('btnCopySrc').textContent = '複製'; }, 2500);
  };

  if ('serviceWorker' in navigator) navigator.serviceWorker.register('sw.js').catch(() => {});
  loadData();
})();
