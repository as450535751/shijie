"use strict";

const API = "https://api.picarto.tv/api/v1/";
const INTERN = "https://ptvintern.picarto.tv/api/";
const REFERER = "https://picarto.tv/";
const UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36";
const channelName = /^[A-Za-z0-9_]{1,64}$/;

function fetchJson(url) {
  var res = host.fetch({
    url: url,
    headers: { "User-Agent": UA, Referer: REFERER, Accept: "application/json" },
    timeoutMs: 12000,
    limit: 4 * 1024 * 1024,
    followRedirects: true,
  });
  var text = String(res.body || "");
  if (!text) return null;
  return JSON.parse(text);
}

function categoryRows() {
  const cached = host.cacheGet("picarto:categories-v2");
  if (cached) {
    try {
      const rows = JSON.parse(String(cached));
      if (Array.isArray(rows)) return rows;
    } catch (error) {
      host.log("Picarto 分类缓存读取失败：" + error.message);
    }
  }
  let rows;
  try {
    const result = fetchJson(INTERN + "languages-categories");
    if (!result || !Array.isArray(result.categories)) throw new Error("分类响应格式无效");
    rows = result.categories;
  } catch (error) {
    const result = fetchJson(API + "categories");
    if (!Array.isArray(result)) throw error;
    rows = result;
  }
  const out = [];
  const seen = new Set();
  for (const row of rows) {
    if (!row || row.adult === true || row.is_active === false) continue;
    const id = String(row.id || "");
    const name = String(row.label || row.name || "").trim();
    if (!/^[1-9]\d*$/.test(id) || !name || seen.has(id)) continue;
    seen.add(id);
    out.push({ id: id, name: name });
  }
  if (out.length) host.cacheSet("picarto:categories-v2", JSON.stringify(out), 60 * 60 * 1000);
  return out;
}

function liveCategories() {
  const children = [{ id: "all", name: "全部直播" }];
  try {
    children.push(...categoryRows());
  } catch (error) {
    host.log("Picarto 分类读取失败：" + error.message);
  }
  return [{ id: "picarto", name: "Picarto", children: children }];
}

function liveRooms(category) {
  const rooms = [];
  const seen = new Set();
  for (let page = 1; page <= 6; page++) {
    const result = liveRoomsPage(category, page, 30);
    for (const room of result.rooms) {
      if (seen.has(room.id)) continue;
      seen.add(room.id);
      rooms.push(room);
    }
    if (!result.hasMore) break;
  }
  return rooms;
}

function pageRoom(it) {
  var name = String((it && it.name) || "");
  if (!channelName.test(name)) return null;
  if (it.online !== true || it.adult !== false) return null;
  var out = { id: name, name: String(it.title || name) };
  var logo = String(it.image_thumbnail || it.avatar || "");
  if (logo) out.logo = logo;
  var avatar = String(it.avatar || "");
  if (avatar) out.avatar = avatar;
  var cats = it.categories || [];
  var area = cats.length ? String(cats[0].name || "") : "";
  if (area) out.area = area;
  if (it.viewers !== undefined && it.viewers !== null) out.watching = Number(it.viewers) || 0;
  out.liveStatus = true;
  return out;
}

function liveRoomsPage(category, page, pageSize, cursor) {
  const id = (category && typeof category === "object" ? String(category.id || "") : String(category || "")).trim();
  const categoryId = id === "" || id === "all" || id === "picarto" ? "" : id;
  if (categoryId && !/^[1-9]\d*$/.test(categoryId)) return { rooms: [], hasMore: false };
  const p = Math.max(1, Math.floor(Number(page)) || 1);
  const size = Math.min(60, Math.max(1, Math.floor(Number(pageSize)) || 30));
  let url = INTERN + "explore?first=" + size + "&page=" + p +
    "&filter_params%5Badult%5D=false&order_by%5Bfield%5D=viewers&order_by%5Border%5D=DESC&type=stream";
  if (categoryId) url += "&filter_params%5Blanguages%5D=&filter_params%5Bcategories%5D=" + encodeURIComponent(categoryId + ": true");
  const data = fetchJson(url);
  const last = Number(data && data.last_page);
  if (!data || !Array.isArray(data.data) || Number(data.current_page) !== p || Number(data.per_page) !== size || !Number.isInteger(last) || last < 1) {
    throw new Error("Picarto 直播列表格式无效");
  }
  const rooms = [];
  const seen = new Set();
  for (const raw of data.data) {
    if (categoryId && (!raw || !Array.isArray(raw.categories) || !raw.categories.some(function (item) { return String(item && item.id) === categoryId; }))) continue;
    const room = pageRoom(raw);
    if (!room || seen.has(room.id.toLowerCase())) continue;
    seen.add(room.id.toLowerCase());
    rooms.push(room);
  }
  return { rooms: rooms, hasMore: p < last };
}

// 没有公开搜索接口：交给宿主按已加载数据本地过滤
function liveSearchRooms(keyword, page, pageSize, cursor) {
  return null;
}

