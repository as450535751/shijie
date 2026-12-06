// CHZZK（네이버 치지직）直播 站源模块
// 分类：全站热门 + 分类接口给的频道分类（liveCategory 与 categoryId 一一对应）
// 翻页：服务端游标是 (concurrentUserCount, liveId)，服务端游标含边界，需多取一条再去重。
"use strict";

const siteName = "CHZZK直播";
const mobileUA =
  "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
  "(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36";
const API = "https://api.chzzk.naver.com";
const REFERER = "https://chzzk.naver.com/";

const ROOM_PAGES = 6;      // 每类拉几页
const PAGE_SIZE = 30;

function apiGet(path, query) {
  const parts = [];
  for (const k of Object.keys(query || {})) {
    if (query[k] === "" || query[k] === null || query[k] === undefined) continue;
    parts.push(encodeURIComponent(k) + "=" + encodeURIComponent(String(query[k])));
  }
  const url = API + path + (parts.length ? "?" + parts.join("&") : "");
  const r = host.fetch({
    url: url,
    headers: { "User-Agent": mobileUA, Accept: "application/json", Referer: REFERER },
    timeoutMs: 12000,
    limit: 2 * 1024 * 1024,
    followRedirects: true,
    anyStatus: true,
  });
  const body = String(r.body || "");
  if (body === "") throw new Error(siteName + "接口无响应");
  const data = JSON.parse(body);
  if (Number(data.code) !== 200) throw new Error(siteName + "接口异常(" + data.code + ")");
  return data.content || {};
}

// ===================== 分类 =====================
function chzzkCategories() {
  const key = "cats-v2";
  const cached = host.cacheGet(key);
  if (cached) {
    try {
      const items = JSON.parse(String(cached));
      if (Array.isArray(items)) return items;
    } catch (error) {
      host.log(siteName + "分类缓存读取失败：" + error.message);
    }
  }
  const result = apiGet("/service/v1/categories/live", { size: 30, page: 0 });
  if (!Array.isArray(result.data)) throw new Error(siteName + "分类响应格式无效");
  const seen = new Set();
  const items = [];
  for (const raw of result.data) {
    if (!raw) continue;
    const id = String(raw.categoryId || "").trim();
    const type = String(raw.categoryType || "").trim();
    const name = String(raw.categoryValue || id).trim();
    if (!id || id === "all" || id === "chzzk" || !name || !/^[A-Z_]+$/.test(type) || seen.has(id)) continue;
    seen.add(id);
    items.push({ id: id, name: name, icon: searchThumb(raw.posterImageUrl), type: type });
  }
  host.cacheSet(key, JSON.stringify(items), 60 * 60 * 1000);
  return items;
}

function liveCategories() {
  const children = [{ id: "all", name: "全站热门" }];
  try {
    for (const item of chzzkCategories()) children.push({ id: item.id, name: item.name, icon: item.icon });
  } catch (error) {
    host.log(siteName + "分类读取失败：" + error.message);
  }
  return [{ id: "chzzk", name: "CHZZK", children: children }];
}

// ===================== 房间列表（游标翻页）=====================
function roomOf(item) {
  const liveId = String(item.liveId || "");
  const title = String(item.liveTitle || "").trim();
  if (liveId === "" || title === "") return null;
  const room = { id: liveId, name: title };
  const pic = String(item.liveImageUrl || item.defaultThumbnailImageUrl || "");
  if (pic !== "") room.logo = pic;
  room.category = String(item.liveCategory || "");
  const ch = item.channel || {};
  room.channelId = String(ch.channelId || "");
  room.channelName = String(ch.channelName || "");
  return room;
}

