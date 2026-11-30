"use strict";

const API = "https://ptvintern.picarto.tv/api/";
const REFERER = "https://picarto.tv/";
const channelName = /^[a-zA-Z0-9_]{1,64}$/;

function get(path) {
  const response = host.fetch({
    url: API + path,
    headers: { Referer: REFERER, Accept: "application/json" },
    timeoutMs: 12000,
    limit: 2 * 1024 * 1024,
    followRedirects: true,
  });
  return JSON.parse(String(response.body || ""));
}

function liveCategories() {
  return [{ id: "creative", name: "创作直播" }];
}

function liveRooms() {
  const data = get("explore?first=30&page=1&filter_params%5Badult%5D=false" +
    "&order_by%5Bfield%5D=viewers&order_by%5Border%5D=DESC");
  return (data.data || []).filter(function (item) {
    return channelName.test(item.name || "") && item.adult === false && item.online === true;
  }).map(function (item) {
    return { id: item.name, name: String(item.title || item.name), logo: String(item.avatar || "") };
  });
}

function liveMedia(room) {
  const id = String(room && room.id || "");
  if (!channelName.test(id)) throw new Error("无效的 Picarto 频道");
  const data = get("channel/detail/" + encodeURIComponent(id));
  const channel = data.channel;
  if (!channel || channel.online !== true || channel.adult !== false) {
    throw new Error("此频道当前没有可播放的公开直播");
  }
  const edge = data.getLoadBalancerUrl && data.getLoadBalancerUrl.origin;
  const streams = data.getMultiStreams && data.getMultiStreams.streams || [];
  const stream = streams.find(function (entry) {
    return String(entry.name || "").toLowerCase() === id.toLowerCase();
  });
  const key = stream && stream.stream_name;
  if (!/^[a-z0-9-]{1,63}$/.test(edge || "") || !/^[a-zA-Z0-9_+-]{1,150}$/.test(key || "")) {
    throw new Error("Picarto 未返回有效的直播线路");
  }
  return {
    url: "https://" + edge + ".picarto.tv/stream/hls/" + encodeURIComponent(key) + "/index.m3u8",
    referer: REFERER,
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
