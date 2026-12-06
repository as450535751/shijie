"use strict";

// 抖音直播（live.douyin.com）
// 分类来自首页 RSC 载荷里的 categoryData（partition 一级 + 二级游戏分区）。
// 房间来自 webcast/web/partition/detail/room/v2/，count 上限 20，offset 可无限翻页（无需 a_bogus，留空即可）。
// 契约：liveRooms 无 page 参数，这里在函数内循环多页合并去重。

const ORIGIN = "https://live.douyin.com/";
const UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
const COUNT = 20;
const MAX_PAGES = 7;
const HOT_PAGES = 4;
const CACHE_TTL = 6 * 60 * 60 * 1000;
const CATEGORY_TTL = 60 * 60 * 1000;
const IDX_LIMIT = 600;
const HOT_PARTS = [["103", "4"], ["102", "4"], ["101", "4"]];
const FLV_ORDER = ["FULL_HD1", "HD1", "SD1", "SD2"];
const QUALITY_LABEL = { FULL_HD1: "超清", HD1: "高清", SD1: "标清", SD2: "流畅" };

const FALLBACK_CATEGORIES = [
  { id: "hot", name: "热门推荐" },
  { id: "101,4", name: "聊天" },
  { id: "102,4", name: "音乐" },
  { id: "103,4", name: "游戏", children: [
    { id: "1010045,1", name: "王者荣耀" },
    { id: "1010032,1", name: "和平精英" },
    { id: "1010014,1", name: "英雄联盟" },
    { id: "1011032,1", name: "三角洲行动" },
    { id: "1010017,1", name: "无畏契约" },
    { id: "1010026,1", name: "绝地求生" },
    { id: "1010042,1", name: "火影忍者手游" },
    { id: "1010146,1", name: "QQ飞车端游" }
  ] },
  { id: "104,4", name: "二次元" },
  { id: "105,4", name: "舞蹈" },
  { id: "106,4", name: "文化" },
  { id: "107,4", name: "生活" },
  { id: "108,4", name: "运动" }
];

function fetchTextOnce(url, timeoutMs) {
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
    timeoutMs: timeoutMs || 15000,
    limit: 8 * 1024 * 1024,
    followRedirects: true,
    anyStatus: true
  });
  if (response.status >= 400) throw new Error("HTTP " + response.status + " " + url);
  return String(response.body || "");
}

// 抖音对同一出口 IP 偶发 403/429，单次失败不代表房间不可播，重试一次再判定
function fetchText(url, timeoutMs) {
  let lastError = null;
  for (let attempt = 0; attempt < 2; attempt++) {
    try {
      return fetchTextOnce(url, timeoutMs);
    } catch (error) {
      lastError = error;
      if (attempt === 0) {
        host.log("抖音取页重试：" + url + " " + error.message);
      }
    }
  }
  throw lastError;
}

function fetchJson(url, timeoutMs) {
  const text = fetchText(url, timeoutMs);
  if (!text) throw new Error("空响应 " + url);
  return JSON.parse(text);
}

// ---------- 分类 ----------

function extractCategoryData(html) {
  const marker = html.indexOf("categoryData");
  if (marker < 0) return [];
  const start = html.indexOf("[", marker);
  if (start < 0) return [];
  let depth = 0;
  let end = -1;
  for (let index = start; index < html.length; index++) {
    const ch = html.charAt(index);
    if (ch === "[") depth++;
    else if (ch === "]") {
      depth--;
      if (depth === 0) {
        end = index + 1;
        break;
      }
    }
  }
  if (end < 0) return [];
  const raw = html.slice(start, end).replace(/\\"/g, "\"").replace(/\\\\/g, "\\");
  try {
    const data = JSON.parse(raw);
    return Array.isArray(data) ? data : [];
  } catch (error) {
    host.log("抖音分类载荷解析失败：" + error.message);
    return [];
  }
}

function partitionIdOf(partition) {
  const pid = String((partition && partition.id_str) || "").trim();
  const type = String((partition && partition.type) || "").trim();
  if (!/^\d+$/.test(pid) || !/^\d+$/.test(type)) return "";
  return pid + "," + type;
}

