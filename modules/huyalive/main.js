"use strict";

const ORIGIN = "https://www.huya.com/";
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


function liveRooms() {
  const result = get(ORIGIN + "cache.php?m=LiveList&do=getLiveListByPage&tagAll=0&page=1");
  const data = result.data || {};
  return (data.datas || []).filter(function (room) {
    return /^\d+$/.test(String(room.profileRoom || "")) && !Number(room.isRoomPay);
  }).map(function (room) {
    return { id: String(room.profileRoom), name: String(room.introduction || room.roomName || room.nick),
      logo: String(room.screenshot || room.avatar180 || "") };
  });
}

function liveMedia(room) {
  const id = String(room && room.id || "");
  if (!/^\d+$/.test(id)) throw new Error("无效的虎牙直播间");
  const response = get("https://mp.huya.com/cache.php?m=Live&do=profileRoom&roomid=" + id);
  const data = response.data || {};
  if (Number(data.isRoomPay)) throw new Error("此直播间需要付费");
  const stream = data.stream || {};
  const urls = [];
  for (const kind of ["flv", "hls"]) {
    const media = stream[kind] || {};
    if (media.url) urls.push(media.url);
    for (const line of media.multiLine || []) urls.push(line.url);
  }
  const media = mediaFrom(urls);
  const uid = String((data.profileInfo || {}).uid || (stream.baseSteamInfoList || [{}])[0]?.lPresenterUid || "");
  if (/^\d{1,20}$/.test(uid)) {
    media.chat = { protocol: "huya-tars", url: "wss://wsapi.huya.com", subscribe: uid };
  }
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
