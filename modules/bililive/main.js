"use strict";

const siteName = "哔哩哔哩直播";
const desktopUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/124.0.0.0 Safari/537.36";

function liveGet(url) {
  const response = host.fetch({
    url: url,
    headers: { "User-Agent": desktopUA, Referer: LIVE_REFERER },
    timeoutMs: 12000,
    limit: 2 * 1024 * 1024,
    followRedirects: true,
  });
  const result = JSON.parse(String(response.body || ""));
  if (Number(result.code) !== 0) throw new Error(siteName + "接口暂时不可用");
  return result;
}

const LIVE_API = "https://api.live.bilibili.com";
const LIVE_REFERER = "https://live.bilibili.com/";

function liveCategories() {
  return [{ id: "recommended", name: "推荐直播" }];
}

function liveRooms(category) {
  const response = liveGet(LIVE_API + "/room/v1/room/get_user_recommend?page=1&page_size=30");
  const data = response.data || {};
  const rooms = Array.isArray(data) ? data : (data.list || []);
  return rooms.map(function (room) {
    const id = String(room.roomid || room.room_id || "");
    const name = String(room.title || "").trim();
    return { id: id, name: name, logo: String(room.cover || room.user_cover || "") };
  }).filter(function (room) {
    return /^\d+$/.test(room.id) && room.name !== "";
  });
}

function liveMedia(room) {
  const id = String(room && room.id || "");
  if (!/^\d+$/.test(id)) throw new Error(siteName + "直播间标识无效");

  const response = liveGet(
    LIVE_API + "/xlive/web-room/v2/index/getRoomPlayInfo?room_id=" + id +
    "&protocol=0,1&format=0,1,2&codec=0&qn=10000&platform=web",
  );
  const data = response.data || {};
  if (Number(data.live_status) !== 1) throw new Error(siteName + "直播间未开播");
  const playurl = data.playurl_info && data.playurl_info.playurl;
  const variants = [];
  const seen = new Set();
  for (const stream of playurl ? playurl.stream || [] : []) {
    for (const format of stream.format || []) {
      for (const codec of format.codec || []) {
        for (const server of codec.url_info || []) {
          const url = String(server.host || "") + String(codec.base_url || "") +
            String(server.extra || "");
          if (!/^https?:\/\//i.test(url) || seen.has(url)) continue;
          seen.add(url);
          variants.push({ url: url });
        }
      }
    }
  }
  if (variants.length === 0) throw new Error(siteName + "暂无可用直播线路");
  let chat;
  try {
    const connection = liveGet(LIVE_API + "/xlive/web-room/v1/index/getDanmuInfo?type=0&id=" + id);
    const config = connection.data || {};
    const server = (config.host_list || []).find(function (item) {
      return /^[a-z0-9.-]+\.bilibili\.com$/i.test(item.host) && Number(item.wss_port) > 0;
    });
    if (server && config.token) {
      chat = {
        protocol: "bilibili-v1",
        url: "wss://" + server.host + ":" + server.wss_port + "/sub",
        subscribe: JSON.stringify({ uid: 0, roomid: Number(id), protover: 1,
          platform: "web", type: 2, key: config.token }),
      };
    }
  } catch (_) {
    // A room may allow video while declining guest chat.
  }
  return {
    chat: chat,
    url: variants[0].url,
    referer: LIVE_REFERER + id,
    userAgent: desktopUA,
    variants: variants.slice(1),
  };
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
