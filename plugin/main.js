// 美的取暖器 · 岛仔状态页
//
// 两种画面：
//   未登录 → 手机号 / 密码 / 登录按钮
//   已登录 → 模式、温度、摇头、电源
//
// 宿主能力：只读来源 GET /state；用户点按后由宿主代发 POST 到授权的本机端点。

var ACCENT = '#E09A4E';
var INK = '#1F1F22';
var MUTED = '#3C3C439E';
var DIM = '#3C3C4366';
var OFF_BG = '#78788033';
var OFF_INK = '#3C3C439E';
var SEG_BG = '#7878801A';
var PILL_ON = '#FFFFFFD9';
var CARD = '#FFFFFF';

var MODES = [[8, '速热'], [2, '节能'], [17, '安睡']];
var ANGLES = [0, 40, 90];

function pickSource(input) {
  if (input && input.source) return input.source;
  if (input && input.sources && input.sources['default']) return input.sources['default'];
  return null;
}

function parse(input) {
  var src = pickSource(input);
  if (!src) return { status: 'unconfigured' };
  if (src.status !== 'ready') return { status: src.status || 'offline' };
  try {
    var data = JSON.parse(src.text || '{}');
    if (!data || data.ok !== true) return { status: 'offline', error: (data && data.error) || '' };
    return { status: 'ready', data: data };
  } catch (e) {
    return { status: 'offline', error: '返回内容无法解析' };
  }
}

function clamp(v, lo, hi) { return Math.max(lo, Math.min(hi, v)); }

function txt(nodes, s, x, y, size, fill, align, extra) {
  var node = { text: String(s), at: [x, y], size: size, fill: fill };
  if (align) node.align = align;
  if (extra) for (var k in extra) node[k] = extra[k];
  nodes.push(node);
}

function panel(nodes, x, y, w, h, fill, r, hit, hint) {
  var node = { rect: [x, y, w, h], r: r, fill: fill };
  if (hit) { node.hit = { action: hit }; if (hint) node.hover = { hint: hint }; }
  nodes.push(node);
}

// ---------------------------------------------------------------- 未登录
var FIELD_BG = '#58585C';

function loginCanvas(msg) {
  var nodes = [];
  panel(nodes, 0, 0, 387, 300, CARD, 18);
  txt(nodes, '登录美的账号', 24, 34, 18, INK);
  txt(nodes, '账号仅保存在本机，不会上传', 24, 58, 12, MUTED);

  txt(nodes, '美的账号', 24, 92, 13, MUTED);
  panel(nodes, 24, 100, 339, 44, FIELD_BG, 12);
  txt(nodes, '登陆密码', 24, 164, 13, MUTED);
  panel(nodes, 24, 172, 339, 44, FIELD_BG, 12);

  panel(nodes, 24, 232, 339, 48, ACCENT, 16, 'login', '登录并连接取暖器');
  txt(nodes, '登录', 193, 261, 16, '#FFFFFF', 'center');

  if (msg) txt(nodes, msg, 193, 292, 11, DIM, 'center');
  return { height: 300, nodes: nodes };
}

// ---------------------------------------------------------------- 已登录
function seg(nodes, mode) {
  var x0 = 18, y = 12, w = 353, h = 40;
  panel(nodes, x0, y, w, h, SEG_BG, 20);
  var inner = 3, pw = (w - inner * 2 - 4) / 3;
  for (var i = 0; i < 3; i++) {
    var id = MODES[i][0], label = MODES[i][1];
    var px = x0 + inner + i * (pw + 2);
    var on = mode === id;
    if (on) panel(nodes, px, y + inner, pw, h - inner * 2, PILL_ON, (h - inner * 2) / 2, 'mode_' + id, '切换到' + label);
    else panel(nodes, px, y + inner, pw, h - inner * 2, '#00000000', (h - inner * 2) / 2, 'mode_' + id, '切换到' + label);
    txt(nodes, label, px + pw / 2, y + 26, 14, on ? ACCENT : MUTED, 'center');
  }
}

function tempRow(nodes, target, current) {
  panel(nodes, 26, 68, 40, 40, '#FFFFFF99', 20, 'temp_down', '降低温度');
  txt(nodes, '−', 46, 96, 24, INK, 'center');
  txt(nodes, String(target), 193, 104, 46, INK, 'center');
  txt(nodes, '°C', 244, 104, 15, MUTED);
  panel(nodes, 321, 68, 40, 40, '#FFFFFF99', 20, 'temp_up', '升高温度');
  txt(nodes, '+', 341, 96, 22, INK, 'center');
  txt(nodes, '室温 ' + current + '°C', 193, 126, 12, DIM, 'center');
}

