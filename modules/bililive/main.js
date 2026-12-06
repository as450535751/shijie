// 哔哩哔哩直播 站源模块
// 每类内部多页拉取，合并去重后一次返回，供发现页本地搜索过滤。
"use strict";

const siteName = "哔哩哔哩直播";
const desktopUA =
  "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
  "(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36";
const LIVE_API = "https://api.live.bilibili.com";
const LIVE_REFERER = "https://live.bilibili.com/";

// 每个分类拉几页、每页多少条
const ROOM_PAGES = 5;
const ROOM_PAGE_SIZE = 30;

function liveGet(url) {
  const response = host.fetch({
    url: url,
    headers: { "User-Agent": desktopUA, Referer: LIVE_REFERER },
    timeoutMs: 12000,
    limit: 2 * 1024 * 1024,
    followRedirects: true,
    anyStatus: true,
  });
  const body = String(response.body || "");
  if (body === "") throw new Error(siteName + "接口无响应");
  const result = JSON.parse(body);
  if (Number(result.code) !== 0) throw new Error(siteName + "接口暂时不可用(" + result.code + ")");
  return result;
}

// ===================== 分类 =====================
const STATIC_PARENTS = [[2,"网游"],[3,"手游"],[6,"单机游戏"],[1,"娱乐"],[5,"电台"],[9,"虚拟主播"],[14,"聊天室"],[10,"生活"],[11,"知识"],[13,"赛事"],[15,"互动玩法"],[16,"购物"]];
function liveCategories() {
  const cacheKey = "cats-v4";
  const cached = host.cacheGet(cacheKey);
  if (cached) {
    try {
      const items = JSON.parse(String(cached));
      if (Array.isArray(items) && items.length > 1) return items;
    } catch (error) {
      host.log("哔哩哔哩直播分类缓存读取失败：" + error.message);
    }
  }
  const recommendation = { id: "rec", name: "推荐直播" };
  const parents = [];
  try {
    const result = liveGet(LIVE_API + "/room/v1/Area/getList?need_entrance=1&parent_id=0");
    const seen = new Set();
    for (const parent of result.data || []) {
      const parentId = String(parent.id || "");
      const name = String(parent.name || "").trim();
      if (!/^[1-9]\d*$/.test(parentId) || !name || seen.has(parentId)) continue;
      seen.add(parentId);
      const children = [];
      const seenChildren = new Set();
      for (const area of Array.isArray(parent.list) ? parent.list : []) {
        const areaId = String(area.id || "");
        const areaName = String(area.name || "").trim();
        if (!/^[1-9]\d*$/.test(areaId) || !areaName || seenChildren.has(areaId)) continue;
        seenChildren.add(areaId);
        const icon = String(area.pic || "").replace(/^\/\//, "https://");
        children.push({ id: "p" + parentId + ":" + areaId, name: areaName, icon: icon });
      }
      parents.push({ id: "p" + parentId, name: name, children: children });
    }
  } catch (error) {
    host.log("哔哩哔哩直播分类拉取失败：" + error.message);
  }
  if (!parents.length) {
    return [recommendation].concat(STATIC_PARENTS.map(function (parent) {
      return { id: "p" + parent[0], name: parent[1] };
    }));
  }
  const items = [recommendation].concat(parents);
  host.cacheSet(cacheKey, JSON.stringify(items), 12 * 3600 * 1000);
  return items;
}

function liveArea(category) {
  const match = /^p(\d+)(?::(\d+))?$/.exec(category);
  return match ? "parent_area_id=" + match[1] + "&area_id=" + (match[2] || "0") : "";
}

function areaRoomList(area, page, size) {
  const result = liveGet(LIVE_API + "/room/v1/Area/getRoomList?" + area +
    "&sort_type=online&page=" + page + "&page_size=" + size);
  if (!Array.isArray(result.data)) throw new Error(siteName + "分类列表格式无效");
  return result.data;
}

// ===================== 房间列表 =====================
function roomOf(item) {
  const id = String(item.roomid || item.room_id || "");
  if (!/^\d+$/.test(id)) return null;
  const name = String(item.title || "").trim();
  if (name === "") return null;
  const room = { id: id, name: name };
  const cover = String(item.cover || item.user_cover || item.system_cover || "");
  if (cover !== "") room.logo = cover;
  return room;
}

function fetchRecommend() {
  const out = [];
  const seen = {};
  for (let page = 1; page <= ROOM_PAGES; page++) {
    let result;
    try {
      result = liveGet(LIVE_API + "/room/v1/room/get_user_recommend?page=" + page + "&page_size=" + ROOM_PAGE_SIZE);
    } catch (error) {
      break;
    }
    const raw = result.data;
    const list = Array.isArray(raw) ? raw : (raw && raw.list) || [];
    if (list.length === 0) break;
    for (const item of list) {
      const room = roomOf(item);
      if (!room || seen[room.id]) continue;
      seen[room.id] = true;
      out.push(room);
    }
  }
  return out;
}

function fetchByArea(area) {
  const out = [];
  const seen = {};
  for (let page = 1; page <= ROOM_PAGES; page++) {
    let list;
    try {
      list = areaRoomList(area, page, ROOM_PAGE_SIZE);
    } catch (error) {
      break;
    }
    if (list.length === 0) break;
    for (const item of list) {
      const room = roomOf(item);
      if (!room || seen[room.id]) continue;
      seen[room.id] = true;
      out.push(room);
    }
  }
  return out;
}

function liveRooms(category) {
  const cat = String(category === null || category === undefined ? "" : category).trim();
  if (cat === "" || cat === "rec") return fetchRecommend();
  const area = liveArea(cat);
  if (area) return fetchByArea(area);
  return [];
}

// ===================== 播放（含清晰度 / 恢复）=====================
function playInfo(id, qn) {
  const cookie = accountCookie();
  const headers = { "User-Agent": desktopUA, Referer: LIVE_REFERER };
  if (cookie !== "") headers.Cookie = cookie;
  const q = /^\d+$/.test(String(qn || "")) ? String(qn) : "10000";
  const resp = host.fetch({
    url: LIVE_API + "/xlive/web-room/v2/index/getRoomPlayInfo?room_id=" + id +
      "&protocol=0,1&format=0,1,2&codec=0&qn=" + q + "&platform=web",
    headers: headers,
    timeoutMs: 12000,
    limit: 2 * 1024 * 1024,
    followRedirects: true,
    anyStatus: true,
  });
  const response = JSON.parse(String(resp.body || "{}"));
  if (Number(response.code) !== 0) throw new Error(siteName + "接口暂时不可用(" + response.code + ")");
  return response.data || {};
}

function buildMedia(data, id) {
  if (Number(data.live_status) !== 1) throw new Error(siteName + "直播间未开播");
  const playurl = data.playurl_info && data.playurl_info.playurl;
  const variants = [];
  const seen = new Set();
  for (const stream of (playurl ? playurl.stream : []) || []) {
    for (const format of stream.format || []) {
      for (const codec of format.codec || []) {
        for (const server of codec.url_info || []) {
          const url = String(server.host || "") + String(codec.base_url || "") + String(server.extra || "");
          if (!/^https?:\/\//i.test(url) || seen.has(url)) continue;
          seen.add(url);
          variants.push({ url: url });
        }
      }
    }
  }
  if (variants.length === 0) throw new Error(siteName + "暂无可用直播线路");
  return {
    url: variants[0].url,
    referer: LIVE_REFERER + id,
    userAgent: desktopUA,
    variants: variants.slice(1),
  };
}

function chatOf(id) {
  try {
    // 登录后带 Cookie 请求；匿名请求常被风控返回 -352，此时交给宿主侧 wbi 签名（见宿主需求文档）
    const headers = { "User-Agent": desktopUA, Referer: LIVE_REFERER };
    const ck = accountCookie();
    if (ck !== "") headers.Cookie = ck;
    const resp = host.fetch({
      url: LIVE_API + "/xlive/web-room/v1/index/getDanmuInfo?type=0&id=" + id,
      headers: headers, timeoutMs: 12000, limit: 512 * 1024, followRedirects: true, anyStatus: true,
    });
    const connection = JSON.parse(String(resp.body || "{}"));
    if (Number(connection.code) !== 0) return undefined;
    const config = connection.data || {};
    const server = (config.host_list || []).find(function (item) {
      return /^[a-z0-9.-]+\.bilibili\.com$/i.test(item.host) && Number(item.wss_port) > 0;
    });
    if (server && config.token) {
      return {
        protocol: "bilibili-v1",
        url: "wss://" + server.host + ":" + server.wss_port + "/sub",
        subscribe: JSON.stringify({ uid: 0, roomid: Number(id), protover: 1,
          platform: "web", type: 2, key: config.token }),
      };
    }
  } catch (error) {
    // 允许看视频但拒绝游客弹幕时忽略
  }
  return undefined;
}

function liveMedia(room) {
  const id = String(room && room.id || "");
  if (!/^\d+$/.test(id)) throw new Error(siteName + "直播间标识无效");
  const media = buildMedia(playInfo(id, "10000"), id);
  media.chat = chatOf(id);
  return media;
}

function liveQualities(room) {
  const id = String(room && room.id || "");
  if (!/^\d+$/.test(id)) throw new Error(siteName + "直播间标识无效");
  const data = playInfo(id, "10000");
  const p = (data.playurl_info || {}).playurl || {};
  const desc = p.g_qn_desc || [];
  const accept = new Set();
  for (const s of p.stream || []) for (const f of s.format || []) for (const c of f.codec || []) {
    for (const q of c.accept_qn || []) accept.add(Number(q));
  }
  const list = [];
  for (const d of desc) {
    const qn = Number(d.qn);
    if (accept.size > 0 && !accept.has(qn)) continue;
    list.push({ id: String(qn), label: String(d.desc || qn), rank: qn });
  }
  list.sort(function (a, b) { return b.rank - a.rank; });
  if (list.length === 0) throw new Error(siteName + "直播间未开播，暂无清晰度可切");
  return list;
}

function liveMediaByQuality(room, quality) {
  const id = String(room && room.id || "");
  if (!/^\d+$/.test(id)) throw new Error(siteName + "直播间标识无效");
  const media = buildMedia(playInfo(id, quality), id);
  media.chat = chatOf(id);
  return media;
}

function liveMediaForRecovery(room, quality) {
  return liveMediaByQuality(room, quality);
}

function liveStatus(room) {
  const id = String(room && room.id || "");
  if (!/^\d+$/.test(id)) throw new Error(siteName + "直播间标识无效");
  const resp = host.fetch({
    url: LIVE_API + "/room/v1/Room/get_info?room_id=" + id,
    headers: { "User-Agent": desktopUA, Referer: LIVE_REFERER },
    timeoutMs: 10000,
    limit: 512 * 1024,
    followRedirects: true,
    anyStatus: true,
  });
  const response = JSON.parse(String(resp.body || "{}"));
  if (Number(response.code) !== 0) throw new Error(siteName + "状态查询失败(" + response.code + ")");
  return Number((response.data || {}).live_status) === 1;
}

// ===================== 分页 / 搜索 / 推荐 =====================
function pageRooms(category, page, pageSize) {
  const cat = String(category === null || category === undefined ? "" : category).trim();
  const p = Math.max(1, Number(page) || 1);
  const size = Math.min(100, Math.max(1, Number(pageSize) || 40));
  const out = [];
  const seen = {};
  if (cat === "" || cat === "rec") {
    const result = liveGet(LIVE_API + "/room/v1/room/get_user_recommend?page=" + p + "&page_size=" + size);
    const raw = result.data;
    const list = Array.isArray(raw) ? raw : (raw && raw.list) || [];
    for (const item of list) { const r = roomOf(item); if (r && !seen[r.id]) { seen[r.id] = 1; out.push(r); } }
    return { rooms: out, hasMore: list.length >= size };
  }
  const area = liveArea(cat);
  if (!area) return { rooms: [], hasMore: false };
  const list = areaRoomList(area, p, size);
  for (const item of list) { const r = roomOf(item); if (r && !seen[r.id]) { seen[r.id] = 1; out.push(r); } }
  return { rooms: out, hasMore: list.length >= size };
}

function liveRoomsPage(category, page, pageSize, cursor) {
  return pageRooms(category, page, pageSize);
}
function liveRecommendRooms(page, pageSize, cursor) {
  return pageRooms("rec", page, pageSize);
}

function liveSearchRooms(keyword, page, pageSize, cursor) {
  const kw = String(keyword === null || keyword === undefined ? "" : keyword).trim();
  if (kw === "") return null;
  const p = Math.max(1, Number(page) || 1);
  const size = Math.min(50, Math.max(1, Number(pageSize) || 40));
  const cookie = accountCookie();
  const headers = { "User-Agent": desktopUA, Referer: "https://search.bilibili.com/" };
  if (cookie !== "") headers.Cookie = cookie;
  let resp;
  try {
    resp = host.fetch({
      url: "https://api.bilibili.com/x/web-interface/search/type?search_type=live&keyword=" +
        encodeURIComponent(kw) + "&page=" + p + "&page_size=" + size,
      headers: headers, timeoutMs: 12000, limit: 2 * 1024 * 1024, followRedirects: true, anyStatus: true,
    });
  } catch (error) { return null; }
  const body = String(resp.body || "");
  if (body.charAt(0) !== "{") return null; // 风控页 → 交宿主本地过滤
  let data;
  try { data = JSON.parse(body); } catch (error) { return null; }
  if (Number(data.code) !== 0) return null;
  const dd = data.data || {};
  const result = dd.result || {};
  let res = Array.isArray(result) ? result : (result.live_room || result.list || []);
  const rooms = [];
  const seen = {};
  for (const r of res) {
    const id = String(r.roomid || r.room_id || "");
    if (!/^\d+$/.test(id) || seen[id]) continue;
    seen[id] = 1;
    const room = { id: id, name: String(r.title || "").trim() };
    let cover = String(r.cover || r.user_cover || r.pic || "");
    if (cover.indexOf("//") === 0) cover = "https:" + cover;
    if (cover !== "") room.logo = cover;
    if (r.uname) room.nick = String(r.uname);
    if (r.online) room.watching = Number(r.online) || 0;
    const area = r.area_name || r.cate_name || (r.area && r.area.name) || "";
    if (area) room.area = String(area);
    rooms.push(room);
  }
  const totalPages = Number(dd.numPages) || 0;
  const hasMore = totalPages > 0 ? p < totalPages : rooms.length >= size;
  return { rooms: rooms, hasMore: hasMore };
}

function liveSearchAnchors(keyword, page, pageSize, cursor) {
  const r = liveSearchRooms(keyword, page, pageSize, cursor);
  if (r === null) return null;
  const seen = {};
  const anchors = [];
  for (const room of r.rooms) {
    const key = room.nick || room.id;
    if (seen[key]) continue;
    seen[key] = 1;
    anchors.push({ id: key, name: room.nick || room.name, roomId: room.id });
  }
  return { anchors: anchors, hasMore: r.hasMore };
}

// ===================== 登录（account 能力）=====================
// 登录后 liveMedia 带 Cookie，可解锁更高清晰度。
// 凭据只存模块私有状态（host.saveState），状态查询不回显原文。
const LOGIN_KEY = "account";

function loadAccount() {
  const raw = host.loadState(LOGIN_KEY);
  if (!raw) return {};
  try {
    const p = JSON.parse(raw);
    return p && typeof p === "object" ? p : {};
  } catch (e) { return {}; }
}
function saveAccount(cookie, name) {
  host.saveState(LOGIN_KEY, JSON.stringify({ cookie: String(cookie || ""), name: String(name || ""), at: Date.now() }));
}
function clearAccount() { host.saveState(LOGIN_KEY, ""); }
function accountCookie() {
  const a = loadAccount();
  return String(a.cookie || "");
}

// 从 Set-Cookie 响应头里拼出 SESSDATA 等关键项
function cookieFromResponse(headers) {
  if (!headers) return "";
  let raw = headers["set-cookie"] || headers["Set-Cookie"];
  if (!raw) return "";
  const list = Array.isArray(raw) ? raw : [raw];
  const keep = [];
  for (const item of list) {
    const first = String(item).split(";")[0].trim();
    if (/^(SESSDATA|bili_jct|DedeUserID|DedeUserID__ckMd5|sid)=/i.test(first)) keep.push(first);
  }
  return keep.join("; ");
}

// 用 nav 验证 Cookie 是否有效，成功返回用户名
function verifyCookie(cookie) {
  const r = host.fetch({
    url: "https://api.bilibili.com/x/web-interface/nav",
    headers: { "User-Agent": desktopUA, Referer: "https://live.bilibili.com/", Cookie: cookie },
    timeoutMs: 12000,
    limit: 512 * 1024,
    followRedirects: true,
    anyStatus: true,
  });
  const data = JSON.parse(String(r.body || "{}"));
  const d = data.data || {};
  return data.code === 0 && d.isLogin === true ? String(d.uname || "已登录") : "";
}

function qrGenerate() {
  const r = host.fetch({
    url: "https://passport.bilibili.com/x/passport-login/web/qrcode/generate?source=main-fe-header",
    headers: { "User-Agent": desktopUA, Referer: "https://www.bilibili.com/" },
    timeoutMs: 12000,
    limit: 512 * 1024,
    followRedirects: true,
    anyStatus: true,
  });
  const data = JSON.parse(String(r.body || "{}"));
  if (data.code !== 0 || !data.data) return null;
  return { url: String(data.data.url || ""), key: String(data.data.qrcode_key || "") };
}

function accountStatus() {
  const cookie = accountCookie();
  const info = loadAccount();
  const loggedIn = cookie !== "";
  const rows = [];
  if (loggedIn) {
    rows.push({ type: "label", name: "已登录：" + (info.name || "（凭据已保存）") });
    rows.push({ type: "label", name: "登录后播放会解锁更高清晰度" });
    rows.push({ type: "button", name: "退出登录", action: "logout" });
  } else {
    rows.push({ type: "label", name: "未登录：仅能看基础清晰度。扫码或粘贴 Cookie 后可解锁更高画质。" });
    const qr = qrGenerate();
    if (qr && qr.url !== "") {
      host.saveState("qrkey", qr.key);
      rows.push({ type: "qr", value: qr.url });
      rows.push({ type: "button", name: "我已扫码，点此完成登录", action: "qrcheck" });
    }
    rows.push({ type: "password", key: "cookie", name: "或粘贴 Cookie（含 SESSDATA）" });
    rows.push({ type: "button", name: "用 Cookie 登录", action: "login" });
  }
  return {
    loggedIn: loggedIn,
    guest: !loggedIn,
    account: "",
    name: loggedIn ? String(info.name || "已登录") : "",
    points: 0,
    ui: { rows: rows },
  };
}

function accountQrCheck() {
  const key = String(host.loadState("qrkey") || "");
  if (key === "") throw new Error("二维码已失效，请重新打开面板");
  const r = host.fetch({
    url: "https://passport.bilibili.com/x/passport-login/web/qrcode/poll?qrcode_key=" +
      encodeURIComponent(key) + "&source=main-fe-header",
    headers: { "User-Agent": desktopUA, Referer: "https://www.bilibili.com/" },
    timeoutMs: 12000,
    limit: 512 * 1024,
    followRedirects: true,
    anyStatus: true,
  });
  const data = JSON.parse(String(r.body || "{}"));
  const state = data.data ? Number(data.data.code) : -1;
  if (data.code !== 0) throw new Error("扫码校验失败，请重试");
  if (state === 86101) throw new Error("还没扫码，请用哔哩哔哩 App 扫描上面的二维码");
  if (state === 86090) throw new Error("已扫码，请在手机上点确认");
  if (state !== 0) throw new Error("二维码已过期，请重新打开面板");
  const cookie = cookieFromResponse(r.headers);
  if (cookie === "") throw new Error("登录成功但没取到 Cookie，请改用粘贴 Cookie");
  const who = verifyCookie(cookie);
  saveAccount(cookie, who || "已登录");
  host.saveState("qrkey", "");
  return accountStatus();
}

function account(command, payload) {
  const name = String(command || "").trim();
  const input = payload && typeof payload === "object" ? payload : {};
  if (name === "status") return accountStatus();
  if (name === "qrcheck") return accountQrCheck();
  if (name === "login") {
    const cookie = String(input.cookie || "").trim();
    if (cookie === "") throw new Error("请粘贴 Cookie");
    const who = verifyCookie(cookie);
    if (who === "") throw new Error("Cookie 无效或已过期，请重新获取");
    saveAccount(cookie, who);
    return accountStatus();
  }
  if (name === "logout") { clearAccount(); return accountStatus(); }
  throw new Error(siteName + "不支持的账号操作 " + name);
}

module.exports = {
  categories: liveCategories,
  catalogPage: function () { return { items: [], hasMore: false }; },
  detail: function () { throw new Error("请从直播频道打开"); },
  resolveMedia: function () { throw new Error("请从直播频道打开"); },
  liveCategories: liveCategories,
  liveRooms: liveRooms,
  liveMedia: liveMedia,
  account: account,
  liveRoomsPage: liveRoomsPage,
  liveRecommendRooms: liveRecommendRooms,
  liveSearchRooms: liveSearchRooms,
  liveSearchAnchors: liveSearchAnchors,
  liveStatus: liveStatus,
  liveQualities: liveQualities,
  liveMediaByQuality: liveMediaByQuality,
  liveMediaForRecovery: liveMediaForRecovery,
};
