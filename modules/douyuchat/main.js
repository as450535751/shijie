"use strict";

// 斗鱼直播源：
// 分类 -> m.douyu.com/api/cate/list
// 房间 -> www.douyu.com/gapi/rkc/directory/mixList/{一级或二级}/{page}
// 播放 -> websec/getEncryption 取签名材料，MD5 链算 auth，POST getH5PlayV1

const DOUYU_ORIGIN = "https://www.douyu.com/";
const UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36";
const siteName = "斗鱼直播";

function toStr(value) {
  return value === undefined || value === null ? "" : String(value);
}

function md5hex(text) {
  return host.hexEncode(host.md5(host.utf8Encode(text)));
}

function genDid() {
  return host.hexEncode(host.randomBytes(16));
}

function dyHeaders(referer, did) {
  const h = {
    "Accept": "application/json, text/plain, */*",
    "Origin": "https://www.douyu.com",
    "Referer": referer,
    "User-Agent": UA,
    "Cookie": "dy_did=" + did + "; acf_did=" + did,
  };
  const ck = accountCookie();
  if (ck !== "") h.Cookie = h.Cookie + "; " + ck;
  return h;
}

// 以二进制取回，gzip 则解压，再解码为 UTF-8 文本。
function rawText(method, url, headers, body, timeoutMs) {
  const options = {
    url: url,
    method: method,
    headers: headers || {},
    binary: true,
    timeoutMs: timeoutMs || 12000,
    followRedirects: true,
    limit: 8 * 1024 * 1024,
  };
  if (body !== undefined && body !== null) options.body = body;
  const response = host.fetch(options);
  let bytes = response.body;
  if (bytes && bytes.length >= 2 && bytes[0] === 0x1f && bytes[1] === 0x8b) {
    bytes = host.gunzip(bytes);
  }
  return host.utf8Decode(bytes);
}

function getJson(url, headers, timeoutMs) {
  return JSON.parse(rawText("GET", url, headers, null, timeoutMs));
}

function liveCategories() {
  const json = getJson("https://m.douyu.com/api/cate/list", { "User-Agent": UA, "Referer": DOUYU_ORIGIN });
  const data = json && json.data;
  if (!data || !Array.isArray(data.cate1Info) || !Array.isArray(data.cate2Info)) {
    throw new Error(siteName + "分类响应格式无效");
  }
  const items = [{ id: "all", name: "全部直播" }];
  const parents = new Map();
  for (const item of data.cate1Info.slice().sort(function (a, b) { return Number(a.cate1Id) - Number(b.cate1Id); })) {
    const id = toStr(item.cate1Id);
    const name = toStr(item.cate1Name).trim();
    if (!/^[1-9]\d*$/.test(id) || !name || parents.has(id)) continue;
    const category = { id: "p" + id, name: name, children: [] };
    parents.set(id, category);
    items.push(category);
  }
  const seen = new Set();
  for (const item of data.cate2Info || []) {
    const id = toStr(item.cate2Id);
    const name = toStr(item.cate2Name).trim();
    if (!/^[1-9]\d*$/.test(id) || !name || seen.has(id)) continue;
    seen.add(id);
    const category = { id: id, name: name, icon: toStr(item.icon || item.smallIcon || item.pic) };
    const parent = parents.get(toStr(item.cate1Id));
    (parent ? parent.children : items).push(category);
  }
  return items;
}

function douyuDirectory(category) {
  const id = toStr(category && typeof category === "object" ? category.id : category).trim();
  if (id === "" || id === "all") return "0_0";
  if (/^p[1-9]\d*$/.test(id)) return "1_" + id.slice(1);
  return /^[1-9]\d*$/.test(id) ? "2_" + id : "";
}

function fetchDouyuRoomsPage(directory, page) {
  const base = DOUYU_ORIGIN + "gapi/rkc/directory/";
  const headers = { "User-Agent": UA, "Referer": DOUYU_ORIGIN };
  let data;
  try {
    const json = getJson(base + "mixList/" + directory + "/" + page, headers);
    data = json && json.data;
    if (!data || !Array.isArray(data.rl)) throw new Error(siteName + "分类响应格式无效");
  } catch (error) {
    const json = getJson(base + directory + "/" + page + "?limit=30", headers);
    data = json && json.data;
    if (!data || !Array.isArray(data.rl)) throw error;
  }
  return { list: data.rl, pageCount: Number(data.pgcnt) || 0 };
}

