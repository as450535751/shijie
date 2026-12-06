"use strict";

const siteName = "网易CC直播";
const CC_BASE = "https://cc.163.com";
const CC_API = "https://api.cc.163.com";
const UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36";

function fetchJson(url) {
  var res = host.fetch({
    url: url,
    headers: (function () {
      var h = { "User-Agent": UA, Referer: CC_BASE + "/" };
      var ck = accountCookie();
      if (ck !== "") h.Cookie = ck;
      return h;
    })(),
    timeoutMs: 14000,
    limit: 8 * 1024 * 1024,
    followRedirects: true,
  });
  var text = String(res.body || "");
  if (!text) return null;
  return JSON.parse(text);
}

function roomFromLife(item) {
  if (!item || item.cuteid === undefined || item.cuteid === null) return null;
  var id = String(item.cuteid);
  if (!/^[0-9]{1,32}$/.test(id)) return null;
  var logo = String(item.cover || item.purl || item.portraiturl || "");
  var title = String(item.title || item.nickname || id);
  return { id: id, name: title, logo: logo };
}

const CC_CONFIG_ID = "67b32cdd1801fc391a6c2657";
const CC_GAMES = "games";
const CC_OFFICIAL = "official";

function dashenJson(url, body) {
  const headers = { "User-Agent": UA, Referer: "https://ds.163.com/glive/", Origin: "https://ds.163.com", Accept: "application/json" };
  const options = { url: url, headers: headers, timeoutMs: 12000, limit: 2 * 1024 * 1024 };
  if (body) {
    headers["Content-Type"] = "application/json";
    options.method = "POST";
    options.body = JSON.stringify(body);
  }
  const data = JSON.parse(String(host.fetch(options).body || ""));
  if (!data || Number(data.code) !== 200) throw new Error(siteName + "分类配置请求失败");
  return data.result;
}

