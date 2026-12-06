"use strict";

// 快手直播（live.kuaishou.com）
// 分类来自 live_api/category/data，房间来自 gameboard 和 non-gameboard。
// 契约：liveRooms 无 page 参数，这里在函数内循环 3~6 页合并去重。

const siteName = "快手直播";
const ORIGIN = "https://live.kuaishou.com/";
const UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
const PAGE_SIZE = 20;
const MAX_PAGES = 6;
const HOT_PAGES = 4;
const CACHE_TTL = 25 * 60 * 1000;
const CATEGORY_TTL = 60 * 60 * 1000;
const COUNT_LIMIT = 20;      // 主播搜索单页上限
const SEARCH_RESOLVE = 10;   // 每次搜索最多解析多少个主播房间，控制耗时
const HOT_GAMES = ["1001", "22008", "21", "1", "2"];
const IMG_EXT = /\.(?:svgz|pjp|png|ico|avif|tiff|tif|jfif|svg|xbm|pjpeg|webp|jpe?g|bmp|gif)$/i;

const FALLBACK_CATEGORIES = [
  { id: "hot", name: "热门推荐" },
  { id: "1001", name: "王者荣耀" },
  { id: "22008", name: "和平精英" },
  { id: "1", name: "英雄联盟" },
  { id: "21", name: "绝地求生" },
  { id: "2", name: "穿越火线" },
  { id: "22484", name: "暗区突围" },
  { id: "1009", name: "我的世界" },
  { id: "3", name: "地下城与勇士" },
  { id: "22181", name: "原神" },
  { id: "22337", name: "蛋仔派对" },
  { id: "22088", name: "经典单机" },
  { id: "22744", name: "格斗游戏" },
  { id: "22762", name: "黑神话悟空" },
  { id: "15", name: "街机游戏" },
  { id: "1018", name: "JJ斗地主" },
  { id: "22185", name: "天天象棋" },
  { id: "6", name: "斗地主" },
  { id: "20", name: "三国杀" }
];

function fetchText(url, timeoutMs) {
  const response = host.fetch({
    url: url,
    headers: (function () {
      const h = {
        "User-Agent": UA,
        Referer: ORIGIN,
        Accept: "application/json, text/plain, */*",
        "Accept-Language": "zh-CN,zh;q=0.9"
      };
      const ck = accountCookie();
      if (ck !== "") h.Cookie = ck;
      return h;
    })(),
    timeoutMs: timeoutMs || 12000,
    limit: 8 * 1024 * 1024,
    followRedirects: true,
    anyStatus: true
  });
  if (response.status >= 400) throw new Error("HTTP " + response.status + " " + url);
  return String(response.body || "");
}

function fetchJson(url, timeoutMs) {
  const text = fetchText(url, timeoutMs);
  if (!text) throw new Error("空响应 " + url);
  return JSON.parse(text);
}

function parseInitialState(html) {
  const marker = "window.__INITIAL_STATE__=";
  const at = html.indexOf(marker);
  if (at < 0) return null;
  const from = at + marker.length;
  const end = html.indexOf(";", from);
  const raw = end > from ? html.slice(from, end) : html.slice(from);
  try {
    return JSON.parse(raw.replace(/undefined/g, "null"));
  } catch (error) {
    return null;
  }
}