function readCategories() {
  const cacheKey = "dy:cats-v2";
  const cached = host.cacheGet(cacheKey);
  if (cached) {
    try {
      const list = JSON.parse(String(cached));
      if (Array.isArray(list) && list.length > 1) return list;
    } catch (error) {
      host.log("抖音分类缓存解析失败，重新拉取");
    }
  }
  const list = [{ id: "hot", name: "热门推荐" }];
  try {
    const html = fetchText(ORIGIN + "?from_nav=1", 15000);
    list.push(...partitionCategories(extractCategoryData(html)));
  } catch (error) {
    host.log("抖音分类拉取失败：" + error.message);
  }
  if (list.length === 1) return FALLBACK_CATEGORIES.slice();
  host.cacheSet(cacheKey, JSON.stringify(list), CATEGORY_TTL);
  return list;
}

function partitionCategories(rows) {
  const categories = [];
  const seen = new Set();
  for (const row of rows) {
    const partition = (row && row.partition) || {};
    const id = partitionIdOf(partition);
    const name = String(partition.title || "").trim();
    if (!id || !name || seen.has(id)) continue;
    seen.add(id);
    const children = partitionCategories(row.sub_partition || []);
    categories.push({ id: id, name: name, children: children.filter(function (child) {
      return child.id !== id;
    }) });
  }
  return categories;
}

function liveCategories() {
  return readCategories();
}

// ---------- 房间 ----------

function partitionUrl(pid, ptype, offset, count) {
  const query = [
    "aid=6383", "app_name=douyin_web", "live_id=1", "device_platform=web",
    "language=zh-CN", "enter_from=web_live", "cookie_enabled=true",
    "screen_width=1980", "screen_height=1080", "browser_language=zh-CN",
    "browser_platform=Win32", "browser_name=Edge", "browser_version=125.0.0.0",
    "browser_online=true", "count=" + count, "offset=" + offset,
    "partition=" + pid, "partition_type=" + ptype, "req_from=2", "a_bogus="
  ];
  return ORIGIN + "webcast/web/partition/detail/room/v2/?" + query.join("&");
}

