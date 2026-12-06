"use strict";

// 分类与房间列表来自公开接口。播放线路优先 FLV，HLS 作为换源候补。

const HUYA_ORIGIN = "https://www.huya.com/";
const UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
const siteName = "虎牙直播";

function toStr(value) {
  return value === undefined || value === null ? "" : String(value);
}

function huyaHeaders() {
  const h = { "User-Agent": UA, "Referer": HUYA_ORIGIN, "Origin": "https://www.huya.com" };
  const ck = accountCookie();
  if (ck !== "") h.Cookie = ck;
  return h;
}

// 统一取文本：以二进制取回，若被 gzip 压缩则解压，再解码为 UTF-8。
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

const HUYA_GROUPS = [
  [1, "网游"],
  [2, "单机"],
  [8, "娱乐"],
  [3, "手游"]
];

function liveCategories() {
  const cacheKey = "huya:cats-v3";
  const cached = host.cacheGet(cacheKey);
  if (cached) {
    try {
      const items = JSON.parse(String(cached));
      if (Array.isArray(items) && items.length > 1) return items;
    } catch (error) {
      host.log("虎牙分类缓存解析失败：" + error.message);
    }
  }
  const items = [{ id: "all", name: "全部直播" }];
  let complete = true;
  for (let t = 0; t < HUYA_GROUPS.length; t++) {
    let data = [];
    try {
      const json = getJson(
        "https://live.cdn.huya.com/liveconfig/game/bussLive?bussType=" + HUYA_GROUPS[t][0],
        huyaHeaders()
      );
      if (!json || !Array.isArray(json.data)) throw new Error("分类响应格式无效");
      data = json.data;
    } catch (error) {
      complete = false;
      host.log("虎牙分类 " + HUYA_GROUPS[t][1] + " 拉取失败：" + error.message);
    }
    const children = [];
    const seen = new Set();
    for (let i = 0; i < data.length; i++) {
      const item = data[i] || {};
      const raw = item.gid && typeof item.gid === "object" ? toStr(item.gid.value).split(",")[0] : item.gid;
      const gid = typeof raw === "number" ? toStr(Math.trunc(raw)) : toStr(raw).trim();
      const name = toStr(item.gameFullName).trim();
      if (!/^[1-9]\d*$/.test(gid) || !name || seen.has(gid)) continue;
      seen.add(gid);
      children.push({ id: gid, name: name, icon: "https://huyaimg.msstatic.com/cdnimage/game/" + gid + "-MS.jpg" });
    }
    items.push({ id: "g" + HUYA_GROUPS[t][0], name: HUYA_GROUPS[t][1], children: children });
  }
  if (complete) host.cacheSet(cacheKey, JSON.stringify(items), 6 * 3600 * 1000);
  return items;
}

function fetchHuyaRoomsPage(gid, page) {
  const gameId = gid.charAt(0) === "g" ? "0" : gid;
  let json = getJson(
    "https://www.huya.com/cache.php?m=LiveList&do=getLiveListByPage&tagAll=0&gameId=" + gameId + "&page=" + page,
    huyaHeaders()
  );
  if (typeof json === "string") json = JSON.parse(json);
  const data = json && json.data;
  if (!data || !Array.isArray(data.datas)) throw new Error(siteName + "分类响应格式无效");
  const datas = gid.charAt(0) === "g" ? data.datas.filter(function (room) { return room && toStr(room.bussType) === gid.slice(1); }) : data.datas;
  return { datas: datas, rawCount: data.datas.length, totalPage: Number(data.totalPage) || 0 };
}