function tiltCard(nodes, on, angle) {
  panel(nodes, 12, 140, 363, 120, CARD, 18);
  txt(nodes, '摇头设置', 30, 168, 16, INK);
  txt(nodes, (on ? '摆动中' : (angle >= 0 ? angle + '°' : '')), 250, 168, 12, MUTED, 'right');

  var bx = 281, by = 150, bw = 80, bh = 30;
  panel(nodes, bx, by, bw, bh, on ? ACCENT : OFF_BG, 15, 'swing', on ? '关闭摇头' : '开启摇头');
  txt(nodes, on ? '摇头开' : '摇头关', bx + bw / 2, by + 20, 12, on ? '#FFFFFF' : OFF_INK, 'center');

  var w = 95, gap = 22, x = 28;
  for (var i = 0; i < 3; i++) {
    var a = ANGLES[i], px = x + i * (w + gap);
    var sel = !on && angle === a;
    panel(nodes, px, 196, w, 44, sel ? ACCENT : OFF_BG, 14, 'angle_' + a, '摇头 ' + a + '°');
    txt(nodes, a + '°', px + w / 2, 224, 15, sel ? '#FFFFFF' : OFF_INK, 'center');
  }
}

function powerStrip(nodes, on) {
  panel(nodes, 12, 272, 363, 48, on ? ACCENT : OFF_BG, 16, 'power', on ? '关闭取暖器' : '开启取暖器');
  txt(nodes, on ? '取暖器 开' : '取暖器 关', 193, 302, 15, on ? '#FFFFFF' : OFF_INK, 'center');
}

function controlCanvas(s, msg) {
  var nodes = [];
  panel(nodes, 0, 0, 387, 344, '#F2F3F6E6', 26);
  panel(nodes, 8, 8, 371, 328, '#FFFFFFB8', 22);
  seg(nodes, s.mode);
  tempRow(nodes, s.target, s.current);
  tiltCard(nodes, s.tilt, s.tiltAngle);
  powerStrip(nodes, s.power);
  if (msg) txt(nodes, msg, 193, 332, 11, DIM, 'center');
  panel(nodes, 300, 326, 74, 18, '#00000000', 9, 'logout', '退出登录');
  txt(nodes, '退出登录', 370, 339, 10, DIM, 'right');
  return { height: msg ? 348 : 340, nodes: nodes };
}

function offlineCanvas(text) {
  var nodes = [];
  panel(nodes, 0, 0, 387, 120, CARD, 18);
  txt(nodes, '美的取暖器', 24, 34, 16, INK);
  txt(nodes, text, 24, 70, 15, INK);
  txt(nodes, '确认本机桥接已启动（127.0.0.1:8730）', 24, 96, 12, MUTED);
  return { height: 120, nodes: nodes };
}

// ---------------------------------------------------------------- 输出
function buildStatus(p) {
  if (p.status !== 'ready') {
    return { state: p.status === 'unconfigured' ? 'idle' : 'offline', label: p.status === 'unconfigured' ? '待授权数据源' : '桥接未运行' };
  }
  var d = p.data;
  if (!d.loggedIn) {
    var pendingLabel = d.pending ? '正在登录…' : (d.loginError ? '登录失败' : '未登录');
    return {
      state: d.loginError ? 'error' : 'idle',
      label: pendingLabel,
      summary: d.loginError ? d.loginError : (d.pending ? '正在连接美的云，请稍候' : '填写美的账号与密码后登录'),
      fields: [
        { key: 'phone', label: '美的账号', max: 20 },
        { key: 'password', label: '登陆密码', max: 64 }
      ],
      actions: [{ id: 'login', label: '登录' }]
    };
  }
  var modeName = { 8: '速热', 2: '节能', 17: '安睡' }[d.mode] || '未知模式';
  return {
    state: d.power ? 'running' : 'paused',
    label: d.power ? '取暖器 运行中' : '取暖器 已关闭',
    summary: modeName + ' · 目标 ' + d.target + '°C · 室温 ' + d.current + '°C'
      + (d.tilt ? ' · 摇头 ' + d.tiltAngle + '°' : '')
  };
}

function refresh(input) {
  var p = parse(input || {});
  if (p.status !== 'ready') {
    return { status: buildStatus(p), canvas: offlineCanvas(p.status === 'unconfigured' ? '尚未授权数据源' : '桥接未运行') };
  }
  var d = p.data;
  if (!d.loggedIn) {
    var hint = d.loginError ? String(d.loginError).substring(0, 40) : (d.pending ? '正在登录，约 5~15 秒，请勿重复点击' : '');
    return { status: buildStatus(p), canvas: loginCanvas(hint) };
  }
  return { status: buildStatus(p), canvas: controlCanvas(d, '') };
}

function command(id, d, form) {
  if (id === 'power') return { key: 'heater', method: 'POST', body: { power: !d.power } };
  if (id === 'temp_up') return { key: 'heater', method: 'POST', body: { target: clamp(d.target + 1, 16, 40) } };
  if (id === 'temp_down') return { key: 'heater', method: 'POST', body: { target: clamp(d.target - 1, 16, 40) } };
  if (id === 'swing') return { key: 'heater', method: 'POST', body: { swing: !d.tilt } };
  if (id.indexOf('mode_') === 0) return { key: 'heater', method: 'POST', body: { mode: parseInt(id.substring(5), 10) } };
  if (id.indexOf('angle_') === 0) return { key: 'heater', method: 'POST', body: { angle: parseInt(id.substring(6), 10) } };
  if (id === 'logout') return { key: 'logout', method: 'POST', body: {} };
  if (id === 'login') {
    var phone = (form && form.phone || '').trim();
    var password = (form && form.password || '');
    if (!phone || !password) return { error: '请填写账号和密码' };
    return { key: 'login', method: 'POST', body: { phone: phone, password: password } };
  }
  return null;
}