// 拉多页（服务端游标含边界，取 size+1 后去掉重复首条）
function fetchAll() {
  const cacheKey = "rooms:all";
  const cached = host.cacheGet(cacheKey);
  if (cached) {
    try {
      const arr = JSON.parse(String(cached));
      if (Array.isArray(arr) && arr.length > 0) return arr;
    } catch (error) {
      // 重建
    }
  }
  const rooms = [];
  const seen = {};
  let cursor = null;
  for (let i = 0; i < ROOM_PAGES; i++) {
    const query = { size: cursor === null ? PAGE_SIZE : PAGE_SIZE + 1 };
    if (cursor !== null) {
      query.concurrentUserCount = cursor.concurrentUserCount;
      query.liveId = cursor.liveId;
    }
    let content;
    try {
      content = apiGet("/service/v1/lives", query);
    } catch (error) {
      break;
    }
    let rows = content.data || [];
    if (cursor !== null && rows.length > 0 && String(rows[0].liveId) === String(cursor.liveId)) {
      rows = rows.slice(1);
    }
    if (rows.length > PAGE_SIZE) rows = rows.slice(0, PAGE_SIZE);
    if (rows.length === 0) break;
    for (const item of rows) {
      const room = roomOf(item);
      if (!room || seen[room.id]) continue;
      seen[room.id] = true;
      rooms.push(room);
    }
    const next = (content.page || {}).next;
    if (!next || next.liveId === undefined) break;
    cursor = { concurrentUserCount: next.concurrentUserCount, liveId: next.liveId };
  }
  if (rooms.length > 0) host.cacheSet(cacheKey, JSON.stringify(rooms), 2 * 60 * 1000);
  return rooms;
}

function liveRooms(category) {
  const cat = chzzkCategoryId(category);
  if (cat !== "all") return liveRoomsPage(cat, 1, 30).rooms;
  return fetchAll().map(function (room) {
    const out = { id: room.id, name: room.name };
    if (room.logo) out.logo = room.logo;
    return out;
  });
}

// ===================== 播放 =====================
// liveId → channelId：缓存优先，其次热门池，最后首页列表兜底
function channelIdOf(liveId) {
  const id = String(liveId === null || liveId === undefined ? "" : liveId).trim();
  if (id === "") return "";
  if (/^[0-9a-f]{32}$/i.test(id)) return id;
  const cached = host.cacheGet("ch:" + id);
  if (cached) return String(cached);
  const all = fetchAll();
  const hit = all.find(function (r) { return String(r.id) === id; });
  if (hit && hit.channelId) {
    host.cacheSet("ch:" + id, String(hit.channelId), 10 * 60 * 1000);
    return String(hit.channelId);
  }
  const listApi = apiGet("/service/v1/lives", { size: PAGE_SIZE });
  const found = (listApi.data || []).find(function (x) { return String(x.liveId) === id; });
  const ch = found && found.channel;
  if (ch && ch.channelId) {
    host.cacheSet("ch:" + id, String(ch.channelId), 10 * 60 * 1000);
    return String(ch.channelId);
  }
  return "";
}

function liveDetail(channelId) {
  return apiGet("/service/v2/channels/" + encodeURIComponent(channelId) + "/live-detail", {});
}