function liveRooms(category) {
  const gid = huyaGid(category);
  if (!gid) return [];
  const cacheKey = "huyalive:rooms:" + gid;
  const cached = host.cacheGet(cacheKey);
  if (cached) {
    try { return JSON.parse(cached); } catch (error) { /* 缓存损坏则忽略 */ }
  }
  const maxPages = 6;
  const out = [];
  const seen = {};
  let totalPage = 0;
  for (let page = 1; page <= maxPages; page++) {
    let pageData = null;
    for (let attempt = 0; attempt < 2; attempt++) {
      try {
        pageData = fetchHuyaRoomsPage(gid, page);
        if (pageData.rawCount) break;
      } catch (error) {
        pageData = null;
      }
      host.sleep(120);
    }
    if (!pageData) break;
    const datas = pageData.datas;
    if (!pageData.rawCount) break;
    totalPage = pageData.totalPage || totalPage;
    for (let i = 0; i < datas.length; i++) {
      const room = datas[i] || {};
      const id = huyaRoomKey(room.profileRoom);
      if (!id || seen[id]) continue;
      if (Number(room.isRoomPay) === 1) continue;
      seen[id] = 1;
      const name = toStr(room.introduction) || toStr(room.roomName) || toStr(room.nick) || ("房间" + id);
      let logo = toStr(room.screenshot);
      if (logo.indexOf("http://") === 0) logo = "https://" + logo.slice(7);
      out.push({ id: id, name: name, logo: logo });
    }
    if (totalPage && page >= totalPage) break;
    if (out.length >= 300) break;
    if (page < maxPages) host.sleep(90);
  }
  if (out.length) host.cacheSet(cacheKey, JSON.stringify(out), 3 * 60 * 1000);
  return out;
}


