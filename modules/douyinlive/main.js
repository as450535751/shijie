"use strict";

const ORIGIN = "https://live.douyin.com/";
const UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/131.0.0.0 Safari/537.36";

function get(url) {
  const response = host.fetch({
    url: url, headers: { "User-Agent": UA, Referer: ORIGIN },
    timeoutMs: 12000, limit: 6 * 1024 * 1024, followRedirects: true,
  });
  return JSON.parse(String(response.body || ""));
}

function liveCategories() {
  return [{ id: "recommended", name: "推荐直播" }];
}

function mediaFrom(urls) {
  const seen = new Set();
  const variants = [];
  for (const value of urls) {
    const url = typeof value === "string" ? value.trim() : "";
    if (!/^(?:https?|rtmps?):\/\//i.test(url) || seen.has(url)) continue;
    seen.add(url);
    variants.push({ url: url });
  }
  if (!variants.length) throw new Error("此频道暂未返回可播放的直播线路");
  return { url: variants[0].url, userAgent: UA, referer: ORIGIN, variants: variants.slice(1) };
}


function feed() {
  const result = get(ORIGIN + "webcast/feed/?aid=6383&app_name=douyin_web&device_platform=web&count=20");
  return (Array.isArray(result.data) ? result.data : []).map(function (entry) {
    return entry.data || {};
  }).filter(function (room) {
    return /^\d+$/.test(String(room.id_str || "")) && Number(room.status) === 2;
  });
}

function liveRooms() {
  return feed().map(function (room) {
    const id = String(room.id_str);
    const stream = room.stream_url;
    if (stream) host.cacheSet("room:" + id, JSON.stringify(stream), 2 * 60 * 1000);
    return { id: id, name: String(room.title || "抖音直播"),
      logo: String((room.cover && room.cover.url_list || [])[0] || "") };
  });
}

function liveMedia(room) {
  const id = String(room && room.id || "");
  if (!/^\d+$/.test(id)) throw new Error("无效的抖音直播间");
  const cached = host.cacheGet("room:" + id);
  let stream = cached ? JSON.parse(String(cached)) : null;
  if (!stream) {
    const result = get("https://webcast.amemv.com/webcast/room/reflow/info/?type_id=0&live_id=1&app_id=1128&room_id=" + id);
    const data = result.data || {};
    const current = data.room || data;
    if (Number(current.status) === 2) stream = current.stream_url;
  }
  if (!stream) {
    const current = feed().find(function (item) { return item.id_str === id; });
    stream = current && current.stream_url;
  }
  const value = stream || {};
  return mediaFrom(Object.values(value.hls_pull_url_map || {}).concat(
    [value.hls_pull_url], Object.values(value.flv_pull_url || {}), [value.rtmp_pull_url]));
}


module.exports = {
  categories: liveCategories,
  catalogPage: function () { return { items: [], hasMore: false }; },
  detail: function () { throw new Error("请从直播频道打开"); },
  resolveMedia: function () { throw new Error("请从直播频道打开"); },
  liveCategories: liveCategories,
  liveRooms: liveRooms,
  liveMedia: liveMedia,
};