function failText(lastWrite) {
  if (!lastWrite) return '';
  if (lastWrite.error) return String(lastWrite.error).substring(0, 40);
  var body = lastWrite.body;
  if (typeof body === 'string') {
    try { body = JSON.parse(body); } catch (e) { body = null; }
  }
  if (body && body.ok === false && body.error) return String(body.error).substring(0, 40);
  if (typeof lastWrite.status === 'number' && lastWrite.status >= 400) return '请求失败（HTTP ' + lastWrite.status + '）';
  return '';
}

function stateFromWrite(write) {
  var body = write && write.body;
  if (typeof body === 'string') {
    try { body = JSON.parse(body); } catch (e) { body = null; }
  }
  if (!body || body.ok !== true || body.loggedIn === false) return null;
  return {
    ok: true, loggedIn: true,
    power: body.power, mode: body.mode, target: body.target, current: body.current,
    tilt: body.tilt, tiltAngle: body.tiltAngle, tiltCurrent: body.tiltCurrent
  };
}

function predict(d, id) {
  var n = {
    ok: true, loggedIn: true,
    power: d.power, mode: d.mode, target: d.target, current: d.current,
    tilt: d.tilt, tiltAngle: d.tiltAngle, tiltCurrent: d.tiltCurrent
  };
  if (id === 'power') { n.power = !d.power; if (n.power) n.tiltAngle = 0; }
  else if (id === 'temp_up') n.target = clamp(d.target + 1, 16, 40);
  else if (id === 'temp_down') n.target = clamp(d.target - 1, 16, 40);
  else if (id === 'swing') n.tilt = !d.tilt;
  else if (id.indexOf('mode_') === 0) n.mode = parseInt(id.substring(5), 10);
  else if (id.indexOf('angle_') === 0) { n.tiltAngle = parseInt(id.substring(6), 10); n.tilt = false; }
  return n;
}

function action(input) {
  var p = parse(input || {});
  var d = p.status === 'ready' ? p.data : null;
  var actionInfo = (input && input.action) || {};
  var id = actionInfo.id || '';
  var form = actionInfo.form || {};
  var write = actionInfo.lastWrite;
  var message = failText(write);

  if (!d) {
    return { status: { state: 'error', label: '桥接未连接' }, canvas: offlineCanvas('桥接未运行') };
  }

  // 回执：宿主执行完请求后再调用一次，这里只更新画面，绝不能再发请求
  if (write) {
    if (id === 'logout') {
      return { status: { state: 'idle', label: '已退出登录' }, canvas: loginCanvas('已退出登录，请重新登录') };
    }
    if (id === 'login') {
      return { status: { state: 'succeeded', label: '正在登录…' }, canvas: loginCanvas(message || '正在登录，约 5~15 秒，请勿重复点击') };
    }
    var fresh = stateFromWrite(write);
    if (fresh) {
      return { status: buildStatus({ status: 'ready', data: fresh }), canvas: controlCanvas(fresh, message) };
    }
    return { status: buildStatus(p), canvas: d.loggedIn ? controlCanvas(d, message) : loginCanvas(message) };
  }

  if (!d.loggedIn) {
    if (id !== 'login') {
      return { status: buildStatus(p), canvas: loginCanvas(message) };
    }
    var cmd = command(id, d, form);
    var status = buildStatus(p);
    status.state = cmd.error ? 'error' : 'succeeded';
    status.label = cmd.error || '正在登录…';
    if (cmd.error) {
      return { status: status, canvas: loginCanvas(cmd.error) };
    }
    return {
      status: status,
      canvas: loginCanvas('正在登录，约 5~15 秒，请勿重复点击'),
      request: { key: cmd.key, method: cmd.method, body: cmd.body }
    };
  }

  if (id === 'logout') {
    return {
      status: { state: 'idle', label: '正在退出…' },
      canvas: controlCanvas(d, '正在退出…'),
      request: { key: 'logout', method: 'POST', body: {} }
    };
  }

  var c = command(id, d, form);
  if (!c) return { status: buildStatus(p), canvas: controlCanvas(d, message) };
  // 立即用预测状态重绘，不必等 5 秒刷新
  var optimistic = predict(d, id);
  var label = id === 'power' ? (optimistic.power ? '已开启' : '已关闭') : '已发送';
  return {
    status: { state: 'succeeded', label: label },
    canvas: controlCanvas(optimistic, message),
    request: { key: c.key, method: c.method, body: c.body }
  };
}