function liveRooms(category) {
  const directory = douyuDirectory(category);
  if (!directory) return [];
  const cacheKey = "douyuchat:rooms:" + directory;
  const cached = host.cacheGet(cacheKey);
  if (cached) {
    try { return JSON.parse(cached); } catch (error) { /* 缓存损坏则忽略 */ }
  }
  const maxPages = 4;
  const out = [];
  const seen = {};
  let pageCount = 0;
  for (let page = 1; page <= maxPages; page++) {
    let pageData = null;
    for (let attempt = 0; attempt < 2; attempt++) {
      try {
        pageData = fetchDouyuRoomsPage(directory, page);
        if (pageData.list.length) break;
      } catch (error) {
        pageData = null;
      }
      host.sleep(120);
    }
    if (!pageData) break;
    const list = pageData.list;
    if (!list.length) break;
    pageCount = pageData.pageCount || pageCount;
    for (let i = 0; i < list.length; i++) {
      const room = list[i] || {};
      if (room.type !== undefined && room.type !== null && Number(room.type) !== 1) continue;
      const id = toStr(room.rid).replace(/[^0-9]/g, "");
      if (!id || seen[id]) continue;
      seen[id] = 1;
      const name = toStr(room.rn) || toStr(room.nn) || ("房间" + id);
      let logo = toStr(room.rs16) || toStr(room.rs1) || "";
      if (logo.indexOf("//") === 0) logo = "https:" + logo;
      out.push({ id: id, name: name, logo: logo });
    }
    if (pageCount && page >= pageCount) break;
    if (out.length >= 300) break;
    if (page < maxPages) host.sleep(90);
  }
  if (out.length) host.cacheSet(cacheKey, JSON.stringify(out), 3 * 60 * 1000);
  return out;
}

// 取签名并 POST getH5PlayV1，返回 { data, referer }；rate 为清晰度档位（0 原画）
function dyPlayData(id, rate) {
  const did = genDid();
  const encJson = getJson(
    "https://www.douyu.com/wgapi/livenc/liveweb/websec/getEncryption?did=" + did,
    dyHeaders(DOUYU_ORIGIN, did)
  );
  const enc = (encJson && encJson.data) || null;
  if (!enc || !enc.key || !enc.rand_str || !enc.enc_data) {
    throw new Error("斗鱼签名参数获取失败");
  }
  const ts = Math.floor(Date.now() / 1000);
  const suffix = Number(enc.is_special) === 1 ? "" : (id + String(ts));
  let secret = toStr(enc.rand_str);
  const times = Number(enc.enc_time) || 0;
  for (let i = 0; i < times; i++) secret = md5hex(secret + toStr(enc.key));
  const auth = md5hex(secret + toStr(enc.key) + suffix);
  const rateValue = toStr(rate).replace(/[^0-9]/g, "") || "0";
  const form = "enc_data=" + encodeURIComponent(toStr(enc.enc_data)) +
    "&tt=" + String(ts) +
    "&did=" + encodeURIComponent(did) +
    "&auth=" + auth +
    "&cdn=&rate=" + rateValue + "&hevc=0&fa=0&ive=0&ver=Douyu_new&iar=0";
  const referer = "https://www.douyu.com/" + id;
  const headers = dyHeaders(referer, did);
  headers["Content-Type"] = "application/x-www-form-urlencoded";
  const playJson = JSON.parse(
    rawText("POST", "https://www.douyu.com/lapi/live/getH5PlayV1/" + id, headers, form, 15000)
  );
  const code = Number(playJson.error !== undefined ? playJson.error : playJson.code);
  if (code && code !== 0) throw new Error("斗鱼取流失败：" + toStr(playJson.msg));
  return { data: playJson.data || {}, referer: referer };
}

function dyMediaOf(play) {
  const data = play.data || {};
  let url = toStr(data.rtmp_live).trim();
  if (url.indexOf("http") !== 0) {
    const base = toStr(data.rtmp_url).trim();
    if (base && url) url = base.replace(/\/+$/, "") + "/" + url.replace(/^\/+/, "");
  }
  if (!url) throw new Error("斗鱼未返回可播放地址");
  if (url.indexOf("expire=300") >= 0 && url.indexOf("fcdn=ws") >= 0) url += "&expire=0";
  return { url: url, referer: play.referer, userAgent: UA };
}