function officialCatalog() {
  const key = "cc:catalog-v1";
  const cached = host.cacheGet(key);
  if (cached) {
    try {
      const catalog = JSON.parse(String(cached));
      if (Array.isArray(catalog.games) && Array.isArray(catalog.official)) return catalog;
    } catch (error) {
      host.log(siteName + "分类缓存读取失败：" + error.message);
    }
  }
  const games = dashenJson("https://inf.ds.163.com/v1/web/game-center/basic/base-info-list/by-type?gameType=NETEASE");
  const config = dashenJson("https://inf-act.ds.163.com/v1/act-web/pageConf/commonAppConfig", { id: CC_CONFIG_ID });
  if (!Array.isArray(games) || !config || config.id !== CC_CONFIG_ID || !Array.isArray(config.itemList)) {
    throw new Error(siteName + "分类配置格式无效");
  }
  const entries = config.itemList.filter(function (group) { return group && group.name === "直播入口列表"; });
  if (entries.length !== 1 || !Array.isArray(entries[0].itemList)) throw new Error(siteName + "直播入口配置格式无效");
  const catalog = { games: [], official: [] };
  if (!config.hidden && !entries[0].hidden) {
    const metadata = new Map(games.filter(function (game) { return game && game.appKey; }).map(function (game) {
      return [game.appKey, game];
    }));
    const seen = new Set();
    for (const entry of entries[0].itemList) {
      if (!entry || entry.hidden) continue;
      const game = metadata.get(entry.name);
      const route = /^https:\/\/cc\.163\.com\/(n\/ds_category\/)?([1-9]\d{0,15})\/(?:\?[^#]*)?$/.exec(String(entry.content || ""));
      if (!game || !game.name || !route) continue;
      const id = route[1] ? route[2] : "official:" + route[2];
      if (seen.has(id)) continue;
      seen.add(id);
      const icon = String(game.icon || "");
      (route[1] ? catalog.games : catalog.official).push({ id: id, name: String(game.name), icon: /^https:\/\//i.test(icon) ? icon : "" });
    }
    if (!seen.size) throw new Error(siteName + "直播入口配置没有有效分类");
  }
  host.cacheSet(key, JSON.stringify(catalog), 6 * 60 * 60 * 1000);
  return catalog;
}

function fallbackCategories() {
  const counts = new Map();
  try {
    for (const room of categoryLives("live", 0, 200)) {
      const id = String(room.gametype || "");
      const name = String(room.gamename || room.game_name || "");
      if (!/^[1-9]\d{0,17}$/.test(id) || !name) continue;
      const entry = counts.get(id) || { id: id, name: name, count: 0 };
      entry.count++;
      counts.set(id, entry);
    }
  } catch (error) {
    host.log(siteName + "直播列表读取失败：" + error.message);
  }
  return Array.from(counts.values()).sort(function (a, b) { return b.count - a.count; }).slice(0, 12).map(function (entry) {
    return { id: entry.id, name: entry.name };
  });
}

function liveCategories() {
  const items = [{ id: "live", name: "全部直播" }];
  try {
    const catalog = officialCatalog();
    if (catalog.games.length) items.push({ id: CC_GAMES, name: "直播分类", children: catalog.games });
    if (catalog.official.length) items.push({ id: CC_OFFICIAL, name: "官方房间/专题", children: catalog.official });
  } catch (error) {
    host.log(siteName + "分类配置读取失败：" + error.message);
    items.push(...fallbackCategories());
  }
  return items;
}

function liveRooms(category) {
  return liveRoomsPage(category, 1, 100).rooms;
}

// 频道 id 换取：activitylives 接口把 anchor_ccid 映射到 channel_id
function channelIdOf(id) {
  var cached = host.cacheGet("cc:cid:" + id);
  if (cached) return String(cached);
  var channelId = "";
  try {
    var info = fetchJson(CC_API + "/v1/activitylives/anchor/lives?anchor_ccid=" + encodeURIComponent(id));
    var entry = info && info.data && info.data[id];
    if (entry && entry.channel_id !== undefined && entry.channel_id !== null) channelId = String(entry.channel_id);
  } catch (e) {
    channelId = "";
  }
  if (channelId !== "") host.cacheSet("cc:cid:" + id, channelId, 10 * 60 * 1000);
  return channelId;
}

// live/channel 详情：直播中才有 m3u8 与 stream_list（码率档）
function channelInfo(id) {
  var channelId = channelIdOf(id);
  if (channelId === "") return null;
  var chUrl = CC_BASE + "/live/channel/?channelids=" + encodeURIComponent(channelId) + "&anchor_ccid=" + encodeURIComponent(id);
  var chData = fetchJson(chUrl);
  var info = chData && chData.data && chData.data[0];
  if (!info || Number(info.nolive) === 1) return null;
  return info;
}

const CC_TIER_LABEL = { original: "原画", blueray_20M: "蓝光 20M", high: "高清", medium: "标清", low: "流畅" };

// stream_list 的档位就是平台声明的码率档（vbr 越高越清）
function qualityTiers(info) {
  var list = [];
  var sl = (info && info.stream_list) || {};
  for (var key in sl) {
    if (!Object.prototype.hasOwnProperty.call(sl, key)) continue;
    var entry = sl[key] || {};
    var vbr = Number(entry.vbr) || 0;
    var label = String(CC_TIER_LABEL[key] || key) + (vbr > 0 ? " " + vbr + "k" : "");
    list.push({ id: String(key), label: label, rank: vbr, streamName: String(entry.streamname || "") });
  }
  list.sort(function (a, b) { return b.rank - a.rank; });
  return list;
}

// m3u8 是 302 跳板（cgi.v.cc.163.com → CDN 媒体清单），档位签名按流名下发
function resolveRedirect(url) {
  var key = "cc:loc:" + url.slice(-48);
  var cached = host.cacheGet(key);
  if (cached) return String(cached);
  var loc = "";
  try {
    var res = host.fetch({
      url: url,
      headers: { "User-Agent": UA, Referer: CC_BASE + "/" },
      timeoutMs: 10000,
      limit: 64 * 1024,
      followRedirects: false,
      anyStatus: true,
    });
    var h = res.headers || {};
    loc = String(h.Location || h.location || "");
  } catch (e) {
    loc = "";
  }
  if (!/^https?:\/\//i.test(loc)) return "";
  host.cacheSet(key, loc, 60 * 1000);
  return loc;
}

// 换成目标档的流名再探一次清单；CDN 只对默认档签名时返回空串，调用方回落默认档
function swapStream(url, streamName) {
  if (!/^[A-Za-z0-9_-]{1,120}$/.test(streamName)) return "";
  var swapped = url.replace(/(\/[A-Za-z0-9_-]+\.m3u8)/, "/" + streamName + ".m3u8");
  if (swapped === url) return "";
  try {
    var res = host.fetch({
      url: swapped,
      headers: { "User-Agent": UA, Referer: CC_BASE + "/" },
      timeoutMs: 8000,
      limit: 128 * 1024,
      followRedirects: true,
      anyStatus: true,
    });
    if (Number(res.status) === 200 && String(res.body || "").indexOf("#EXTM3U") === 0) return swapped;
  } catch (e) {
    // 该 CDN 不为这档签名，回落默认档
  }
  return "";
}

// 统一取流：liveMedia / liveMediaByQuality / liveMediaForRecovery 共用
function ccStream(id, quality) {
  var info = channelInfo(id);
  if (!info) throw new Error("CC 未返回播放信息");
  var redirectUrl = String(info.m3u8 || "");
  if (!/^https?:\/\//.test(redirectUrl)) throw new Error("CC 当前没有可播放地址");
  var want = String(quality === null || quality === undefined ? "" : quality).trim();
  var tiers = qualityTiers(info);
  var tier = null;
  for (var i = 0; i < tiers.length; i++) {
    if (tiers[i].id === want) { tier = tiers[i]; break; }
  }
  var media = { url: redirectUrl, referer: CC_BASE + "/", userAgent: UA };
  var resolved = resolveRedirect(redirectUrl);
  if (resolved !== "") media.url = resolved;
  if (tier && tier.streamName !== "" && media.url.indexOf(tier.streamName + ".m3u8") < 0) {
    var swapped = swapStream(media.url, tier.streamName);
    if (swapped !== "") media.url = swapped;
  }
  // 如实标注真正拿到的那档：CDN 只认默认档签名时会回落，标签跟着实际流走
  for (var j = 0; j < tiers.length; j++) {
    if (tiers[j].streamName !== "" && media.url.indexOf(tiers[j].streamName + ".m3u8") >= 0) {
      media.qualityLabel = tiers[j].label;
      break;
    }
  }
  return media;
}

function liveMedia(room) {
  var id = String((room && room.id) || "");
  if (!/^[0-9]{1,32}$/.test(id)) throw new Error("无效的 CC 房间号");
  var cached = host.cacheGet("cc:url:" + id);
  if (cached) return { url: cached, referer: CC_BASE + "/", userAgent: UA };
  var media = ccStream(id, "");
  host.cacheSet("cc:url:" + id, media.url, 120000);
  return media;
}


// ===================== 可选直播导出：分页 / 搜索 / 状态 / 清晰度 / 恢复 =====================
function categoryId(category) {
  return category && typeof category === "object" ? String(category.id || "") : String(category || "");
}

function clampSize(pageSize, max) {
  var n = Number(pageSize) || 0;
  if (n <= 0) n = 40;
  return Math.min(max, Math.max(1, n));
}

// 列表用的房间对象：宿主会显示 nick / watching / area / liveStatus
function roomDetail(item) {
  var base = roomFromLife(item);
  if (!base) return null;
  var out = { id: base.id, name: base.name };
  if (base.logo) out.logo = base.logo;
  var cover = String(item.cover || item.poster || item.static_cover169 || "");
  if (cover) out.cover = cover;
  var nick = String(item.nickname || "").trim();
  if (nick) out.nick = nick;
  var avatar = String(item.purl || item.portraiturl || "");
  if (avatar) out.avatar = avatar;
  var watching = Number(item.visitor || item.webcc_visitor || 0) || 0;
  if (watching > 0) out.watching = watching;
  var popularity = Number(item.hot_score || 0) || 0;
  if (popularity > 0) out.popularity = popularity;
  var area = String(item.gamename || item.game_name || "").trim();
  if (area) out.area = area;
  if (Number(item.status) === 1) out.liveStatus = true;
  return out;
}

function categoryLives(catId, start, size) {
  const tag = catId === "live" ? "" : "&tag_id=0";
  const data = fetchJson(CC_BASE + "/api/category/" + catId + "/?format=json" + tag + "&start=" + start + "&size=" + size);
  if (!data || !Array.isArray(data.lives) || (catId !== "live" && String(data.gametype) !== catId)) {
    throw new Error(siteName + "分类列表格式无效");
  }
  return data.lives;
}

function liveRoomsPage(category, page, pageSize, cursor) {
  const id = categoryId(category).trim() || "live";
  const p = Math.max(1, Math.floor(Number(page)) || 1);
  const size = Math.floor(clampSize(pageSize, 100));
  const start = (p - 1) * size;
  if (id === CC_OFFICIAL || /^official:[1-9]\d{0,15}$/.test(id)) {
    const entries = officialCatalog().official.filter(function (item) { return id === CC_OFFICIAL || item.id === id; });
    return {
      rooms: entries.slice(start, start + size).map(function (item) {
        return { id: item.id.slice("official:".length), name: item.name, logo: item.icon };
      }),
      hasMore: start + size < entries.length
    };
  }
  if (id !== "live" && id !== CC_GAMES && !/^[1-9]\d{0,17}$/.test(id)) return { rooms: [], hasMore: false };
  const games = id === CC_GAMES ? new Set(officialCatalog().games.map(function (item) { return item.id; })) : null;
  const lives = categoryLives(games ? "live" : id, start, size);
  const rooms = [];
  const seen = new Set();
  for (const raw of lives) {
    if (games && !games.has(String(raw && raw.gametype))) continue;
    const room = roomDetail(raw);
    if (!room || seen.has(room.id)) continue;
    seen.add(room.id);
    rooms.push(room);
  }
  return { rooms: rooms, hasMore: lives.length >= size };
}

// 搜索接口：/search/anchor/ 给 webcc_anchor.result；风控或非 JSON 一律 null 交宿主本地过滤
function liveSearchRooms(keyword, page, pageSize, cursor) {
  var kw = String(keyword === null || keyword === undefined ? "" : keyword).trim();
  if (kw === "") return null;
  var p = Math.max(1, Number(page) || 1);
  var size = clampSize(pageSize, 50);
  var url = CC_BASE + "/search/anchor/?format=json&keyword=" + encodeURIComponent(kw) +
    "&start=" + ((p - 1) * size) + "&size=" + size;
  var res;
  try {
    res = host.fetch({
      url: url,
      headers: { "User-Agent": UA, Referer: CC_BASE + "/search/", Accept: "application/json" },
      timeoutMs: 12000,
      limit: 4 * 1024 * 1024,
      followRedirects: true,
      anyStatus: true,
    });
  } catch (e) {
    return null;
  }
  if (Number(res.status) !== 200) return null;
  var body = String(res.body || "");
  if (body.charAt(0) !== "{") return null;
  var data;
  try {
    data = JSON.parse(body);
  } catch (e) {
    return null;
  }
  var wrap = data.webcc_anchor || data.data || data;
  var list = wrap && (wrap.result || wrap.list);
  if (!Array.isArray(list)) return null;
  var rooms = [];
  var seen = {};
  for (var i = 0; i < list.length; i++) {
    var room = roomDetail(list[i] || {});
    if (!room || seen[room.id]) continue;
    seen[room.id] = true;
    rooms.push(room);
  }
  var total = Number(wrap && wrap.count) || 0;
  var hasMore = total > 0 ? p * size < total : rooms.length >= size;
  return { rooms: rooms, hasMore: hasMore };
}

function liveSearchAnchors(keyword, page, pageSize, cursor) {
  var found = liveSearchRooms(keyword, page, pageSize, cursor);
  if (found === null) return null;
  var anchors = [];
  var seen = {};
  for (var i = 0; i < found.rooms.length; i++) {
    var room = found.rooms[i];
    var key = room.nick || room.id;
    if (seen[key]) continue;
    seen[key] = true;
    var anchor = { id: key, name: room.nick || room.name, roomId: room.id };
    if (room.avatar || room.logo) anchor.avatar = room.avatar || room.logo;
    anchors.push(anchor);
  }
  return { anchors: anchors, hasMore: found.hasMore };
}

function liveStatus(room) {
  var id = String((room && room.id) || "");
  if (!/^[0-9]{1,32}$/.test(id)) throw new Error("无效的 CC 房间号");
  var info = channelInfo(id);
  if (info === null) return false;
  return Number(info.status) === 1;
}

function liveQualities(room) {
  var id = String((room && room.id) || "");
  if (!/^[0-9]{1,32}$/.test(id)) throw new Error("无效的 CC 房间号");
  var info = channelInfo(id);
  var tiers = qualityTiers(info);
  if (tiers.length === 0) return [{ id: "auto", label: "默认", rank: 1 }];
  var out = [];
  for (var i = 0; i < tiers.length; i++) {
    out.push({ id: tiers[i].id, label: tiers[i].label, rank: tiers[i].rank });
  }
  return out;
}

function liveMediaByQuality(room, quality) {
  var id = String((room && room.id) || "");
  if (!/^[0-9]{1,32}$/.test(id)) throw new Error("无效的 CC 房间号");
  return ccStream(id, quality);
}

function liveMediaForRecovery(room, quality) {
  var id = String((room && room.id) || "");
  if (!/^[0-9]{1,32}$/.test(id)) throw new Error("无效的 CC 房间号");
  host.cacheSet("cc:url:" + id, "", 1);
  return ccStream(id, quality);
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
  categories: function () { return []; },
  catalogPage: function () { return { items: [], hasMore: false }; },
  detail: function () { throw new Error("请从直播频道打开"); },
  resolveMedia: function () { throw new Error("请从直播频道打开"); },
  liveCategories: liveCategories,
  liveRooms: liveRooms,
  liveMedia: liveMedia,
  liveRoomsPage: liveRoomsPage,
  liveRecommendRooms: function (page, pageSize) { return liveRoomsPage("live", page, pageSize); },
  liveSearchRooms: liveSearchRooms,
  liveSearchAnchors: liveSearchAnchors,
  liveStatus: liveStatus,
  liveQualities: liveQualities,
  liveMediaByQuality: liveMediaByQuality,
  liveMediaForRecovery: liveMediaForRecovery,
  account: account,
};