function huyaRoomKey(value) {
  const key = toStr(value).trim();
  const url = /^https?:\/\/(?:www\.|m\.)?huya\.com\/([a-z0-9_-]+)\/?(?:[?#][^\s]*)?$/i.exec(key);
  const id = url ? url[1] : key;
  return /^[a-z0-9_-]{1,64}$/i.test(id) && !/^0+$/.test(id) ? id : "";
}

function huyaNumberId(value) {
  const id = toStr(value).trim();
  return /^\d{1,20}$/.test(id) && !/^0+$/.test(id) ? id : "";
}

function huyaEnabled(value) {
  return value === true || toStr(value).toLowerCase() === "true" || Number(value) > 0;
}

function huyaCheckAccess(data) {
  const live = data.liveData || {};
  if (huyaEnabled(data.isRoomPay) || huyaEnabled(data.isPayRoom) || huyaEnabled(live.isRoomPay) ||
      huyaEnabled(data.isSecret) || huyaEnabled(live.isSecret) ||
      huyaEnabled(data.roomLimit) || huyaEnabled(live.roomLimit)) {
    throw new Error("此虎牙直播间需要通过虎牙官方页面访问");
  }
}

function huyaSnapshot(room) {
  let id = huyaRoomKey(room && room.id);
  if (!id) throw new Error("无效的虎牙直播间");
  if (!huyaNumberId(id)) {
    const html = rawText("GET", HUYA_ORIGIN + encodeURIComponent(id), huyaHeaders());
    const match = /\bvar\s+TT_ROOM_DATA\s*=\s*(\{[^\r\n]*\})\s*;/.exec(html);
    if (!match) throw new Error("虎牙房间页面未返回房间号");
    const details = JSON.parse(match[1]);
    huyaCheckAccess(details);
    id = huyaNumberId(details.profileRoom);
    if (!id) throw new Error("虎牙房间页面未返回房间号");
  }
  const json = getJson("https://mp.huya.com/cache.php?m=Live&do=profileRoom&roomid=" + id, huyaHeaders());
  if (!json || Number(json.status) !== 200 || !json.data || Array.isArray(json.data)) {
    throw new Error("虎牙房间接口未返回房间信息");
  }
  huyaCheckAccess(json.data);
  return json.data;
}

function huyaChatOf(data) {
  const stream = data.stream || {};
  const bases = stream.baseSteamInfoList || [];
  const channel = bases.find(function (base) { return base && huyaNumberId(base.lChannelId); });
  const uid = huyaNumberId(data.chTopId) || huyaNumberId(channel && channel.lChannelId) ||
    huyaNumberId(data.profileInfo && data.profileInfo.uid) || huyaNumberId(data.liveData && data.liveData.uid);
  return uid ? { protocol: "huya-tars", url: "wss://wsapi.huya.com", subscribe: uid } : undefined;
}

function liveMedia(room) {
  return liveMediaByQuality(room, "");
}


// ===================== 目录分页 / 搜索 / 状态 / 清晰度 =====================
function huyaGid(category) {
  const id = (category && typeof category === "object" ? toStr(category.id) : toStr(category)).trim();
  if (id === "" || id === "all") return "0";
  return /^(?:g[1238]|[1-9]\d*)$/.test(id) ? id : "";
}

function huyaRoomOf(room) {
  const id = huyaRoomKey(room && room.profileRoom);
  if (!id) return null;
  if (Number(room.isRoomPay) === 1) return null;
  const name = toStr(room.introduction) || toStr(room.roomName) || toStr(room.nick) || ("房间" + id);
  const out = { id: id, name: name };
  let logo = toStr(room.screenshot);
  if (logo.indexOf("http://") === 0) logo = "https://" + logo.slice(7);
  if (logo) out.logo = logo;
  if (room.nick) out.nick = toStr(room.nick);
  if (room.avatar180) out.avatar = toStr(room.avatar180);
  const heat = Number(room.totalCount) || 0;
  if (heat > 0) out.popularity = heat;
  if (room.gameFullName) out.area = toStr(room.gameFullName);
  out.liveStatus = true;
  return out;
}

function liveRecommendRooms(page, pageSize, cursor) {
  return liveRoomsPage("all", page, pageSize, cursor);
}

function liveRoomsPage(category, page, pageSize, cursor) {
  const gid = huyaGid(category);
  if (!gid) return { rooms: [], hasMore: false };
  const p = Math.max(1, Math.floor(Number(page)) || 1);
  const data = fetchHuyaRoomsPage(gid, p);
  const datas = data.datas || [];
  const rooms = [];
  const seen = {};
  for (let i = 0; i < datas.length; i++) {
    const room = huyaRoomOf(datas[i]);
    if (!room || seen[room.id]) continue;
    seen[room.id] = 1;
    rooms.push(room);
  }
  const totalPage = Number(data.totalPage) || 0;
  const hasMore = data.rawCount > 0 && (totalPage === 0 || p < totalPage);
  return { rooms: rooms, hasMore: hasMore };
}

// 搜索接口每次从 0 返回 rows 条，按 rows=p*size 取回后本地切出当前页
function huyaSearchDocs(keyword, page, pageSize) {
  const kw = toStr(keyword).trim();
  const p = Math.max(1, Number(page) || 1);
  const size = Math.min(100, Math.max(1, Number(pageSize) || 20));
  const rows = Math.min(200, p * size);
  const url = "https://search.cdn.huya.com/?m=Search&do=getSearchContent&q=" + encodeURIComponent(kw) +
    "&uid=0&v=4&typ=-5&livestate=0&rows=" + rows + "&start=0";
  const json = getJson(url, huyaHeaders());
  const block = (json && json.response && json.response["3"]) || {};
  const docs = Array.isArray(block.docs) ? block.docs : [];
  const numFound = Number(block.numFound) || docs.length;
  const from = (p - 1) * size;
  return { docs: docs.slice(from, from + size), numFound: numFound };
}

function huyaSearchRoomId(doc) {
  if (!doc || huyaEnabled(doc.isRoomPay)) return "";
  return huyaNumberId(doc.room_id) || huyaRoomKey(doc.game_privateHost);
}

function huyaSearchRoomOf(doc) {
  const id = huyaSearchRoomId(doc);
  if (!id) return null;
  const name = toStr(doc.game_introduction) || toStr(doc.game_roomName) || toStr(doc.game_nick) || ("房间" + id);
  const out = { id: id, name: name };
  let logo = toStr(doc.game_screenshot);
  if (logo.indexOf("http://") === 0) logo = "https://" + logo.slice(7);
  if (logo) out.logo = logo;
  if (doc.game_nick) out.nick = toStr(doc.game_nick);
  if (doc.game_imgUrl) out.avatar = toStr(doc.game_imgUrl);
  const heat = Number(doc.game_total_count) || 0;
  if (heat > 0) out.popularity = heat;
  if (doc.gameName) out.area = toStr(doc.gameName);
  out.liveStatus = true;
  return out;
}

function liveSearchRooms(keyword, page, pageSize, cursor) {
  const kw = toStr(keyword).trim();
  if (kw === "") return null;
  const p = Math.max(1, Number(page) || 1);
  const size = Math.min(100, Math.max(1, Number(pageSize) || 20));
  let result;
  try {
    result = huyaSearchDocs(kw, p, size);
  } catch (error) {
    return null;
  }
  if (!result || !result.docs.length) return { rooms: [], hasMore: false };
  const rooms = [];
  const seen = {};
  for (let i = 0; i < result.docs.length; i++) {
    const room = huyaSearchRoomOf(result.docs[i]);
    if (!room || seen[room.id]) continue;
    seen[room.id] = 1;
    rooms.push(room);
  }
  return { rooms: rooms, hasMore: p * size < result.numFound };
}

function liveSearchAnchors(keyword, page, pageSize, cursor) {
  const kw = toStr(keyword).trim();
  if (kw === "") return null;
  const p = Math.max(1, Number(page) || 1);
  const size = Math.min(100, Math.max(1, Number(pageSize) || 20));
  let result;
  try {
    result = huyaSearchDocs(kw, p, size);
  } catch (error) {
    return null;
  }
  if (!result || !result.docs.length) return { anchors: [], hasMore: false };
  const anchors = [];
  const seen = {};
  for (let i = 0; i < result.docs.length; i++) {
    const doc = result.docs[i] || {};
    const roomId = huyaSearchRoomId(doc);
    if (!roomId || seen[roomId]) continue;
    seen[roomId] = 1;
    anchors.push({
      id: toStr(doc.uid) || toStr(doc.game_nick) || roomId,
      name: toStr(doc.game_nick) || toStr(doc.game_introduction) || ("主播" + roomId),
      avatar: toStr(doc.game_imgUrl),
      roomId: roomId,
    });
  }
  return { anchors: anchors, hasMore: p * size < result.numFound };
}

function liveStatus(room) {
  const status = toStr(huyaSnapshot(room).liveStatus).toUpperCase();
  return status ? status === "ON" : null;
}

function huyaViewerUid() {
  const account = /(?:^|;\s*)yyuid=(\d+)(?=;|$)/.exec(accountCookie());
  if (account && huyaNumberId(account[1]) && Number.isSafeInteger(Number(account[1]))) return Number(account[1]);
  const key = "huyalive:anonymous-uid";
  const cached = Number(host.cacheGet(key));
  if (Number.isSafeInteger(cached) && cached > 0) return cached;
  const headers = {
    "User-Agent": UA, "Origin": "https://www.huya.com", "Referer": HUYA_ORIGIN,
    "Content-Type": "application/json", "Accept": "application/json",
  };
  const body = JSON.stringify({ appId: 5002, byPass: 3, context: "", version: "2.4", data: {} });
  const json = JSON.parse(rawText("POST", "https://udblgn.huya.com/web/anonymousLogin", headers, body, 6000));
  const uid = Number(json && json.data && json.data.uid);
  if (!Number.isSafeInteger(uid) || uid <= 0) throw new Error("虎牙未返回可用的游客会话");
  host.cacheSet(key, String(uid), 20 * 60 * 1000);
  return uid;
}

function huyaQuery(query) {
  const params = Object.create(null);
  for (const field of query.split("&")) {
    const equals = field.indexOf("=");
    if (equals > 0) params[field.slice(0, equals)] = decodeURIComponent(field.slice(equals + 1));
  }
  return params;
}

function huyaSign(query, streamName, uid, now, quality) {
  const wsTime = query.wsTime.toLowerCase();
  const ctype = query.ctype || "huya_webh5";
  const platform = query.t || "100";
  const seqid = uid + now;
  const low = uid >>> 0;
  const rotated = uid - low + (((low << 8) | (low >>> 24)) >>> 0);
  const mobile = platform === "103";
  const fm = query.fm.replace(/-/g, "+").replace(/_/g, "/");
  const template = host.utf8Decode(host.base64Decode(fm + "=".repeat((4 - fm.length % 4) % 4)));
  const parts = [String(mobile ? uid : rotated), streamName, host.hexEncode(host.md5(seqid + "|" + ctype + "|" + platform)), wsTime];
  if (!parts.every(function (_, index) { return template.indexOf("$" + index) >= 0; })) {
    throw new Error("虎牙播放参数模板格式无效");
  }
  const material = template.replace(/\$([0-3])/g, function (_, index) { return parts[Number(index)]; });
  delete query.fm;
  delete query.u;
  delete query.uid;
  delete query.uuid;
  query.wsSecret = host.hexEncode(host.md5(material));
  query.wsTime = wsTime;
  query.seqid = String(seqid);
  query.ctype = ctype;
  query.ver = "1";
  query.fs = query.fs || "bgct";
  query.t = platform;
  query.codec = query.codec || "264";
  if (quality) query.ratio = quality;
  if (mobile) {
    const ct = Math.floor((parseInt(wsTime, 16) + Math.random()) * 1000);
    query.uid = String(uid);
    query.uuid = String(Math.floor(((ct % 1e10 + Math.random()) * 1000) % 0xffffffff));
  } else {
    query.u = String(rotated);
  }
  return Object.keys(query).map(function (key) { return encodeURIComponent(key) + "=" + encodeURIComponent(query[key]); }).join("&");
}

function huyaCandidates(stream, kind) {
  const field = kind === "hls" ? "sHls" : "sFlv";
  const suffix = kind === "hls" ? "m3u8" : "flv";
  const lines = (stream[kind] && stream[kind].multiLine) || [];
  const urls = lines.map(function (line) { return { url: toStr(line && line.url), base: false }; });
  for (const item of stream.baseSteamInfoList || []) {
    const base = toStr(item && item[field + "Url"]).replace(/\/+$/, "");
    const name = toStr(item && item.sStreamName);
    const antiCode = toStr(item && item[field + "AntiCode"]).replace(/^\?/, "");
    if (!base || !/^[a-z0-9_-]+$/i.test(name) || !antiCode) continue;
    urls.push({ url: base + "/" + name + "." + suffix + "?" + antiCode, base: true });
  }
  return urls;
}

function huyaCollectUrls(stream, quality) {
  const direct = [];
  const templates = [];
  const seen = new Set();
  const now = Date.now();
  let viewer;
  let viewerError;
  const groups = [huyaCandidates(stream, "flv"), huyaCandidates(stream, "hls")];
  for (const group of groups) {
    for (const candidate of group) {
      const url = candidate.url.trim().replace(/^(?:http:)?\/\//i, "https://");
      const match = /^(https:\/\/(?:[a-z0-9-]+\.)+(?:huya\.com|msstatic\.com)\/[^?#]*\/([a-z0-9_-]+)\.(?:m3u8|flv))(?:\?([^#]*))?$/i.exec(url);
      if (!match) continue;
      try {
        const query = huyaQuery(match[3] || "");
        const wsTime = /^[0-9a-f]{1,12}$/i.test(toStr(query.wsTime)) ? parseInt(query.wsTime, 16) : 0;
        if (wsTime && now >= (wsTime + 300) * 1000) continue;
        if (!Object.prototype.hasOwnProperty.call(query, "fm")) {
          if (!quality || query.ratio === quality) {
            direct.push(url);
          } else if (candidate.base) {
            const fields = (match[3] || "").split("&").filter(function (field) { return field && !/^ratio=/.test(field); });
            fields.push("ratio=" + quality);
            direct.push(match[1] + "?" + fields.join("&"));
          }
          continue;
        }
        if (!query.fm || !wsTime) continue;
        const key = match[1] + "?" + query.fm + "&" + query.wsTime + "&" + (quality || query.ratio || "");
        if (seen.has(key)) continue;
        seen.add(key);
        if (viewer === undefined && !viewerError) {
          try { viewer = huyaViewerUid(); } catch (error) { viewerError = error; }
        }
        if (viewer !== undefined) templates.push(match[1] + "?" + huyaSign(query, match[2], viewer, now, quality));
      } catch (error) {
        continue;
      }
    }
  }
  const urls = Array.from(new Set(direct.concat(templates)));
  if (!urls.length && viewerError) throw viewerError;
  return urls;
}

function liveQualities(room) {
  const stream = huyaSnapshot(room).stream || {};
  const tiers = [];
  const seen = new Set();
  for (const kind of ["hls", "flv"]) {
    const rates = (stream[kind] && stream[kind].rateArray) || [];
    for (const item of rates) {
      const bit = Number(item && item.iBitRate) || 0;
      if (bit <= 0 || seen.has(bit)) continue;
      seen.add(bit);
      tiers.push({ id: String(bit), label: toStr(item && item.sDisplayName) || (bit + "K"), rank: bit });
    }
  }
  tiers.sort(function (x, y) { return y.rank - x.rank; });
  if (tiers.length) return tiers;
  return [{ id: "0", label: "默认", rank: 0 }];
}

function huyaMediaFromData(data, quality) {
  const status = toStr(data.liveStatus).toUpperCase();
  const urls = huyaCollectUrls(data.stream || {}, quality);
  if (!urls.length) throw new Error(status === "ON" ? "此频道暂未返回可播放的直播线路" : "主播未开播");
  const media = { url: urls[0], referer: HUYA_ORIGIN, userAgent: UA };
  if (urls.length > 1) {
    const variants = [];
    for (let i = 1; i < urls.length; i++) variants.push({ url: urls[i] });
    media.variants = variants;
  }
  media.chat = huyaChatOf(data);
  return media;
}

function liveMediaByQuality(room, quality) {
  return huyaMediaFromData(huyaSnapshot(room), quality);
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