function liveMedia(room) {
  const id = toStr(room && room.id).replace(/[^0-9]/g, "");
  if (!id) throw new Error("无效的斗鱼直播间");
  const media = dyMediaOf(dyPlayData(id, "0"));
  // 斗鱼弹幕：宿主走 douyu-stt 二进制协议，subscribe 传房间 rid
  media.chat = { protocol: "douyu-stt", url: "wss://danmuproxy.douyu.com:8506/", subscribe: id };
  return media;
}


// ===================== 目录分页 / 搜索 / 状态 / 清晰度 =====================
function douyuRoomOf(room) {
  if (room.type !== undefined && room.type !== null && Number(room.type) !== 1) return null;
  const id = toStr(room.rid).replace(/[^0-9]/g, "");
  if (!id) return null;
  const name = toStr(room.rn) || toStr(room.nn) || ("房间" + id);
  const out = { id: id, name: name };
  let logo = toStr(room.rs16) || toStr(room.rs1) || "";
  if (logo.indexOf("//") === 0) logo = "https:" + logo;
  if (logo) out.logo = logo;
  if (room.nn) out.nick = toStr(room.nn);
  const heat = Number(room.ol) || 0;
  if (heat > 0) out.watching = heat;
  if (room.cid2name) out.area = toStr(room.cid2name);
  out.liveStatus = true;
  return out;
}

function liveRecommendRooms(page, pageSize, cursor) {
  return liveRoomsPage("all", page, pageSize, cursor);
}

function liveRoomsPage(category, page, pageSize, cursor) {
  const directory = douyuDirectory(category);
  if (!directory) return { rooms: [], hasMore: false };
  const p = Math.max(1, Math.floor(Number(page)) || 1);
  const data = fetchDouyuRoomsPage(directory, p);
  const list = data.list || [];
  const rooms = [];
  const seen = {};
  for (let i = 0; i < list.length; i++) {
    const room = douyuRoomOf(list[i] || {});
    if (!room || seen[room.id]) continue;
    seen[room.id] = 1;
    rooms.push(room);
  }
  const pageCount = Number(data.pageCount) || 0;
  const hasMore = list.length > 0 && (pageCount === 0 || p < pageCount);
  return { rooms: rooms, hasMore: hasMore };
}

function parseHot(value) {
  let text = toStr(value).trim();
  if (!text) return 0;
  let mul = 1;
  if (text.indexOf("万") >= 0) { mul = 10000; text = text.replace("万", ""); }
  else if (text.indexOf("亿") >= 0) { mul = 100000000; text = text.replace("亿", ""); }
  const num = parseFloat(text);
  return isNaN(num) ? 0 : Math.round(num * mul);
}

function douyuSearchData(keyword, page, pageSize) {
  const kw = toStr(keyword).trim();
  if (kw === "") return null;
  const p = Math.max(1, Number(page) || 1);
  const size = Math.min(100, Math.max(1, Number(pageSize) || 20));
  const url = "https://www.douyu.com/japi/search/api/searchShow?kw=" + encodeURIComponent(kw) +
    "&page=" + p + "&pageSize=" + size;
  let json;
  try {
    json = getJson(url, dyHeaders(DOUYU_ORIGIN, genDid()));
  } catch (error) {
    return null;
  }
  if (!json || Number(json.error || 0) !== 0) return null;
  const data = json.data || {};
  return { list: data.relateShow || [], total: Number(data.total) || 0, page: p, size: size };
}

function liveSearchRooms(keyword, page, pageSize, cursor) {
  const result = douyuSearchData(keyword, page, pageSize);
  if (result === null) return null;
  const rooms = [];
  const seen = {};
  for (let i = 0; i < result.list.length; i++) {
    const it = result.list[i] || {};
    const id = toStr(it.rid).replace(/[^0-9]/g, "");
    if (!id || seen[id]) continue;
    seen[id] = 1;
    const room = { id: id, name: toStr(it.roomName) || toStr(it.nickName) || ("房间" + id) };
    let logo = toStr(it.roomSrc);
    if (logo.indexOf("//") === 0) logo = "https:" + logo;
    if (logo) room.logo = logo;
    if (it.nickName) room.nick = toStr(it.nickName);
    if (it.avatar) room.avatar = toStr(it.avatar);
    if (it.cateName) room.area = toStr(it.cateName);
    const hot = parseHot(it.hot);
    if (hot > 0) room.popularity = hot;
    if (it.isLive !== undefined) room.liveStatus = Number(it.isLive) === 1;
    rooms.push(room);
  }
  const hasMore = result.total > 0 ? result.page * result.size < result.total : result.list.length >= result.size;
  return { rooms: rooms, hasMore: hasMore };
}

