"use strict";

const ORIGIN = "https://live.kuaishou.com/";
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
  const data = get(ORIGIN + "live_api/home/list").data || {};
  const rooms = new Map();
  for (const label of data.list || []) {
    for (const group of label.gameLiveInfo || []) {
      for (const room of group.liveInfo || []) {
        const id = String(room.id || "");
        if (id && room.living !== false) rooms.set(id, room);
      }
    }
  }
  return rooms;
}

function liveRooms() {
  return Array.from(feed().values()).map(function (room) {
    const id = String(room.id);
    if (room.playUrls) host.cacheSet("room:" + id, JSON.stringify(room.playUrls), 90 * 1000);
    return { id: id, name: String(room.caption || "快手直播"),
      logo: typeof room.poster === "string" ? room.poster : "" };
  });
}

function liveMedia(room) {
  const id = String(room && room.id || "");
  if (!id || id.length > 128) throw new Error("无效的快手直播间");
  const current = feed().get(id);
  const cached = host.cacheGet("room:" + id);
  const plans = current && current.playUrls || (cached ? JSON.parse(String(cached)) : []);
  const urls = [];
  for (const plan of plans) {
    const sets = Array.isArray(plan.adaptationSet) ? plan.adaptationSet : [plan.adaptationSet];
    for (const set of sets) {
      for (const variant of set && set.representation || []) {
        if (variant.hidden !== true) urls.push(variant.url);
      }
    }
  }
  const media = mediaFrom(urls);
  media.chat = { protocol: "kuaishou-feed", url: "https://livev.m.chenzhongtech.com/wap/live/feed", subscribe: id };
  return media;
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