// master 展开成媒体清单：取带 RESOLUTION 的视频变体，剔除纯音频
function expandMaster(masterUrl, text) {
  const list = [];
  const origin = /^(https?:\/\/[^/]+)/i.exec(masterUrl);
  const base = origin ? origin[1] : "";
  const dir = masterUrl.replace(/[?#].*$/, "").replace(/\/[^/]*$/, "/");
  let pending = "";
  for (const raw of text.split(/\r?\n/)) {
    const line = raw.trim();
    if (line === "") continue;
    if (line.indexOf("#EXT-X-STREAM-INF") === 0) { pending = line; continue; }
    if (line.charAt(0) === "#" || pending === "") continue;
    let address = line;
    if (address.charAt(0) === "/") address = base + address;
    else if (!/^https?:\/\//i.test(address)) address = dir + address;
    const hit = /RESOLUTION=(\d+)x(\d+)/i.exec(pending);
    if (!/\/audio\//i.test(address) && !/_audio\.m3u8/i.test(address)) {
      list.push({ url: address, height: hit ? Number(hit[2]) : 0 });
    }
    pending = "";
  }
  return list;
}

function playlistOf(url) {
  try {
    const res = host.fetch({
      url: url,
      headers: { "User-Agent": mobileUA, Accept: "*/*", Referer: REFERER },
      timeoutMs: 10000,
      limit: 512 * 1024,
      followRedirects: true,
      anyStatus: true,
    });
    return String(res.body || "");
  } catch (error) {
    return "";
  }
}

// 统一取流：把 HLS master 展开到媒体清单再交出去，绝不把 master 丢给播放器
// CHZZK 弹幕：宿主走 chzzk-json 协议，subscribe 传 live-detail 的 chatChannelId
function chatOf(content) {
  const id = String((content && content.chatChannelId) || "").trim();
  if (!/^[A-Za-z0-9_-]{1,64}$/.test(id)) return null;
  return { protocol: "chzzk-json", url: "wss://kr-ss1.chat.naver.com/chat", subscribe: id };
}

function takeStream(room) {
  const liveId = String(room && room.id || "");
  if (liveId === "") throw new Error(siteName + "直播间标识无效");
  const channelId = channelIdOf(liveId);
  if (channelId === "") throw new Error(siteName + "找不到该直播间的频道信息，换一个试试");

  const content = liveDetail(channelId);
  if (!content) throw new Error(siteName + "直播间未开播");
  if (String(content.status || "") !== "OPEN") throw new Error(siteName + "直播间未开播");
  let playback = content.livePlaybackJson;
  if (typeof playback === "string") {
    try { playback = JSON.parse(playback); } catch (error) { playback = null; }
  }
  if (!playback) throw new Error(siteName + "该直播间没有播放数据");

  const sources = [];
  for (const media of playback.media || []) {
    const url = String(media.path || "").trim();
    if (!/^https?:\/\//i.test(url)) continue;
    if (url.indexOf(".m3u8") < 0) continue;
    if (sources.indexOf(url) >= 0) continue;
    if (/\/audio\//i.test(url) || /_audio\.m3u8/i.test(url)) continue;
    sources.push(url);
  }
  if (sources.length === 0) throw new Error(siteName + "暂无可用直播线路");

  const video = [];
  for (const url of sources) {
    const text = playlistOf(url);
    if (text.indexOf("#EXTM3U") === 0 && text.indexOf("#EXT-X-STREAM-INF") >= 0) {
      for (const item of expandMaster(url, text)) video.push(item);
      continue;
    }
    if (text.indexOf("#EXTINF") >= 0) video.push({ url: url, height: 0 });
  }
  if (video.length === 0) {
    // 清单拿不到时降级为直连（HLS/LLHLS 单变体），不把播放卡死
    const fallback = { url: sources[0], referer: REFERER, userAgent: mobileUA };
    const chat = chatOf(content);
    if (chat) fallback.chat = chat;
    const others = [];
    for (const url of sources.slice(1)) others.push({ url: url });
    if (others.length > 0) fallback.variants = others;
    return fallback;
  }
  video.sort(function (a, b) { return b.height - a.height; });
  const picked = video[0];
  const media = { url: picked.url, referer: REFERER, userAgent: mobileUA };
  if (picked.height > 0) media.qualityLabel = picked.height + "P";
  const rest = [];
  const seen = {};
  seen[picked.url] = true;
  for (const item of video.slice(1)) {
    if (seen[item.url]) continue;
    seen[item.url] = true;
    rest.push({ url: item.url });
  }
  if (rest.length > 0) media.variants = rest;
  const chat = chatOf(content);
  if (chat) media.chat = chat;
  return media;
}

function liveMedia(room) {
  return takeStream(room);
}

// ===================== 可选直播导出：分页 / 搜索 / 状态 / 清晰度 / 恢复 =====================
// 游标就是服务端下发的 (concurrentUserCount, liveId) 二元组，这里编码成 "cuc:liveId"
function parseCursor(cursor) {
  const match = /^(\d{1,15}):([1-9]\d{0,15})$/.exec(String(cursor || "").trim());
  return match ? { concurrentUserCount: Number(match[1]), liveId: match[2] } : null;
}

function clampSize(pageSize, max) {
  const n = Number(pageSize) || 0;
  if (n <= 0) return 30;
  return Math.min(max, Math.max(1, n));
}

function pageRoom(item) {
  const base = roomOf(item);
  if (!base) return null;
  const out = { id: base.id, name: base.name };
  if (base.logo) out.logo = searchThumb(base.logo);
  const ch = item.channel || {};
  const nick = String(ch.channelName || base.channelName || "").trim();
  if (nick) out.nick = nick;
  const avatar = String(ch.channelImageUrl || "").trim();
  if (avatar) out.avatar = avatar;
  const watching = Number(item.concurrentUserCount) || 0;
  if (watching > 0) out.watching = watching;
  const area = String(item.liveCategoryValue || item.liveCategory || "").trim();
  if (area) out.area = area;
  out.liveStatus = true;
  return out;
}

function chzzkCategoryId(category) {
  const cat = String(category && typeof category === "object" ? category.id || "" : category || "").trim();
  return cat === "" || cat === "chzzk" || cat === "popular" ? "all" : cat;
}

function chzzkRooms(rows) {
  const rooms = [];
  const seen = new Set();
  for (const item of rows) {
    if (!item) continue;
    const room = pageRoom(item);
    if (!room || seen.has(room.id)) continue;
    seen.add(room.id);
    rooms.push(room);
  }
  return rooms;
}

function chzzkCategoryPage(cat, page, size) {
  const item = chzzkCategories().find(function (row) { return row.id === cat; });
  if (!item) return null;
  const key = "category:rooms:" + item.type + ":" + cat;
  let rows;
  const cached = host.cacheGet(key);
  if (cached) {
    try { rows = JSON.parse(String(cached)); } catch (error) { host.log(siteName + "分类房间缓存读取失败：" + error.message); }
  }
  if (!Array.isArray(rows)) {
    const content = apiGet("/service/v1/categories/" + item.type + "/" + encodeURIComponent(cat) + "/lives", {});
    if (!Array.isArray(content.liveInfoResponseList)) throw new Error(siteName + "分类房间响应格式无效");
    rows = chzzkRooms(content.liveInfoResponseList.filter(function (room) { return room && String(room.liveCategory) === cat; }));
    host.cacheSet(key, JSON.stringify(rows), 2 * 60 * 1000);
  }
  return { rooms: rows.slice((page - 1) * size, page * size), hasMore: page * size < rows.length };
}

function chzzkDirectoryPage(cat, size, cursor) {
  const query = { size: cursor === null ? size : size + 1 };
  if (cursor !== null) {
    query.concurrentUserCount = cursor.concurrentUserCount;
    query.liveId = cursor.liveId;
  }
  const content = apiGet("/service/v1/lives", query);
  if (!Array.isArray(content.data)) throw new Error(siteName + "直播列表格式无效");
  let rows = content.data;
  if (cursor !== null && rows.length && String(rows[0].liveId) === cursor.liveId) rows = rows.slice(1);
  rows = rows.slice(0, size);
  const next = (content.page || {}).next;
  const nextCursor = next && parseCursor(String(next.concurrentUserCount) + ":" + String(next.liveId));
  const hasMore = Boolean(nextCursor && rows.length && (!cursor || nextCursor.liveId !== cursor.liveId || nextCursor.concurrentUserCount !== cursor.concurrentUserCount));
  const rooms = chzzkRooms(cat === "all" ? rows : rows.filter(function (room) { return room && String(room.liveCategory) === cat; }));
  return { rooms: rooms, hasMore: hasMore, nextCursor: hasMore ? nextCursor.concurrentUserCount + ":" + nextCursor.liveId : "" };
}

function liveRoomsPage(category, page, pageSize, cursor) {
  const cat = chzzkCategoryId(category);
  const size = Math.floor(clampSize(pageSize, 30));
  const want = Math.max(1, Math.floor(Number(page)) || 1);
  if (cat !== "all") {
    const listed = chzzkCategoryPage(cat, want, size);
    if (listed) return listed;
  }
  if (cursor) {
    const decoded = parseCursor(cursor);
    return decoded ? chzzkDirectoryPage(cat, size, decoded) : { rooms: [], hasMore: false };
  }
  if (want > 20) return { rooms: [], hasMore: false };
  let decoded = null;
  for (let step = 1; step <= want; step++) {
    const result = chzzkDirectoryPage(cat, size, decoded);
    if (step === want) return result;
    if (!result.hasMore) break;
    decoded = parseCursor(result.nextCursor);
  }
  return { rooms: [], hasMore: false };
}

function liveRecommendRooms(page, pageSize, cursor) {
  return liveRoomsPage("all", page, pageSize, cursor);
}

function searchCursor(cursor, page, size) {
  const raw = String(cursor === null || cursor === undefined ? "" : cursor).trim();
  if (raw !== "" && /^[0-9]{1,9}$/.test(raw)) return Number(raw);
  return (Math.max(1, Number(page) || 1) - 1) * size;
}

function searchThumb(url) {
  return String(url || "").replace(/\{type\}/g, "480");
}

function liveSearchRooms(keyword, page, pageSize, cursor) {
  const kw = String(keyword === null || keyword === undefined ? "" : keyword).trim();
  if (kw === "") return null;
  const size = clampSize(pageSize, 50);
  const offset = searchCursor(cursor, page, size);
  let content;
  try {
    content = apiGet("/service/v1/search/lives", { keyword: kw, offset: offset, size: size });
  } catch (error) {
    return null;
  }
  const rows = content.data || [];
  if (!Array.isArray(rows)) return null;
  const rooms = [];
  const seen = {};
  for (const item of rows) {
    const live = item.live || {};
    const id = String(live.liveId || "");
    if (id === "" || seen[id]) continue;
    seen[id] = true;
    const room = { id: id, name: String(live.liveTitle || id).trim() };
    const logo = searchThumb(live.liveImageUrl || live.defaultThumbnailImageUrl);
    if (logo) room.logo = logo;
    const ch = item.channel || {};
    if (ch.channelName) room.nick = String(ch.channelName);
    if (ch.channelImageUrl) room.avatar = String(ch.channelImageUrl);
    const watching = Number(live.concurrentUserCount) || 0;
    if (watching > 0) room.watching = watching;
    const area = String(live.liveCategoryValue || live.liveCategory || "").trim();
    if (area) room.area = area;
    room.liveStatus = true;
    rooms.push(room);
  }
  const next = (content.page || {}).next;
  const result = { rooms: rooms, hasMore: false };
  if (next && next.offset !== undefined && next.offset !== null) {
    result.hasMore = true;
    result.nextCursor = String(next.offset);
  }
  return result;
}

function liveSearchAnchors(keyword, page, pageSize, cursor) {
  const kw = String(keyword === null || keyword === undefined ? "" : keyword).trim();
  if (kw === "") return null;
  const size = clampSize(pageSize, 50);
  const offset = searchCursor(cursor, page, size);
  let content;
  try {
    content = apiGet("/service/v1/search/channels", { keyword: kw, offset: offset, size: size });
  } catch (error) {
    return null;
  }
  const rows = content.data || [];
  if (!Array.isArray(rows)) return null;
  const anchors = [];
  const seen = {};
  for (const item of rows) {
    const ch = item.channel || {};
    const id = String(ch.channelId || "");
    if (id === "" || seen[id]) continue;
    seen[id] = true;
    const anchor = { id: id, name: String(ch.channelName || "").trim(), roomId: id };
    if (ch.channelImageUrl) anchor.avatar = String(ch.channelImageUrl);
    anchors.push(anchor);
  }
  const next = (content.page || {}).next;
  const result = { anchors: anchors, hasMore: false };
  if (next && next.offset !== undefined && next.offset !== null) {
    result.hasMore = true;
    result.nextCursor = String(next.offset);
  }
  return result;
}

function liveStatus(room) {
  const id = String(room && room.id || "").trim();
  if (id === "") throw new Error(siteName + "直播间标识无效");
  const channelId = channelIdOf(id);
  if (channelId === "") return null;
  let content;
  try {
    content = liveDetail(channelId);
  } catch (error) {
    return null;
  }
  if (!content) return false;
  return String(content.status || "") === "OPEN";
}

// 单 HLS 码率
function liveQualities(room) {
  const id = String(room && room.id || "").trim();
  if (id === "") throw new Error(siteName + "直播间标识无效");
  return [{ id: "auto", label: "默认", rank: 1 }];
}

function liveMediaByQuality(room, quality) {
  return takeStream(room);
}

function liveMediaForRecovery(room, quality) {
  const id = String(room && room.id || "").trim();
  host.cacheSet("ch:" + id, "", 1);
  return takeStream(room);
}

module.exports = {
  categories: liveCategories,
  catalogPage: function () { return { items: [], hasMore: false }; },
  detail: function () { throw new Error("请从直播频道打开"); },
  resolveMedia: function () { throw new Error("请从直播频道打开"); },
  liveCategories: liveCategories,
  liveRooms: liveRooms,
  liveMedia: liveMedia,
  liveRoomsPage: liveRoomsPage,
  liveRecommendRooms: liveRecommendRooms,
  liveSearchRooms: liveSearchRooms,
  liveSearchAnchors: liveSearchAnchors,
  liveStatus: liveStatus,
  liveQualities: liveQualities,
  liveMediaByQuality: liveMediaByQuality,
  liveMediaForRecovery: liveMediaForRecovery,
};