function liveSearchAnchors(keyword, page, pageSize, cursor) {
  const result = douyuSearchData(keyword, page, pageSize);
  if (result === null) return null;
  const anchors = [];
  const seen = {};
  for (let i = 0; i < result.list.length; i++) {
    const it = result.list[i] || {};
    const roomId = toStr(it.rid).replace(/[^0-9]/g, "");
    if (!roomId || seen[roomId]) continue;
    seen[roomId] = 1;
    const uid = toStr(it.algorithm && it.algorithm._to_uid);
    anchors.push({
      id: uid || toStr(it.nickName) || roomId,
      name: toStr(it.nickName) || toStr(it.roomName) || ("主播" + roomId),
      avatar: toStr(it.avatar),
      roomId: roomId,
    });
  }
  const hasMore = result.total > 0 ? result.page * result.size < result.total : result.list.length >= result.size;
  return { anchors: anchors, hasMore: hasMore };
}

function liveStatus(room) {
  const id = toStr(room && room.id).replace(/[^0-9]/g, "");
  if (!id) throw new Error("无效的斗鱼直播间");
  const json = getJson("https://www.douyu.com/betard/" + id, dyHeaders("https://www.douyu.com/" + id, genDid()));
  const info = (json && json.room) || null;
  if (!info) return null;
  const show = Number(info.show_status);
  if (isNaN(show)) return null;
  return show === 1;
}

function liveQualities(room) {
  const id = toStr(room && room.id).replace(/[^0-9]/g, "");
  if (!id) throw new Error("无效的斗鱼直播间");
  const play = dyPlayData(id, "0");
  const mult = (play.data && play.data.multirates) || [];
  const out = [];
  const seen = {};
  for (let i = 0; i < mult.length; i++) {
    const item = mult[i] || {};
    const rate = Number(item.rate) || 0;
    if (seen[rate]) continue;
    seen[rate] = 1;
    out.push({ id: String(rate), label: toStr(item.name) || ("档位" + rate), rank: Number(item.bit) || rate });
  }
  out.sort(function (x, y) { return y.rank - x.rank; });
  return out.length ? out : [{ id: "0", label: "原画", rank: 0 }];
}

function liveMediaByQuality(room, quality) {
  const id = toStr(room && room.id).replace(/[^0-9]/g, "");
  if (!id) throw new Error("无效的斗鱼直播间");
  return dyMediaOf(dyPlayData(id, toStr(quality)));
}

function liveMediaForRecovery(room, quality) {
  return liveMediaByQuality(room, quality);
}

// ===================== 登录（account 能力）=====================
// 登录后可解锁更高清晰度：凭据只存模块私有状态，状态查询不回显原文。
// 说明：不同平台 Cookie 名称各异，这里统一按「浏览器整段 Cookie」保存，
// 请求列表/播放接口时整体带上，平台按自己的字段识别。
const LOGIN_KEY = "account";

function loadAccount() {
  const raw = host.loadState(LOGIN_KEY);
  if (!raw) return {};
  try {
    const p = JSON.parse(raw);
    return p && typeof p === "object" ? p : {};
  } catch (e) { return {}; }
}
function accountCookie() {
  const a = loadAccount();
  return String(a.cookie || "");
}
function saveAccount(cookie, name) {
  host.saveState(LOGIN_KEY, JSON.stringify({ cookie: String(cookie || ""), name: String(name || ""), at: Date.now() }));
}
function clearAccount() { host.saveState(LOGIN_KEY, ""); }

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
    rows.push({ type: "label", name: "未登录：仅能看基础清晰度。" });
    rows.push({ type: "label", name: "在浏览器登录该站后，F12 → Network → 任一请求 → 复制 Cookie 整段粘贴到下面。" });
    rows.push({ type: "password", key: "cookie", name: "粘贴 Cookie" });
    rows.push({ type: "button", name: "保存登录", action: "login" });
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

function account(command, payload) {
  const name = String(command || "").trim();
  const input = payload && typeof payload === "object" ? payload : {};
  if (name === "status") return accountStatus();
  if (name === "login") {
    const cookie = String(input.cookie || input.account || "").trim();
    if (cookie === "") throw new Error("请粘贴 Cookie");
    // 保存即生效；若 Cookie 无效，播放会退回基础清晰度，不阻塞使用
    saveAccount(cookie, "已保存");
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