function flvOf(streamUrl) {
  const flv = (streamUrl && streamUrl.flv_pull_url) || {};
  const hls = (streamUrl && streamUrl.hls_pull_url_map) || {};
  const out = [];
  const seen = {};
  for (const key of FLV_ORDER) {
    const url = String(flv[key] || "").trim();
    if (!/^https?:\/\//i.test(url) || seen[url] === true) continue;
    seen[url] = true;
    out.push({
      url: url,
      label: QUALITY_LABEL[key] || "线路 " + key,
      qid: key,
      rank: FLV_ORDER.length - FLV_ORDER.indexOf(key)
    });
  }
  for (const key of FLV_ORDER) {
    const url = String(hls[key] || "").trim();
    if (!/^https?:\/\//i.test(url) || seen[url] === true) continue;
    seen[url] = true;
    out.push({ url: url, label: "HLS " + (QUALITY_LABEL[key] || key), qid: key, rank: 0 });
  }
  const preferred = String((streamUrl && streamUrl.default_resolution) || "").trim();
  const preferredUrl = preferred ? String(flv[preferred] || "").trim() : "";
  if (preferredUrl) {
    let index = -1;
    for (let cursor = 0; cursor < out.length; cursor++) {
      if (out[cursor].url === preferredUrl) {
        index = cursor;
        break;
      }
    }
    if (index > 0) out.unshift(out.splice(index, 1)[0]);
  }
  return out;
}

function firstImage(image) {
  const list = (image && image.url_list) || [];
  for (const url of list) {
    const text = String(url || "").trim();
    if (/^https?:\/\//i.test(text)) return text;
  }
  return "";
}

function roomShape(room, webRid) {
  const rid = String(webRid || room.web_rid || room.id_str || "").trim();
  if (!rid) return null;
  const owner = room.owner || {};
  const title = String(room.title || owner.nickname || "").replace(/\s+/g, " ").trim();
  const shaped = {
    id: rid,
    name: title || "抖音直播",
    logo: firstImage(room.cover) || firstImage(owner.avatar_thumb)
  };
  const nick = String(owner.nickname || "").trim();
  if (nick) shaped.nick = nick;
  const avatar = firstImage(owner.avatar_thumb);
  if (avatar) shaped.avatar = avatar;
  const watching = Number(room.user_count || 0) || 0;
  if (watching > 0) shaped.watching = watching;
  // 分区列表里既有在播也有已下播：有流地址或 status==2 才算在播；
  // 没流地址不代表下播（列表可能缺流），此时不写 liveStatus，交给 liveStatus() 查房间页
  const live = flvOf(room.stream_url).length > 0 || Number(room.status) === 2;
  if (live) {
    shaped.liveStatus = true;
    host.cacheSet("dy:st:" + rid, "1", 5 * 60 * 1000);
  }
  return shaped;
}

// 分区列表每次重新抽样，房间翻页后不一定还能被重新扫到；所以把流地址落盘，重启后仍可取。
function loadIndex() {
  const raw = host.loadState("dy:urls");
  if (!raw) return {};
  try {
    const map = JSON.parse(String(raw));
    return map && typeof map === "object" ? map : {};
  } catch (error) {
    return {};
  }
}

function persistIndex(batch) {
  const fresh = Object.keys(batch || {});
  if (!fresh.length) return;
  const map = loadIndex();
  for (const key of fresh) map[key] = batch[key];
  const keys = Object.keys(map);
  if (keys.length > IDX_LIMIT) {
    for (let index = 0; index < keys.length - IDX_LIMIT; index++) delete map[keys[index]];
  }
  try {
    host.saveState("dy:urls", JSON.stringify(map));
  } catch (error) {
    host.log("抖音播放索引写入失败：" + error.message);
  }
}

function cacheStreams(rid, streams) {
  const key = String(rid || "").trim();
  if (!key || !streams.length) return;
  host.cacheSet("dy:u:" + key, streams[0].url, CACHE_TTL);
  const brief = [];
  for (let index = 0; index < streams.length && brief.length < 8; index++) {
    const stream = streams[index];
    brief.push({
      url: stream.url,
      label: stream.label || "线路",
      qid: String(stream.qid || "auto"),
      rank: Number(stream.rank || 0) || 0
    });
  }
  host.cacheSet("dy:v:" + key, JSON.stringify(brief), CACHE_TTL);
}

function remember(room, rid, batch) {
  const key = String(rid || "").trim();
  if (!key) return;
  const streams = flvOf(room.stream_url);
  if (!streams.length) return;
  cacheStreams(key, streams);
  if (batch) batch[key] = streams[0].url;
}

function partitionPage(pid, ptype, offset) {
  try {
    const payload = fetchJson(partitionUrl(pid, ptype, offset, COUNT), 12000);
    const data = (payload && payload.data) || {};
    return { items: Array.isArray(data.data) ? data.data : [], raw: payload };
  } catch (error) {
    host.log("抖音分区 " + pid + "," + ptype + " offset=" + offset + " 失败：" + error.message);
    return { items: [], raw: null };
  }
}

function collectPartition(pid, ptype, pages, into, order, batch) {
  let offset = 0;
  for (let page = 1; page <= pages; page++) {
    const result = partitionPage(pid, ptype, offset);
    if (!result.items.length) break;
    for (const entry of result.items) {
      const room = (entry && entry.room) || entry;
      if (!room) continue;
      const shaped = roomShape(room, entry && entry.web_rid);
      if (!shaped || order[shaped.id] === true) continue;
      order[shaped.id] = true;
      into.push(shaped);
      remember(room, shaped.id, batch);
    }
    offset += COUNT;
  }
  return into.length;
}

function feedRooms(into, order, batch) {
  const url = ORIGIN + "webcast/feed/?aid=6383&app_name=douyin_web&need_map=1&is_draw=1&inner_from_drawer=0"
    + "&enter_source=web_homepage_hot_web_live_card&source_key=web_homepage_hot_web_live_card";
  try {
    const payload = fetchJson(url, 12000);
    const entries = (payload && payload.data) || [];
    if (!Array.isArray(entries)) return into.length;
    for (const entry of entries) {
      const room = (entry && entry.data) || {};
      const shaped = roomShape(room, entry && entry.web_rid);
      if (!shaped || order[shaped.id] === true) continue;
      order[shaped.id] = true;
      into.push(shaped);
      remember(room, shaped.id, batch);
    }
  } catch (error) {
    host.log("抖音推荐流失败：" + error.message);
  }
  return into.length;
}

function hotRooms() {
  const rooms = [];
  const order = {};
  const batch = {};
  // 先走分区（翻页更稳），再补一轮推荐流
  for (const pair of HOT_PARTS) collectPartition(pair[0], pair[1], HOT_PAGES, rooms, order, batch);
  feedRooms(rooms, order, batch);
  persistIndex(batch);
  return rooms;
}

function categoryIdOf(category) {
  if (typeof category === "string") return category.trim();
  if (category && typeof category === "object") {
    const value = category.id === undefined || category.id === null ? "" : category.id;
    return String(value).trim();
  }
  return "";
}

function liveRooms(category) {
  const { id, pid, ptype } = decodeCategory(category);
  if (id === "hot") return hotRooms();
  if (!pid) throw new Error("无效的抖音分类");
  const rooms = [];
  const batch = {};
  collectPartition(pid, ptype, MAX_PAGES, rooms, {}, batch);
  persistIndex(batch);
  if (!rooms.length) throw new Error("这个分类暂时没有正在直播的房间");
  return rooms;
}

// ---------- 播放 ----------

function mediaOf(streams) {
  const list = [];
  const seen = {};
  for (const stream of streams) {
    const url = String((stream && stream.url) || "").trim();
    if (!/^https?:\/\//i.test(url) || seen[url] === true) continue;
    seen[url] = true;
    list.push({ url: url, label: stream.label || "线路" });
  }
  if (!list.length) throw new Error("这个直播间当前没有可播放线路");
  const variants = [];
  for (let index = 1; index < list.length && variants.length < 5; index++) {
    variants.push({ url: list[index].url, qualityLabel: String(list[index].label || "线路") });
  }
  // 抖音直链多为 http://，部分设备会禁明文流量；同时给一条 https 备用线路
  const primary = list[0].url;
  if (/^http:\/\//i.test(primary)) {
    const secure = primary.replace(/^http:\/\//i, "https://");
    if (seen[secure] !== true) variants.push({ url: secure, qualityLabel: "HTTPS" });
  }
  const media = { url: primary, userAgent: UA, referer: ORIGIN };
  if (variants.length) media.variants = variants;
  return media;
}

function scanStreams(rid) {
  // 分区列表每次都重新抽样，单轮容易漏；冷缓存时多扫两轮提高命中率
  for (let round = 0; round < 2; round++) {
  for (const pair of HOT_PARTS) {
    for (let page = 0; page < 4; page++) {
      const result = partitionPage(pair[0], pair[1], page * COUNT);
      if (!result.items.length) break;
      for (const entry of result.items) {
        const room = (entry && entry.room) || entry;
        if (!room) continue;
        const key = String((entry && entry.web_rid) || room.web_rid || room.id_str || "").trim();
        if (key !== rid) continue;
        const streams = flvOf(room.stream_url);
        if (streams.length) return streams;
      }
    }
  }
  }
  for (let draw = 0; draw < 3; draw++) {
    try {
      const url = ORIGIN + "webcast/feed/?aid=6383&app_name=douyin_web&need_map=1&is_draw=1"
        + "&enter_source=web_homepage_hot_web_live_card&source_key=web_homepage_hot_web_live_card";
      const payload = fetchJson(url, 12000);
      const entries = (payload && payload.data) || [];
      if (!Array.isArray(entries)) continue;
      for (const entry of entries) {
        const room = (entry && entry.data) || {};
        const key = String((entry && entry.web_rid) || room.web_rid || room.id_str || "").trim();
        if (key !== rid) continue;
        return flvOf(room.stream_url);
      }
    } catch (error) {
      host.log("抖音播放兜底失败：" + error.message);
    }
  }
  return [];
}

function cachedStreamList(rid) {
  const cached = host.cacheGet("dy:v:" + rid);
  if (cached) {
    try {
      const list = JSON.parse(String(cached));
      if (Array.isArray(list) && list.length) return list;
    } catch (error) {
      host.log("抖音线路缓存解析失败：" + error.message);
    }
  }
  const single = host.cacheGet("dy:u:" + rid);
  if (single) return [{ url: String(single), label: "默认线路", qid: "auto", rank: 0 }];
  const indexed = loadIndex()[rid];
  if (indexed) return [{ url: String(indexed), label: "默认线路", qid: "auto", rank: 0 }];
  return [];
}

// 房间页 SSR 里带着完整 roomInfo（status + 最新流地址），比扫分区更准
function unescapeJsonText(raw) {
  let out = "";
  for (let index = 0; index < raw.length; index++) {
    const ch = raw.charAt(index);
    if (ch !== "\\") { out += ch; continue; }
    const next = raw.charAt(index + 1);
    if (next === "u") { out += String.fromCharCode(parseInt(raw.substr(index + 2, 4), 16)); index += 5; continue; }
    if (next === "n") { out += "\n"; index++; continue; }
    if (next === "r") { out += "\r"; index++; continue; }
    if (next === "t") { out += "\t"; index++; continue; }
    out += next;
    index++;
  }
  return out;
}

function extractRoomInfo(html) {
  let at = -1;
  let tries = 0;
  while ((at = html.indexOf("roomInfo", at + 1)) >= 0 && tries < 10) {
    tries++;
    const start = html.indexOf("{", at);
    if (start < 0) continue;
    let depth = 0;
    let end = -1;
    for (let index = start; index < html.length && index < start + 400000; index++) {
      const ch = html.charAt(index);
      if (ch === "\\") { index++; continue; }
      if (ch === "{") depth++;
      else if (ch === "}") {
        depth--;
        if (depth === 0) { end = index + 1; break; }
      }
    }
    if (end < 0) continue;
    let parsed = null;
    try {
      parsed = JSON.parse(unescapeJsonText(html.slice(start, end)));
    } catch (error) {
      continue;
    }
    if (parsed && parsed.room && parsed.room.id_str) return parsed.room;
  }
  return null;
}

// 返回 null = 页面里没有房间数据（未开播/房间不存在），网络错误向上抛
function roomPageInfo(rid) {
  const html = fetchText(ORIGIN + encodeURIComponent(rid), 15000);
  // fetched 区分「页面没取到（网络/风控）」和「页面取到了但这个房间没数据」：
  // 后者说明房间不存在或已关闭，必须立刻失败，不能再去做代价很大的分区扫描。
  const fetched = html !== "";
  const room = fetched ? extractRoomInfo(html) : null;
  if (!room) {
    // size 用来区分「真·房间不存在」与「被风控/挑战页顶掉」：
    // 正常房间页体积很大；挑战页或空壳页很小，后者仍值得走分区扫描兜底。
    return { fetched: fetched, found: false, size: html.length, status: 0, living: false,
      title: "", nick: "", watching: 0, streams: [] };
  }
  const streams = flvOf(room.stream_url);
  if (streams.length) cacheStreams(rid, streams);
  return {
    fetched: true,
    found: true,
    size: html.length,
    status: Number(room.status) || 0,
    living: Number(room.status) === 2 || streams.length > 0,
    title: String(room.title || "").trim(),
    nick: String((room.owner || {}).nickname || "").trim(),
    watching: Number(room.user_count || 0) || 0,
    streams: streams
  };
}

// 统一取流入口：缓存 → 房间页 → 分区扫描；拿到就回写缓存与索引
function streamsFor(rid) {
  const key = String(rid || "").trim();
  const cached = cachedStreamList(key);
  if (cached.length) return cached;
  let info = null;
  try {
    info = roomPageInfo(key);
  } catch (error) {
    // 房间页被风控/超时：不要直接失败，交给分区扫描兜底
    host.log("抖音房间页失败，改走分区扫描：" + error.message);
    info = null;
  }
  if (info && info.streams.length) return info.streams;
  if (info === null) {
    const scanned = scanStreams(key);
    if (!scanned.length) return [];
    cacheStreams(key, scanned);
    const batch0 = {};
    batch0[key] = scanned[0].url;
    persistIndex(batch0);
    return scanned;
  }
  if (info.fetched) {
    // 页面正常且明确未开播 → 直接失败
    if (info.found && !info.living) return [];
    // 页面正常、体积也正常，但里面没有这个房间 → 房间不存在，直接失败
    if (!info.found && Number(info.size || 0) > 400000) return [];
    // 否则视为「被风控/挑战页顶掉」，继续走分区扫描兜底
  }
  const streams = scanStreams(key);
  if (!streams.length) return [];
  cacheStreams(key, streams);
  const batch = {};
  batch[key] = streams[0].url;
  persistIndex(batch);
  return streams;
}

function liveMedia(room) {
  const rid = String((room && room.id) || "").trim();
  if (!isDigits(rid, 32)) throw new Error("无效的抖音直播间");
  const streams = streamsFor(rid);
  if (!streams.length) throw new Error("这个直播间已下播或没有可播放线路");
  return mediaOf(streams);
}

// ===================== 可选导出：分页 / 搜索 / 状态 / 清晰度 =====================

function isDigits(value, maxLength) {
  const text = String(value === null || value === undefined ? "" : value).trim();
  if (text === "" || text.length > (maxLength || 32)) return false;
  for (let index = 0; index < text.length; index++) {
    const code = text.charCodeAt(index);
    if (code < 48 || code > 57) return false;
  }
  return true;
}

function pagingArgs(page, pageSize) {
  const p = Math.floor(Number(page) || 1);
  const size = Math.floor(Number(pageSize) || COUNT);
  return {
    page: p > 0 ? p : 1,
    size: Math.min(100, size > 0 ? size : COUNT)
  };
}

function decodeCategory(category) {
  const id = categoryIdOf(category) || "hot";
  const match = /^(\d{1,20})(?:,(\d{1,4}))?$/.exec(id);
  return { id: id, pid: match ? match[1] : "", ptype: match ? match[2] || "4" : "" };
}

function partitionSlice(pid, ptype, skip, want, batch) {
  const rooms = [];
  const seen = new Set();
  let offset = Math.floor(skip / COUNT) * COUNT;
  let drop = skip - offset;
  let remaining = want;
  let more = true;
  while (more && remaining > 0) {
    const result = partitionPage(pid, ptype, offset);
    const end = Math.min(result.items.length, drop + remaining);
    for (const entry of result.items.slice(drop, end)) {
      const room = (entry && entry.room) || entry;
      if (!room) continue;
      const shaped = roomShape(room, entry && entry.web_rid);
      if (!shaped || seen.has(shaped.id)) continue;
      seen.add(shaped.id);
      rooms.push(shaped);
      remember(room, shaped.id, batch);
    }
    const data = (result.raw && result.raw.data) || {};
    const next = data.has_more === undefined ? data.hasMore : data.has_more;
    more = end < result.items.length || (result.items.length > 0 && (next === undefined ? result.items.length >= COUNT : next === 1 || next === true));
    remaining -= Math.min(COUNT - drop, remaining);
    offset += COUNT;
    drop = 0;
  }
  return { rooms: rooms, hasMore: more };
}

function hotSlice(page, size) {
  const rooms = [];
  const seen = new Set();
  const batch = {};
  let more = false;
  const count = Math.min(size, HOT_PARTS.length);
  for (let i = 0; i < count; i++) {
    const pair = HOT_PARTS[i];
    const perPart = Math.floor(size / count) + (i < size % count ? 1 : 0);
    const slice = partitionSlice(pair[0], pair[1], (page - 1) * perPart, perPart, batch);
    for (const room of slice.rooms) {
      if (seen.has(room.id)) continue;
      seen.add(room.id);
      rooms.push(room);
    }
    more = more || slice.hasMore;
  }
  persistIndex(batch);
  return { rooms: rooms, hasMore: more };
}

function liveRoomsPage(category, page, pageSize, cursor) {
  const args = pagingArgs(page, pageSize);
  const cat = decodeCategory(category);
  if (cat.id === "hot") return hotSlice(args.page, args.size);
  if (!cat.pid) return { rooms: [], hasMore: false };
  const batch = {};
  const slice = partitionSlice(cat.pid, cat.ptype, (args.page - 1) * args.size, args.size, batch);
  persistIndex(batch);
  return slice;
}

function liveRecommendRooms(page, pageSize, cursor) {
  const args = pagingArgs(page, pageSize);
  return hotSlice(args.page, args.size);
}

// 抖音直播搜索要 a_bogus 签名 + 登录态（未登录直接 status_code 2483），
// 这里不做伪结果，交宿主降级成本地过滤。
function liveSearchRooms(keyword, page, pageSize, cursor) {
  return null;
}

function findRoomStatus(rid) {
  for (const pair of HOT_PARTS) {
    for (let step = 0; step < 3; step++) {
      const payload = fetchJson(partitionUrl(pair[0], pair[1], step * COUNT, COUNT), 12000);
      const items = ((payload && payload.data) || {}).data || [];
      if (!Array.isArray(items) || !items.length) break;
      for (const entry of items) {
        const room = (entry && entry.room) || entry;
        if (!room) continue;
        const key = String((entry && entry.web_rid) || room.web_rid || room.id_str || "").trim();
        if (key !== rid) continue;
        const live = flvOf(room.stream_url).length > 0 || Number(room.status) === 2;
        host.cacheSet("dy:st:" + rid, live ? "1" : "0", 5 * 60 * 1000);
        return live;
      }
    }
  }
  return null;
}

function liveStatus(room) {
  const rid = String((room && room.id) || "").trim();
  if (!isDigits(rid, 32)) throw new Error("无效的抖音直播间");
  const cached = String(host.cacheGet("dy:st:" + rid) || "");
  if (cached === "1") return true;
  if (cached === "0") return false;
  let info;
  try {
    info = roomPageInfo(rid);
  } catch (error) {
    return findRoomStatus(rid);
  }
  if (!info.found) {
    if (info.fetched) {
      host.cacheSet("dy:st:" + rid, "0", 5 * 60 * 1000);
      return false;
    }
    return findRoomStatus(rid);
  }
  host.cacheSet("dy:st:" + rid, info.living ? "1" : "0", 5 * 60 * 1000);
  return info.living;
}

function pickStream(streams, quality) {
  const want = String(quality === null || quality === undefined ? "" : quality).trim();
  if (want !== "") {
    for (const stream of streams) {
      const id = String((stream && stream.qid) || "auto");
      if (id === want) return stream;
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
  const rid = String((room && room.id) || "").trim();
  if (!isDigits(rid, 32)) throw new Error("无效的抖音直播间");
  const streams = streamsFor(rid);
  const list = [];
  const seen = {};
  for (const stream of streams) {
    const id = String((stream && stream.qid) || "auto");
    if (seen[id] === true) continue;
    seen[id] = true;
    list.push({ id: id, label: String(stream.label || id), rank: Number(stream.rank || 0) || 0 });
  }
  list.sort(function (a, b) { return b.rank - a.rank; });
  if (!list.length) return [{ id: "auto", label: "默认线路", rank: 0 }];
  return list;
}

function liveMediaByQuality(room, quality) {
  const rid = String((room && room.id) || "").trim();
  if (!isDigits(rid, 32)) throw new Error("无效的抖音直播间");
  const streams = streamsFor(rid);
  if (!streams.length) throw new Error("这个直播间已下播或没有可播放线路");
  return mediaOf(withFirst(streams, pickStream(streams, quality)));
}

// 断流恢复：先丢旧缓存，再从房间页拿一份最新流（失败再重扫分区）
function liveMediaForRecovery(room, quality) {
  const rid = String((room && room.id) || "").trim();
  if (!isDigits(rid, 32)) throw new Error("无效的抖音直播间");
  host.cacheSet("dy:v:" + rid, "", 1);
  host.cacheSet("dy:u:" + rid, "", 1);
  const info = roomPageInfo(rid);
  let streams = info && info.streams.length ? info.streams : [];
  if (!streams.length) streams = scanStreams(rid);
  if (streams.length) {
    cacheStreams(rid, streams);
    const batch = {};
    batch[rid] = streams[0].url;
    persistIndex(batch);
  }
  const list = streams.length ? streams : cachedStreamList(rid);
  if (!list.length) throw new Error("这个直播间已下播或没有可播放线路");
  return mediaOf(withFirst(list, pickStream(list, quality)));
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
  liveStatus: liveStatus,
  liveQualities: liveQualities,
  liveMediaByQuality: liveMediaByQuality,
  liveMediaForRecovery: liveMediaForRecovery,
};