// playUrls 有两种形状：[{adaptationSet:{...}}] 或 {h264:{adaptationSet:{...}}, hevc:{...}}
function collectStreams(playUrls) {
  const out = [];
  const seen = {};
  const descriptors = Array.isArray(playUrls) ? playUrls : (playUrls ? [playUrls] : []);
  for (const entry of descriptors) {
    if (!entry || typeof entry !== "object") continue;
    let descriptor = entry;
    for (const codec of ["h264", "avc", "hevc", "h265"]) {
      if (entry[codec] && typeof entry[codec] === "object") {
        descriptor = entry[codec];
        break;
      }
    }
    const sets = Array.isArray(descriptor.adaptationSet) ? descriptor.adaptationSet : [descriptor.adaptationSet];
    for (const set of sets) {
      const list = (set && set.representation) || [];
      for (const item of list) {
        if (!item || item.hidden === true) continue;
        const url = String(item.url || "").trim();
        if (!/^https?:\/\//i.test(url) || seen[url] === true) continue;
        seen[url] = true;
        const level = Number(item.level || item.bitrate || 0) || 0;
        out.push({ url: url, level: level, rank: level, qid: qualityId(item), label: qualityLabel(item) });
      }
    }
  }
  out.sort(function (a, b) { return b.level - a.level; });
  return out;
}

function qualityLabel(item) {
  const name = String(item.name || item.shortName || "").trim();
  if (name) return name;
  const type = String(item.qualityType || "").toUpperCase();
  if (type === "BLUE_RAY") return "蓝光";
  if (type === "SUPER" || type === "FHD") return "超清";
  if (type === "HIGH" || type === "HD") return "高清";
  if (type === "STANDARD" || type === "SD") return "标清";
  const level = Number(item.level || 0) || 0;
  return level > 0 ? "线路 " + level : "默认线路";
}

// 清晰度档位 id 用平台 qualityType（跨房间稳定：STANDARD/HIGH/SUPER/BLUE_RAY）
function qualityId(item) {
  const type = String(item.qualityType || "").trim().toUpperCase();
  if (type !== "") return type;
  const level = Number(item.level || item.bitrate || 0) || 0;
  return level > 0 ? "L" + level : "auto";
}

function streamQid(stream) {
  const id = String((stream && stream.qid) || "").trim();
  return id !== "" ? id : "auto";
}

function isHttp(url) {
  const text = String(url === null || url === undefined ? "" : url).trim().toLowerCase();
  return text.indexOf("http://") === 0 || text.indexOf("https://") === 0;
}

function isDigits(value, maxLength) {
  const text = String(value === null || value === undefined ? "" : value).trim();
  if (text === "" || text.length > (maxLength || 32)) return false;
  for (let index = 0; index < text.length; index++) {
    const code = text.charCodeAt(index);
    if (code < 48 || code > 57) return false;
  }
  return true;
}

function roomPoster(value) {
  const url = String(value || "").trim();
  if (!/^https?:\/\//i.test(url)) return "";
  return IMG_EXT.test(url) ? url : url + ".jpg";
}

// 房间 id = 直播流 id[@作者 id]。带上作者 id 才能在缓存冷掉时直接打开 /u/<作者> 房间页取流。
function splitRoomId(value) {
  const text = String(value || "").trim();
  const at = text.indexOf("@");
  if (at <= 0) return { key: text, stream: text, author: "" };
  return { key: text, stream: text.slice(0, at), author: text.slice(at + 1) };
}

function roomKeyOf(room) {
  const author = room.author || {};
  const stream = String(room.id || "").trim();
  if (!stream) return "";
  return author.id ? stream + "@" + String(author.id) : stream;
}

function cacheStreams(key, streams) {
  if (!key || !streams.length) return;
  host.cacheSet("ks:u:" + key, streams[0].url, CACHE_TTL);
  const brief = [];
  for (let index = 0; index < streams.length && brief.length < 6; index++) {
    const stream = streams[index];
    brief.push({
      url: stream.url,
      label: stream.label || "线路",
      qid: streamQid(stream),
      rank: Number(stream.rank || stream.level || 0) || 0
    });
  }
  host.cacheSet("ks:v:" + key, JSON.stringify(brief), CACHE_TTL);
}

function cachedStreams(key) {
  const raw = host.cacheGet("ks:v:" + key);
  if (raw) {
    try {
      const list = JSON.parse(String(raw));
      if (Array.isArray(list) && list.length) return list;
    } catch (error) {
      host.log("快手线路缓存解析失败：" + error.message);
    }
  }
  const single = host.cacheGet("ks:u:" + key);
  return single ? [{ url: String(single), label: "默认线路", qid: "auto", rank: 0 }] : [];
}

function remember(room) {
  const key = roomKeyOf(room);
  if (!key) return;
  const author = String(((room && room.author) || {}).id || "").trim();
  const stream = String((room && room.id) || "").trim();
  if (stream && author) host.cacheSet("ks:au:" + stream, author, CACHE_TTL);
  cacheStreams(key, collectStreams(room.playUrls));
}

function toLiveRoom(room) {
  const author = room.author || {};
  const id = roomKeyOf(room);
  const name = String(room.caption || author.description || author.name || "").replace(/\s+/g, " ").trim();
  return {
    id: id,
    name: name || "快手直播",
    logo: roomPoster(room.poster || (room.gameInfo && room.gameInfo.poster))
  };
}

// ---------- 分类 ----------

const CATEGORY_GROUPS = ["热门", "网游", "单机", "手游", "棋牌", "娱乐", "综合", "文化"];

function readCategories() {
  const key = "ks:cats-v2";
  const cached = host.cacheGet(key);
  if (cached) {
    try {
      const result = JSON.parse(String(cached));
      if (Array.isArray(result.groups) && Array.isArray(result.aliases)) return result;
    } catch (error) {
      host.log("快手分类缓存解析失败，重新拉取");
    }
  }
  const groups = [];
  const aliases = new Map();
  const legacySeen = new Set();
  let complete = true;
  let count = 0;
  const deadline = Date.now() + 44000;
  for (let type = 1; type <= CATEGORY_GROUPS.length; type++) {
    const group = { id: "type:" + type, name: CATEGORY_GROUPS[type - 1], children: [] };
    groups.push(group);
    const seen = new Set();
    for (let page = 1; page <= 10; page++) {
      if (Date.now() >= deadline) { complete = false; break; }
      const url = ORIGIN + "live_api/category/data?type=" + type + "&page=" + page + "&size=30";
      let data;
      try {
        const payload = fetchJson(url, 4500);
        data = payload && payload.data;
        if (!data || !Array.isArray(data.list)) throw new Error("分类响应格式无效");
      } catch (error) {
        complete = false;
        host.log("快手分类 type=" + type + " 拉取失败：" + error.message);
        break;
      }
      const before = seen.size;
      for (const row of data.list) {
        const id = String((row && row.id) || "").trim();
        const name = String((row && row.name) || "").trim();
        if (!/^[1-9]\d{0,7}$/.test(id) || !name || seen.has(id)) continue;
        seen.add(id);
        if (page === 1 && type <= 5 && !legacySeen.has(id)) {
          legacySeen.add(id);
          const label = String(row.categoryName || "").trim() || "其他";
          if (!aliases.has(label)) aliases.set(label, []);
          aliases.get(label).push(id);
        }
        group.children.push({ id: id, name: name, icon: String(row.poster || row.iconUrl || "") });
      }
      const more = data.hasMore === true || (data.hasMore !== false && data.list.length >= 30);
      if (!more || seen.size === before) break;
      if (page === 10) complete = false;
    }
    count += group.children.length;
  }
  const result = { groups: count ? groups : [], aliases: Array.from(aliases.values()) };
  if (complete && count) host.cacheSet(key, JSON.stringify(result), CATEGORY_TTL);
  return result;
}

function liveCategories() {
  const groups = readCategories().groups;
  if (!groups.length) return FALLBACK_CATEGORIES.slice();
  const specific = new Set();
  for (const group of groups.slice(1)) {
    for (const child of group.children) specific.add(child.id);
  }
  const hot = Object.assign({}, groups[0], { children: groups[0].children.filter(function (child) { return !specific.has(child.id); }) });
  return [{ id: "hot", name: "热门推荐" }, hot].concat(groups.slice(1));
}

// ---------- 房间 ----------

function boardPage(gameId, page, strict) {
  const board = gameId.length < 7 ? "gameboard" : "non-gameboard";
  const url = ORIGIN + "live_api/" + board + "/list?filterType=0&pageSize=" + PAGE_SIZE + "&gameId=" + gameId + "&page=" + page;
  try {
    const payload = fetchJson(url, 10000);
    const data = payload && payload.data;
    if (!data || !Array.isArray(data.list)) throw new Error("直播列表响应格式无效");
    return { rooms: data.list, hasMore: data.hasMore === true || (data.hasMore !== false && data.list.length >= PAGE_SIZE) };
  } catch (error) {
    if (strict) throw error;
    host.log("快手 " + board + " gameId=" + gameId + " page=" + page + " 失败：" + error.message);
    return { rooms: [], hasMore: false };
  }
}

function collectGame(gameId, pages, into, order) {
  let hasMore = true;
  let page = 1;
  while (hasMore && page <= pages) {
    const result = boardPage(gameId, page);
    if (!result.rooms.length) break;
    for (const raw of result.rooms) {
      const room = toLiveRoom(raw);
      if (!room.id || order[room.id] === true) continue;
      order[room.id] = true;
      into.push(room);
      remember(raw);
    }
    hasMore = result.hasMore;
    page++;
  }
  return into.length;
}

function homeRooms(into, order) {
  try {
    const payload = fetchJson(ORIGIN + "live_api/home/list", 12000);
    const labels = ((payload && payload.data) || {}).list || [];
    for (const label of labels) {
      for (const group of label.gameLiveInfo || []) {
        for (const raw of group.liveInfo || []) {
          const room = toLiveRoom(raw);
          if (!room.id || order[room.id] === true) continue;
          order[room.id] = true;
          into.push(room);
          remember(raw);
        }
      }
    }
  } catch (error) {
    host.log("快手推荐流失败：" + error.message);
  }
  return into.length;
}

function hotRooms() {
  const rooms = [];
  const order = {};
  homeRooms(rooms, order);
  for (const gameId of HOT_GAMES) {
    collectGame(gameId, HOT_PAGES, rooms, order);
    if (rooms.length >= 240) break;
  }
  return rooms;
}

function categoryIdOf(category) {
  if (typeof category === "string") return category.trim();
  if (category && typeof category === "object") return String(category.id === undefined || category.id === null ? "" : category.id).trim();
  return "";
}

function liveRooms(category) {
  const id = categoryIdOf(category) || "hot";
  if (id === "hot") return hotRooms();
  const ids = groupGameIds(id);
  const rooms = [];
  if (ids !== null) {
    const seen = {};
    for (const gameId of ids) {
      collectGame(gameId, 1, rooms, seen);
      if (rooms.length >= 100) break;
    }
  } else if (/^[1-9]\d{0,7}$/.test(id)) {
    collectGame(id, MAX_PAGES, rooms, {});
  }
  return rooms;
}

function groupGameIds(groupId) {
  const type = /^type:([1-8])$/.exec(groupId);
  const legacy = /^g(\d{1,2})$/.exec(groupId);
  if (!type && !legacy) return null;
  const catalog = readCategories();
  if (legacy) return catalog.aliases[Number(legacy[1])] || [];
  const group = catalog.groups[Number(type[1]) - 1];
  return group ? group.children.map(function (child) { return child.id; }) : [];
}

function groupPage(groupId, ids, previous) {
  let index = previous[0];
  let serverPage = previous[1];
  let rooms = [];
  for (let attempt = 0; index < ids.length && attempt < 3 && !rooms.length; attempt++) {
    const result = boardPage(ids[index], serverPage, true);
    rooms = directoryRooms(result.rooms);
    if (result.hasMore && result.rooms.length) {
      serverPage++;
    } else {
      index++;
      serverPage = 1;
    }
  }
  if (index >= ids.length) return { rooms: rooms, hasMore: false };
  return { rooms: rooms, hasMore: true, nextCursor: groupId + "/" + index + "/" + serverPage };
}

function groupPosition(groupId, cursor) {
  const parts = String(cursor || "").split("/");
  if (parts.length !== 3 || parts[0] !== groupId || !/^\d{1,4}$/.test(parts[1]) || !/^[1-9]\d{0,4}$/.test(parts[2])) return null;
  return [Number(parts[1]), Number(parts[2])];
}

// ---------- 播放 ----------

function pageStreams(authorId, roomId) {
  try {
    const html = fetchText(ORIGIN + "u/" + encodeURIComponent(authorId), 15000);
    const state = parseInitialState(html);
    const playList = state && state.liveroom && state.liveroom.playList;
    if (!playList || !playList.length) return [];
    const liveStream = playList[0].liveStream || {};
    const streams = collectStreams(liveStream.playUrls);
    if (streams.length && roomId) cacheStreams(roomId, streams);
    return streams;
  } catch (error) {
    host.log("快手房间页失败：" + error.message);
    return [];
  }
}

function scanStreams(roomId) {
  const want = String(roomId || "");
  for (const gameId of HOT_GAMES) {
    let more = true;
    let page = 1;
    while (more && page <= 2) {
      const result = boardPage(gameId, page);
      if (!result.rooms.length) break;
      for (const raw of result.rooms) {
        if (String(raw.id || "") !== want) continue;
        return collectStreams(raw.playUrls);
      }
      more = result.hasMore && result.rooms.length >= PAGE_SIZE;
      page++;
    }
  }
  return [];
}

function mediaOf(streams) {
  const list = [];
  const seen = {};
  for (const stream of streams) {
    if (!/^https?:\/\//i.test(stream.url) || seen[stream.url] === true) continue;
    seen[stream.url] = true;
    list.push(stream);
  }
  if (!list.length) throw new Error("这个直播间当前没有可播放线路");
  // collectStreams 已按码率排序：默认给最高码率，其余线路进 variants 供切换
  let bestIndex = 0;
  const best = list[bestIndex];
  const variants = [];
  for (let index = 0; index < list.length && variants.length < 4; index++) {
    if (index === bestIndex) continue;
    variants.push({ url: list[index].url, qualityLabel: String(list[index].label || list[index].url) });
  }
  const media = { url: best.url, userAgent: UA, referer: ORIGIN };
  if (variants.length) media.variants = variants;
  return media;
}


// 快手弹幕：宿主走 kuaishou-feed 轮询（HTTP 增量 feed），subscribe 传 liveStreamId
function ksChatOf(room) {
  try {
    const raw = String((room && room.id) || "").trim();
    if (!raw || raw.length > 160) return undefined;
    const sid = splitRoomId(raw).stream;
    if (!sid) return undefined;
    return { protocol: "kuaishou-feed", url: "https://livev.m.chenzhongtech.com/wap/live/feed", subscribe: sid };
  } catch (e) { return undefined; }
}

function liveMedia(room) {
  const streams = streamsFor(room);
  if (!streams.length) throw new Error("这个直播间已下播或没有可播放线路");
  const media = mediaOf(streams);
  media.chat = ksChatOf(room);
  return media;
}

// ===================== 可选导出：分页 / 搜索 / 状态 / 清晰度 =====================

// 统一取流入口：缓存 → 作者房间页 → 榜单扫描。liveMedia / 清晰度 / 恢复 共用。
function streamsFor(room) {
  const raw = String((room && room.id) || "").trim();
  if (!raw || raw.length > 160) throw new Error("无效的快手直播间");
  const parts = splitRoomId(raw);
  const cached = cachedStreams(parts.key);
  if (cached.length) return cached;
  let streams = [];
  if (parts.author) streams = pageStreams(parts.author, parts.key);
  if (!streams.length) {
    const author = parts.author || authorOfStream(parts.stream);
    if (author) streams = pageStreams(author, parts.key);
  }
  if (!streams.length) streams = scanStreams(parts.stream);
  if (streams.length) cacheStreams(parts.key, streams);
  return streams;
}

// stream id → 作者 id（榜单房间本身就带 author.id，扫到时顺手落缓存）
function authorOfStream(streamId) {
  const want = String(streamId || "").trim();
  if (!want) return "";
  const cached = String(host.cacheGet("ks:au:" + want) || "");
  if (cached !== "") return cached;
  for (const gameId of HOT_GAMES) {
    let more = true;
    let serverPage = 1;
    while (more && serverPage <= 3) {
      const result = boardPage(gameId, serverPage);
      if (!result.rooms.length) break;
      for (const raw of result.rooms) {
        const id = String((raw && raw.id) || "").trim();
        const author = String(((raw && raw.author) || {}).id || "").trim();
        if (!id || !author) continue;
        host.cacheSet("ks:au:" + id, author, CACHE_TTL);
        if (id === want) return author;
      }
      more = result.hasMore && result.rooms.length >= PAGE_SIZE;
      serverPage++;
    }
  }
  return "";
}

// 作者房间页的直播间信息（isLiving / 流地址 / 标题 / 封面），网络错误向上抛
function authorPageInfo(authorId) {
  const html = fetchText(ORIGIN + "u/" + encodeURIComponent(authorId), 12000);
  const state = parseInitialState(html);
  if (!state) return null;
  const room = state.liveroom || {};
  const playList = room.playList || [];
  if (!playList.length) return null;
  const entry = playList[0] || {};
  const stream = entry.liveStream || {};
  const streamId = String(stream.id || "").trim();
  // 未开播时平台仍给 playList，但 liveStream.id 为空：如实返回「没房间」，不留假 id
  if (!streamId) {
    return { stream: "", author: String(authorId), living: entry.isLiving === true, hasStream: false,
      caption: "", poster: "", name: String((entry.author || {}).name || "").trim() };
  }
  const key = streamId + "@" + authorId;
  const streams = collectStreams(stream.playUrls);
  if (!streams.length && isHttp(stream.hlsPlayUrl)) {
    streams.push({ url: String(stream.hlsPlayUrl), label: "默认线路", qid: "auto", rank: 0 });
  }
  if (streams.length) cacheStreams(key, streams);
  return {
    stream: streamId,
    author: String(authorId),
    living: entry.isLiving === true,
    hasStream: streams.length > 0,
    caption: String(stream.caption || "").trim(),
    poster: String(stream.poster || "").trim(),
    name: String((entry.author || {}).name || "").trim()
  };
}

function authorRoom(authorId) {
  const key = "ks:ar:" + authorId;
  const cached = host.cacheGet(key);
  if (cached) {
    try {
      const info = JSON.parse(String(cached));
      if (info && typeof info === "object" && info.author) return info;
    } catch (error) {
      host.log("快手主播房间缓存解析失败");
    }
  }
  const info = authorPageInfo(authorId);
  if (!info) return null;
  host.cacheSet(key, JSON.stringify(info), CACHE_TTL);
  return info;
}

function richRoom(raw) {
  const room = toLiveRoom(raw);
  if (!room || !room.id) return null;
  const author = raw.author || {};
  if (author.name) room.nick = String(author.name);
  const avatar = roomPoster(author.avatar);
  if (avatar) room.avatar = avatar;
  const watching = Number(raw.watchingCount || raw.watching || 0) || 0;
  if (watching > 0) room.watching = watching;
  const area = String((raw.gameInfo || {}).name || "").trim();
  if (area) room.area = area;
  if (raw.living === true) room.liveStatus = true;
  return room;
}

function pagingArgs(page, pageSize) {
  const p = Math.floor(Number(page) || 1);
  const size = Math.floor(Number(pageSize) || PAGE_SIZE);
  return {
    page: p > 0 ? p : 1,
    size: Math.min(100, size > 0 ? size : PAGE_SIZE)
  };
}

function directoryRooms(rows) {
  const rooms = [];
  const seen = new Set();
  for (const raw of rows) {
    const room = richRoom(raw);
    if (!room || seen.has(room.id)) continue;
    seen.add(room.id);
    rooms.push(room);
    remember(raw);
  }
  return rooms;
}

function boardSlice(gameId, skip, want) {
  const rows = [];
  let serverPage = Math.floor(skip / PAGE_SIZE) + 1;
  let drop = skip % PAGE_SIZE;
  let remaining = want;
  let more = true;
  while (more && remaining > 0) {
    const result = boardPage(gameId, serverPage, true);
    const end = Math.min(result.rooms.length, drop + remaining);
    rows.push(...result.rooms.slice(drop, end));
    remaining -= Math.min(PAGE_SIZE - drop, remaining);
    more = end < result.rooms.length || (result.rooms.length > 0 && result.hasMore);
    drop = 0;
    serverPage++;
  }
  return { rooms: directoryRooms(rows), hasMore: more };
}

// 热门推荐没有页码：首页取推荐流，其余用热门游戏榜单续接
function hotPool(need) {
  const pool = [];
  const seen = {};
  function push(raw) {
    const room = richRoom(raw);
    if (!room || seen[room.id] === true) return;
    seen[room.id] = true;
    pool.push(room);
    remember(raw);
  }
  try {
    const payload = fetchJson(ORIGIN + "live_api/home/list", 12000);
    const labels = ((payload && payload.data) || {}).list || [];
    for (const label of labels) {
      for (const group of label.gameLiveInfo || []) {
        for (const raw of group.liveInfo || []) push(raw);
      }
    }
  } catch (error) {
    host.log("快手推荐流失败：" + error.message);
  }
  let requests = 0;
  for (const gameId of HOT_GAMES) {
    let more = true;
    let serverPage = 1;
    while (more && pool.length < need && requests < 10) {
      const result = boardPage(gameId, serverPage);
      requests++;
      if (!result.rooms.length) break;
      for (const raw of result.rooms) push(raw);
      more = result.hasMore && result.rooms.length >= PAGE_SIZE;
      serverPage++;
    }
    if (pool.length >= need) break;
  }
  return pool;
}

function hotSlice(page, size) {
  const skip = (page - 1) * size;
  const pool = hotPool(skip + size + 1);
  const rooms = pool.slice(skip, skip + size);
  return { rooms: rooms, hasMore: pool.length > skip + size };
}

function liveRoomsPage(category, page, pageSize, cursor) {
  const args = pagingArgs(page, pageSize);
  const id = categoryIdOf(category) || "hot";
  if (id === "hot") return hotSlice(args.page, args.size);
  const ids = groupGameIds(id);
  if (ids !== null) {
    if (cursor) {
      const position = groupPosition(id, cursor);
      return position ? groupPage(id, ids, position) : { rooms: [], hasMore: false };
    }
    if (args.page > 10) return { rooms: [], hasMore: false };
    let position = [0, 1];
    for (let step = 1; step < args.page; step++) {
      const result = groupPage(id, ids, position);
      if (!result.hasMore) return { rooms: [], hasMore: false };
      position = groupPosition(id, result.nextCursor);
    }
    return groupPage(id, ids, position);
  }
  if (!/^[1-9]\d{0,7}$/.test(id)) return { rooms: [], hasMore: false };
  return boardSlice(id, (args.page - 1) * args.size, args.size);
}

function liveRecommendRooms(page, pageSize, cursor) {
  const args = pagingArgs(page, pageSize);
  return hotSlice(args.page, args.size);
}

// 快手搜索只有主播搜索接口：先把主播落到直播间，再当房间返回
function authorList(keyword, page, size) {
  const url = ORIGIN + "live_api/search/author?keyword=" + encodeURIComponent(keyword) +
    "&page=" + page + "&pageSize=" + size;
  const payload = fetchJson(url, 12000);
  const data = (payload && payload.data) || {};
  return Array.isArray(data.list) ? data.list : [];
}

function liveSearchRooms(keyword, page, pageSize, cursor) {
  const kw = String(keyword === null || keyword === undefined ? "" : keyword).trim();
  if (kw === "") return null;
  const args = pagingArgs(page, pageSize);
  const size = Math.min(COUNT_LIMIT, args.size);
  let authors;
  try {
    authors = authorList(kw, args.page, size);
  } catch (error) {
    host.log("快手主播搜索失败：" + error.message);
    return null;
  }
  if (!authors.length) return null; // 搜索接口无结果 → 交宿主本地过滤
  const rooms = [];
  const seen = {};
  let resolved = 0;
  for (const item of authors) {
    const authorId = String((item && item.id) || "").trim();
    if (authorId === "" || seen["a:" + authorId] === true) continue;
    seen["a:" + authorId] = true;
    if (resolved >= SEARCH_RESOLVE) break;
    resolved++;
    let info = null;
    try {
      info = authorRoom(authorId);
    } catch (error) {
      host.log("快手主播房间解析失败：" + authorId + " " + error.message);
    }
    if (!info || !info.stream) continue;
    const roomId = info.stream + "@" + authorId;
    if (seen[roomId] === true) continue;
    seen[roomId] = true;
    const room = { id: roomId, name: info.caption || String(item.name || "").trim() || "快手直播" };
    const logo = roomPoster(info.poster);
    if (logo) room.logo = logo;
    const nick = String(item.name || info.name || "").trim();
    if (nick) room.nick = nick;
    const avatar = roomPoster(item.avatar);
    if (avatar) room.avatar = avatar;
    const city = String(item.cityName || "").trim();
    if (city) room.area = city;
    if (info.living === true) room.liveStatus = true;
    rooms.push(room);
  }
  // 没有任何真实房间时按「不支持」返回 null，让宿主降级到已加载列表的本地过滤
  if (rooms.length === 0) return null;
  return { rooms: rooms, hasMore: authors.length >= size };
}

function liveSearchAnchors(keyword, page, pageSize, cursor) {
  const kw = String(keyword === null || keyword === undefined ? "" : keyword).trim();
  if (kw === "") return null;
  const args = pagingArgs(page, pageSize);
  const size = Math.min(COUNT_LIMIT, args.size);
  let authors;
  try {
    authors = authorList(kw, args.page, size);
  } catch (error) {
    host.log("快手主播搜索失败：" + error.message);
    return null;
  }
  const anchors = [];
  const seen = {};
  let resolved = 0;
  for (const item of authors) {
    const authorId = String((item && item.id) || "").trim();
    if (authorId === "" || seen[authorId] === true) continue;
    if (resolved >= SEARCH_RESOLVE) break;
    resolved++;
    let info = null;
    try {
      info = authorRoom(authorId);
    } catch (error) {
      host.log("快手主播房间解析失败：" + authorId + " " + error.message);
    }
    if (!info || !info.stream) continue;
    seen[authorId] = true;
    const anchor = { id: authorId, name: String(item.name || info.name || authorId), roomId: info.stream + "@" + authorId };
    const avatar = roomPoster(item.avatar);
    if (avatar) anchor.avatar = avatar;
    anchors.push(anchor);
  }
  if (!anchors.length) return null;
  return { anchors: anchors, hasMore: authors.length >= size };
}

// 房间只有 id 时：id 里带作者就直查，不带就先从榜单反查作者
function liveStatus(room) {
  const raw = String((room && room.id) || "").trim();
  if (!raw || raw.length > 160) throw new Error("无效的快手直播间");
  const parts = splitRoomId(raw);
  const author = parts.author || authorOfStream(parts.stream);
  if (!author) return null;
  const info = authorRoom(author);
  if (!info) return null;
  if (info.living !== true) return false;
  return info.hasStream ? true : null;
}

function pickStream(streams, quality) {
  const want = String(quality === null || quality === undefined ? "" : quality).trim();
  if (want !== "") {
    for (const stream of streams) {
      if (streamQid(stream) === want) return stream;
    }
  }
  return streams[0];
}

function withFirst(streams, chosen) {
  const ordered = [chosen];
  for (const stream of streams) {
    if (stream === chosen) continue;
    ordered.push(stream);
  }
  return ordered;
}

function liveQualities(room) {
  const streams = streamsFor(room);
  const list = [];
  const seen = {};
  for (const stream of streams) {
    const id = streamQid(stream);
    if (seen[id] === true) continue;
    seen[id] = true;
    list.push({ id: id, label: String(stream.label || id), rank: Number(stream.rank || stream.level || 0) || 0 });
  }
  list.sort(function (a, b) { return b.rank - a.rank; });
  if (!list.length) return [{ id: "auto", label: "默认线路", rank: 0 }];
  return list;
}

function liveMediaByQuality(room, quality) {
  const streams = streamsFor(room);
  if (!streams.length) throw new Error("这个直播间已下播或没有可播放线路");
  return mediaOf(withFirst(streams, pickStream(streams, quality)));
}

// 断流恢复：先丢掉旧缓存再重新取一次
function liveMediaForRecovery(room, quality) {
  const raw = String((room && room.id) || "").trim();
  if (raw && raw.length <= 160) {
    const key = splitRoomId(raw).key;
    host.cacheSet("ks:v:" + key, "", 1);
    host.cacheSet("ks:u:" + key, "", 1);
  }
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