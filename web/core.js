// 測速照相判斷邏輯（純函式，瀏覽器與 node 測試共用）
(function (root) {
  'use strict';
  const R = 6371000;
  const rad = (d) => (d * Math.PI) / 180;
  const deg = (r) => (r * 180) / Math.PI;

  function distance(lat1, lon1, lat2, lon2) {
    const dLat = rad(lat2 - lat1), dLon = rad(lon2 - lon1);
    const a = Math.sin(dLat / 2) ** 2 + Math.cos(rad(lat1)) * Math.cos(rad(lat2)) * Math.sin(dLon / 2) ** 2;
    return 2 * R * Math.asin(Math.sqrt(a));
  }

  function bearing(lat1, lon1, lat2, lon2) {
    const y = Math.sin(rad(lon2 - lon1)) * Math.cos(rad(lat2));
    const x = Math.cos(rad(lat1)) * Math.sin(rad(lat2)) - Math.sin(rad(lat1)) * Math.cos(rad(lat2)) * Math.cos(rad(lon2 - lon1));
    return (deg(Math.atan2(y, x)) + 360) % 360;
  }

  function angleDiff(a, b) {
    const d = Math.abs(a - b) % 360;
    return d > 180 ? 360 - d : d;
  }

  // 依時速決定多遠開始提醒：時速 × 8 公尺，介於 300～1000 公尺
  function alertDistance(kmh) {
    return Math.min(1000, Math.max(300, kmh * 8));
  }

  // cam = [lat, lon, 速限, 行車方向角度(-1=雙向/不明), 地址, 原始方向文字]
  function camId(cam) {
    return cam[0].toFixed(5) + ',' + cam[1].toFixed(5) + ',' + cam[3];
  }

  // 判斷一支照相機對目前位置是否「在前方、同方向」
  function evaluate(cam, pos, opts) {
    const d = distance(pos.lat, pos.lon, cam[0], cam[1]);
    const rel = angleDiff(bearing(pos.lat, pos.lon, cam[0], cam[1]), pos.heading);
    const along = d * Math.cos(rad(rel));
    const cross = Math.abs(d * Math.sin(rad(rel)));
    // 在前方，且橫向偏離不大（排除平行道路、旁邊的路）
    const ahead = along > -5 && cross <= 70 + 0.15 * Math.max(along, 0);
    // 有行車方向：差 80 度內；「南北／東西雙向」(cam[6]=0/90)：道路走向差 60 度內；完全不明：不過濾
    let dirOk = true;
    if (cam[3] >= 0) dirOk = angleDiff(cam[3], pos.heading) <= 80;
    else if (cam[6] != null && cam[6] >= 0) dirOk = Math.min(angleDiff(cam[6], pos.heading), angleDiff(cam[6] + 180, pos.heading)) <= 60;
    dirOk = !opts.dirFilter || dirOk;
    return { d, along, cross, ahead, dirOk };
  }

  // 找出前方最近、方向相符的照相機
  function findNext(cams, pos, opts) {
    const range = opts.range || 1200;
    const dLat = range / 111000, dLon = range / (111000 * Math.cos(rad(pos.lat)));
    let best = null;
    for (const cam of cams) {
      if (Math.abs(cam[0] - pos.lat) > dLat || Math.abs(cam[1] - pos.lon) > dLon) continue;
      if (opts.muted && opts.muted.has(camId(cam))) continue;
      const e = evaluate(cam, pos, opts);
      if (e.d > range || !e.ahead || !e.dirOk) continue;
      if (!best || e.along < best.along) best = Object.assign({ cam, id: camId(cam) }, e);
    }
    return best;
  }

  function isOver(kmh, limit, margin) {
    return limit > 0 && kmh > limit + (margin || 0);
  }

  const api = { distance, bearing, angleDiff, alertDistance, camId, evaluate, findNext, isOver };
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
  else root.SpeedCore = api;
})(this);
