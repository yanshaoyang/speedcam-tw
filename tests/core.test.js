const assert = require('node:assert');
const C = require('../web/core.js');
// 往北開，前方 500 公尺有照相機（同方向），對向車道有一支（拍南下），旁邊平行道路 250 公尺有一支
const pos = { lat: 25.0, lon: 121.5, heading: 0 };
const north = (m) => 25.0 + m / 111195;
const east = (m) => 121.5 + m / (111195 * Math.cos(25 * Math.PI / 180));
const same = [north(500), 121.5, 60, 0, '同方向', '南向北'];
const opposite = [north(300), 121.5, 60, 180, '對向', '北向南'];
const parallel = [north(400), east(250), 60, 0, '平行道路', '南向北'];
const behind = [north(-200), 121.5, 60, 0, '後方', '南向北'];
const both = [north(800), east(20), 50, -1, '雙向', '雙向'];
const opts = { dirFilter: true, muted: new Set(), range: 1200 };

let n = C.findNext([opposite, parallel, behind, both, same], pos, opts);
assert.strictEqual(n.cam[4], '同方向');
assert.ok(Math.abs(n.d - 500) < 2, n.d);
n = C.findNext([opposite, parallel, behind, both], pos, opts);
assert.strictEqual(n.cam[4], '雙向');
assert.strictEqual(C.findNext([opposite], pos, { ...opts, dirFilter: false }).cam[4], '對向');
assert.strictEqual(C.findNext([opposite, parallel, behind], pos, opts), null);
assert.strictEqual(C.findNext([same], pos, { ...opts, muted: new Set([C.camId(same)]) }), null);
// 彎道：行進方向偏 15 度仍在前方；照相機方向差 60 度仍算同方向，差 100 度不算
assert.ok(C.findNext([same], { ...pos, heading: 15 }, opts));
assert.ok(C.findNext([[same[0], same[1], 60, 60, '彎道', '']], pos, opts));
assert.strictEqual(C.findNext([[same[0], same[1], 60, 100, '轉角', '']], pos, opts), null);
// 南北雙向：往北開會提醒，往東開不會
const ns = [north(300), 121.5, 50, -1, '南北雙向', '南北雙向', 0];
assert.ok(C.findNext([ns], pos, opts));
assert.strictEqual(C.findNext([[25.0, east(300), 50, -1, '南北雙向路口', '南北雙向', 0]], { ...pos, heading: 90 }, opts), null);
assert.ok(C.findNext([[25.0, east(300), 50, -1, '東西雙向', '東西雙向', 90]], { ...pos, heading: 90 }, opts));
assert.strictEqual(C.alertDistance(30), 300);
assert.strictEqual(C.alertDistance(80), 640);
assert.strictEqual(C.alertDistance(130), 1000);
assert.ok(C.isOver(61, 60, 0) && !C.isOver(60, 60, 0) && !C.isOver(65, 60, 5) && !C.isOver(99, 0, 0));
assert.strictEqual(Math.round(C.bearing(25, 121.5, 25.01, 121.5)), 0);
assert.strictEqual(C.angleDiff(350, 10), 20);
console.log('core tests OK');
