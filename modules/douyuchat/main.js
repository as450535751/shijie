"use strict";

const ORIGIN = "https://www.douyu.com/";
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

function liveRooms() {
  const data = get("https://www.douyu.com/japi/weblist/apinc/allpage/6/1").data || {};
  return (data.rl || []).filter(row => /^\d+$/.test(String(row.rid || "")))
    .map(row => ({id:String(row.rid),name:String(row.rn || row.nn),logo:String(row.rs16 || "")}));
}
function liveMedia(room) {
  return { url:"", chat:{protocol:"douyu-stt",url:"wss://danmuproxy.douyu.com:8506/",subscribe:String(room.id)} };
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