function liveStatus(room) {
  var id = String((room && room.id) || "");
  if (!channelName.test(id)) throw new Error("无效的 Picarto 频道");
  // 网络错误直接抛，避免把请求失败当成「未开播」
  var data = fetchJson(INTERN + "channel/detail/" + encodeURIComponent(id));
  var channel = data && data.channel;
  if (!channel) return false;
  return channel.online === true;
}

// 单码率 HLS：只给一档
function liveQualities(room) {
  var id = String((room && room.id) || "");
  if (!channelName.test(id)) throw new Error("无效的 Picarto 频道");
  return [{ id: "auto", label: "默认", rank: 1 }];
}

// master 展开：取带 RESOLUTION 的视频变体，剔除纯音频；单变体直接给媒体清单
function expandMaster(masterUrl, text) {
  var list = [];
  var base = /^(https?:\/\/[^/]+)/i.exec(masterUrl);
  var dir = masterUrl.replace(/[?#].*$/, "").replace(/\/[^/]*$/, "/");
  var pending = "";
  var lines = text.split(/\r?\n/);
  for (var i = 0; i < lines.length; i++) {
    var line = String(lines[i] || "").trim();
    if (line === "") continue;
    if (line.indexOf("#EXT-X-STREAM-INF") === 0) { pending = line; continue; }
    if (line.charAt(0) === "#" || pending === "") continue;
    var address = line;
    if (address.charAt(0) === "/") address = (base ? base[1] : "") + address;
    else if (!/^https?:\/\//i.test(address)) address = dir + address;
    var hit = /RESOLUTION=(\d+)x(\d+)/i.exec(pending);
    var item = { url: address, height: hit ? Number(hit[2]) : 0 };
    if (!/\/audio\//i.test(address) && !/_audio\.m3u8/i.test(address)) list.push(item);
    pending = "";
  }
  return list;
}

function takeStream(id) {
  var data = fetchJson(INTERN + "channel/detail/" + encodeURIComponent(id));
  var channel = data && data.channel;
  if (!channel || channel.online !== true) throw new Error("此频道当前没有可播放的直播");
  var edge = data.getLoadBalancerUrl && data.getLoadBalancerUrl.origin;
  var streams = (data.getMultiStreams && data.getMultiStreams.streams) || [];
  var stream = null;
  for (var i = 0; i < streams.length; i++) {
    if (String(streams[i].name || "").toLowerCase() === id.toLowerCase()) {
      stream = streams[i];
      break;
    }
  }
  var key = stream && stream.stream_name;
  if (!/^[a-z0-9-]{1,63}$/.test(String(edge || "")) || !/^[a-zA-Z0-9_+-]{1,150}$/.test(String(key || ""))) {
    throw new Error("Picarto 未返回有效的直播线路");
  }
  var master = "https://" + edge + ".picarto.tv/stream/hls/" + encodeURIComponent(key) + "/index.m3u8";
  var media = {
    url: master,
    referer: REFERER,
    userAgent: UA,
    chat: { protocol: "picarto-json", url: "wss://chat.picarto.tv/chat/", subscribe: id },
  };
  var text = "";
  try {
    var res = host.fetch({
      url: master,
      headers: { "User-Agent": UA, Referer: REFERER },
      timeoutMs: 10000,
      limit: 512 * 1024,
      followRedirects: true,
      anyStatus: true,
    });
    text = String(res.body || "");
  } catch (e) {
    text = "";
  }
  if (text.indexOf("#EXTM3U") === 0 && text.indexOf("#EXT-X-STREAM-INF") >= 0) {
    var variants = expandMaster(master, text);
    if (variants.length > 0) {
      variants.sort(function (a, b) { return b.height - a.height; });
      media.url = variants[0].url;
      if (variants[0].height > 0) media.qualityLabel = variants[0].height + "P";
      var rest = [];
      for (var k = 1; k < variants.length; k++) rest.push({ url: variants[k].url });
      if (rest.length > 0) media.variants = rest;
    }
  }
  return media;
}

function liveMedia(room) {
  var id = String((room && room.id) || "");
  if (!channelName.test(id)) throw new Error("无效的 Picarto 频道");
  return takeStream(id);
}

function liveMediaByQuality(room, quality) {
  var id = String((room && room.id) || "");
  if (!channelName.test(id)) throw new Error("无效的 Picarto 频道");
  // 单码率：档位只做展示，取流与默认档一致
  return takeStream(id);
}

function liveMediaForRecovery(room, quality) {
  var id = String((room && room.id) || "");
  if (!channelName.test(id)) throw new Error("无效的 Picarto 频道");
  host.cacheSet("picarto:recover:" + id, String(Date.now()), 1);
  return takeStream(id);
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
  liveSearchRooms: liveSearchRooms,
  liveStatus: liveStatus,
  liveQualities: liveQualities,
  liveMediaByQuality: liveMediaByQuality,
  liveMediaForRecovery: liveMediaForRecovery,
};
