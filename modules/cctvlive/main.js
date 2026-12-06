// 央视网 CCTV 直播站源模块
"use strict";

const siteName = "央视直播";

const desktopUA =
  "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
  "(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36";

const REFERER = "https://tv.cctv.com/";
// 频道索引页：静态 HTML，dt>a 直接给出频道 id 和名称
const INDEX_URL = "https://tv.cctv.com/live/index.shtml";
// CNTV 的 H5 直播调度接口，按频道名下发可用 CDN 清单
const VDN_URL = "http://vdn.live.cntv.cn/api2/liveHtml5.do";

// 索引页拿不到时的兜底（实测全部可播）
const FALLBACK_ROOMS = [
  { id: "cctv1", name: "CCTV-1 综合" },
  { id: "cctv2", name: "CCTV-2 财经" },
  { id: "cctv3", name: "CCTV-3 综艺" },
  { id: "cctv4", name: "CCTV-4 中文国际（亚）" },
  { id: "cctv5", name: "CCTV-5 体育" },
  { id: "cctv5plus", name: "CCTV-5+ 体育赛事" },
  { id: "cctv6", name: "CCTV-6 电影" },
  { id: "cctv7", name: "CCTV-7 国防军事" },
  { id: "cctv8", name: "CCTV-8 电视剧" },
  { id: "cctvjilu", name: "CCTV-9 纪录" },
  { id: "cctv10", name: "CCTV-10 科教" },
  { id: "cctv11", name: "CCTV-11 戏曲" },
  { id: "cctv12", name: "CCTV-12 社会与法" },
  { id: "cctv13", name: "CCTV-13 新闻" },
  { id: "cctvchild", name: "CCTV-14 少儿" },
  { id: "cctv15", name: "CCTV-15 音乐" },
  { id: "cctv16", name: "CCTV-16 奥林匹克" },
  { id: "cctv17", name: "CCTV-17 农业农村" },
  { id: "cctvamerica", name: "CCTV-4 中文国际（美）" },
];

// 非 DRM 的公开 IPTV 直连源（央视部分频道在 CNTV 走 ChinaDRM，无法解码；这里给能播的中转线路）
const DIRECT_ROOMS = [
  { id: "d1", name: "CCTV-1 综合", url: "http://74.91.26.218:82/live/cctv1hd.m3u8" },
  { id: "d2", name: "CCTV-2 财经", url: "http://74.91.26.218:82/live/cctv2hd.m3u8" },
  { id: "d3", name: "CCTV-3 综艺", url: "http://74.91.26.218:82/live/cctv3hd.m3u8" },
  { id: "d4", name: "CCTV-4 中文国际", url: "http://74.91.26.218:82/live/cctv4hd.m3u8" },
  { id: "d5", name: "CCTV-5", url: "https://php.jdshipin.com/TVOD/iptv.php?id=cctv5p" },
  { id: "d6", name: "CCTV-6 电影", url: "http://74.91.26.218:82/live/cctv6hd.m3u8" },
  { id: "d7", name: "CCTV-7 国防军事", url: "http://74.91.26.218:82/live/cctv7hd.m3u8" },
  { id: "d8", name: "CCTV-8 电视剧", url: "http://74.91.26.218:82/live/cctv8hd.m3u8" },
  { id: "d9", name: "CCTV-9 纪录", url: "http://74.91.26.218:82/live/cctv9hd.m3u8" },
  { id: "d10", name: "CCTV-10 科教", url: "http://74.91.26.218:82/live/cctv10hd.m3u8" },
  { id: "d11", name: "CCTV-11 戏曲", url: "http://74.91.26.218:82/live/cctv11hd.m3u8" },
  { id: "d12", name: "CCTV-12 社会与法", url: "http://74.91.26.218:82/live/cctv12hd.m3u8" },
  { id: "d13", name: "CCTV-13 新闻", url: "http://74.91.26.218:82/live/cctv13hd.m3u8" },
  { id: "d14", name: "CCTV-14 少儿", url: "http://74.91.26.218:82/live/cctv14hd.m3u8" },
  { id: "d15", name: "CCTV-15 音乐", url: "http://74.91.26.218:82/live/cctv15hd.m3u8" },
  { id: "d16", name: "CCTV-17 农业农村", url: "http://74.91.26.218:82/live/cctv17hd.m3u8" }
];

// ===================== 公共工具 =====================
function clean(text) {
  return String(text === null || text === undefined ? "" : text)
    .replace(/<[^>]*>/g, "")
    .replace(/&nbsp;/g, " ")
    .replace(/&amp;/g, "&")
    .replace(/&quot;/g, '"')
    .replace(/&#39;/g, "'")
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">")
    .replace(/[\r\n\t]+/g, " ")
    .replace(/\s{2,}/g, " ")
    .trim();
}
function fetchText(url, timeoutMs) {
  try {
    const r = host.fetch({
      url: url,
      headers: {
        "User-Agent": desktopUA,
        Accept: "text/html,application/xhtml+xml,application/json,*/*;q=0.8",
        "Accept-Language": "zh-CN,zh;q=0.9",
        Referer: REFERER,
      },
      timeoutMs: timeoutMs || 15000,
      limit: 4 * 1024 * 1024,
      followRedirects: true,
      anyStatus: true,
    });
    if (r.status === 200) return String(r.body || "");
    return "";
  } catch (error) {
    return "";
  }
}

// ===================== 直播契约 =====================
function liveCategories() {
  return [
    { id: "all", name: "全部频道" },
    { id: "cctv", name: "央视频道" },
    { id: "sat", name: "卫视频道" },
    { id: "local", name: "地方频道" },
    { id: "direct", name: "CCTV直连(IPTV)" },
  ];
}

function liveRooms(category) {
  const catRaw = category && typeof category === "object" ? String(category.id || "") : String(category || "");
  const cat = catRaw.trim();
  if (cat === "direct") return DIRECT_ROOMS.map(function (c) { return { id: c.id, name: c.name }; });
  let allRooms = null;
  const cached = host.cacheGet("rooms");
  if (cached) {
    try { const parsed = JSON.parse(String(cached)); if (Array.isArray(parsed) && parsed.length > 0) allRooms = parsed; } catch (error) { /* 缓存坏了重取 */ }
  }
  if (!allRooms) {
    const html = fetchText(INDEX_URL, 15000);
    const rooms = [];
    const seen = {};
    if (html !== "") {
      const re = /<dt><a href="https:\/\/tv\.cctv\.com\/live\/([a-z0-9]+)\/"[^>]*>([^<]+)<\/a>/g;
      let matched = re.exec(html);
      while (matched !== null) {
        const id = matched[1];
        const name = clean(matched[2]);
        if (id !== "" && name !== "" && !seen[id]) { seen[id] = true; rooms.push({ id: id, name: name }); }
        matched = re.exec(html);
      }
    }
    allRooms = rooms.length > 0 ? rooms : FALLBACK_ROOMS;
    if (allRooms.length > 0) host.cacheSet("rooms", JSON.stringify(allRooms), 12 * 3600 * 1000);
  }
  if (cat && cat !== "all") {
    const picked = allRooms.filter(function (r) {
      const nm = String(r.name || "");
      if (cat === "cctv") return /CCTV|CGTN|央视/.test(nm);
      if (cat === "sat") return /卫视/.test(nm);
      if (cat === "local") return !/CCTV|CGTN|央视|卫视/.test(nm);
      return true;
    });
    if (picked.length > 0) return picked;
  }
  return allRooms;
}

// 调度接口返回 var html5VideoData = '{...}'; 其中 hls_url 是多 CDN 的候选地址
function parseVdn(body) {
  const m = /var\s+html5VideoData\s*=\s*'([\s\S]*?)'\s*;/.exec(String(body || ""));
  if (!m) return null;
  try {
    const data = JSON.parse(m[1]);
    return data && data.ack === "yes" ? data : null;
  } catch (error) {
    return null;
  }
}

// 纯音频流：黑屏有声音的元凶，必须剔除
function isAudioOnly(url) {
  const u = String(url || "");
  return /\/audio\//i.test(u) || /_audio\.m3u8/i.test(u) || /\/audio_/i.test(u);
}
function candidateUrls(data) {
  const out = [];
  const hls = (data && data.hls_url) || {};
  // hls_url 里既有 http 直链，也有 "yangshi?group..." 这种站内占位，跳过
  for (const key of Object.keys(hls)) {
    const value = hls[key];
    if (typeof value !== "string") continue;
    if (!/^https?:\/\//i.test(value)) continue;
    if (value.indexOf(".m3u8") < 0) continue;
    if (isAudioOnly(value)) continue;
    if (out.indexOf(value) < 0) out.push(value);
  }
  return out;
}

function vdnData(channel) {
  // 注意：channel 里的 "pw://" 不能做 URL 编码。
  // 编码成 pw%3A%2F%2F 后服务端识别不出，一律返回 ack:no。
  const query =
    VDN_URL +
    "?channel=pw://cctv_p2p_hd" + encodeURIComponent(channel) +
    "&channel_id=" + encodeURIComponent(channel) +
    "&video_player=1&im=1";
  const body = fetchText(query, 15000);
  if (body === "") throw new Error(siteName + "直播调度接口无响应，稍后重试");
  return parseVdn(body);
}

// master 里每档 RESOLUTION 换算 quality（画面高度）；纯音频变体一律剔除
function parseVariants(masterUrl, text) {
  const list = [];
  const origin = /^(https?:\/\/[^/]+)/i.exec(masterUrl);
  const base = origin ? origin[1] : "";
  let pending = "";
  for (const raw of text.split(/\r?\n/)) {
    const line = raw.trim();
    if (line === "") continue;
    if (line.indexOf("#EXT-X-STREAM-INF") === 0) { pending = line; continue; }
    if (line.charAt(0) === "#" || pending === "") continue;
    const resolution = /RESOLUTION=(\d+)x(\d+)/i.exec(pending);
    let address = line;
    if (address.charAt(0) === "/") address = base + address;
    else if (!/^https?:\/\//i.test(address)) {
      address = masterUrl.replace(/[?#].*$/, "").replace(/\/[^/]*$/, "/") + address;
    }
    if (!isAudioOnly(address)) list.push({ url: address, height: resolution ? Number(resolution[2]) : 0 });
    pending = "";
  }
  return list;
}

// 一次问调度接口，把可用 CDN 上的视频档全部展开成 [{url,height}]（不交 master、不留音频）
function videoVariants(channel) {
  const key = "variants:" + channel;
  const cached = host.cacheGet(key);
  if (cached) {
    try {
      const parsed = JSON.parse(String(cached));
      if (Array.isArray(parsed) && parsed.length > 0) return parsed;
    } catch (error) {
      // 忽略坏缓存
    }
  }
  const data = vdnData(channel);
  if (!data) throw new Error(siteName + "该频道暂不提供直播流，换一个频道试试");
  // 央视直播已启用 ChinaDRM（视频流里带 udrmGetLicense 授权描述）：
  // 视频切片被加密，SPS/PPS 明文、slice 数据全乱，解码出来是灰屏噪点，只有音频正常。
  // 调度接口的 video_protect 非 0 即表示该频道加密，模块无法解密，直接说清楚比花屏好。
  if (String(data.video_protect || "0") !== "0") {
    throw new Error(siteName + "该频道已启用 ChinaDRM 版权保护，视频加密无法解码（仅音频可播），模块无法解密");
  }
  const urls = candidateUrls(data);
  if (urls.length === 0) throw new Error(siteName + "该频道暂无可用直播地址");

  const list = [];
  const seen = {};
  for (const url of urls) {
    const text = fetchText(url, 10000);
    if (text === "" || text.indexOf("#EXTM3U") !== 0) continue;
    const items = text.indexOf("#EXT-X-STREAM-INF") >= 0 ? parseVariants(url, text) : [{ url: url, height: 0 }];
    for (const item of items) {
      if (seen[item.url]) continue;
      seen[item.url] = true;
      list.push(item);
    }
  }
  if (list.length === 0) throw new Error(siteName + "未收到有效的直播清单");
  list.sort(function (a, b) { return (b.height || 0) - (a.height || 0); });
  host.cacheSet(key, JSON.stringify(list), 5 * 60 * 1000);
  return list;
}

// 统一取流：按档位挑一条「媒体清单」，其余档位做备用线路
function cctvMedia(channel, quality) {
  const list = videoVariants(channel);
  const want = Number(quality) || 0;
  let picked = list[0];
  if (want > 0) {
    for (const item of list) {
      if (Number(item.height) === want) { picked = item; break; }
    }
  }
  const variants = [];
  for (const item of list) {
    if (item.url === picked.url) continue;
    const variant = { url: item.url };
    if (Number(item.height) > 0) variant.quality = Number(item.height);
    variants.push(variant);
  }
  const media = { url: picked.url, referer: REFERER, userAgent: desktopUA };
  if (Number(picked.height) > 0) media.qualityLabel = picked.height + "P";
  if (variants.length > 0) media.variants = variants;
  return media;
}

function liveMedia(room) {
  const channel = String((room && room.id) || "").trim();
  if (channel === "") throw new Error(siteName + "频道标识为空");
  for (let di = 0; di < DIRECT_ROOMS.length; di++) {
    if (DIRECT_ROOMS[di].id === channel) {
      return { url: DIRECT_ROOMS[di].url, referer: "http://74.91.26.218/", userAgent: desktopUA, headers: { "User-Agent": desktopUA } };
    }
  }

  const cacheKey = "media:" + channel;
  const cached = host.cacheGet(cacheKey);
  if (cached) {
    try {
      const parsed = JSON.parse(String(cached));
      if (parsed && parsed.url) return parsed;
    } catch (error) {
      // 忽略坏缓存
    }
  }
  const result = cctvMedia(channel, "");
  host.cacheSet(cacheKey, JSON.stringify(result), 5 * 60 * 1000);
  return result;
}

// ===================== 可选直播导出：分页 / 状态 / 清晰度 / 恢复 =====================
// 固定 19 个频道：第 1 页全量返回，之后没有更多。
function liveRoomsPage(category, page, pageSize, cursor) {
  const p = Math.max(1, Number(page) || 1);
  if (p > 1) return { rooms: [], hasMore: false };
  const rooms = [];
  const seen = {};
  for (const room of liveRooms(category)) {
    const id = String((room && room.id) || "");
    if (id === "" || seen[id]) continue;
    seen[id] = true;
    const item = { id: id, name: String((room && room.name) || id), liveStatus: true };
    rooms.push(item);
  }
  return { rooms: rooms, hasMore: false };
}

// 没有搜索接口：返回 null，宿主自动降级为已加载数据本地过滤
function liveSearchRooms(keyword, page, pageSize, cursor) {
  return null;
}

function liveStatus(room) {
  const channel = String((room && room.id) || "").trim();
  if (channel === "") throw new Error(siteName + "频道标识为空");
  // 网络错误由 fetchText 内部吞掉后返回空串，这里区分「接口无响应」与「无流」
  const data = vdnData(channel);
  if (!data) return false;
  return candidateUrls(data).length > 0;
}

// 清晰度：master 的 RESOLUTION 档位（央视通常是 720/576/480/360）
function liveQualities(room) {
  const channel = String((room && room.id) || "").trim();
  if (channel === "") throw new Error(siteName + "频道标识为空");
  const list = videoVariants(channel);
  const tiers = [];
  const seen = {};
  for (const item of list) {
    const height = Number(item.height) || 0;
    if (height <= 0 || seen[height]) continue;
    seen[height] = true;
    tiers.push({ id: String(height), label: height + "P", rank: height });
  }
  tiers.sort(function (a, b) { return b.rank - a.rank; });
  if (tiers.length === 0) return [{ id: "auto", label: "默认", rank: 1 }];
  return tiers;
}

function liveMediaByQuality(room, quality) {
  const channel = String((room && room.id) || "").trim();
  if (channel === "") throw new Error(siteName + "频道标识为空");
  const list = videoVariants(channel);
  const want = Number(quality) || 0;
  let matched = false;
  for (const item of list) {
    if (Number(item.height) === want) { matched = true; break; }
  }
  // 档位不认识时退回最高档，避免直接黑屏
  if (!matched && want > 0) {
    host.log(siteName + "没有 " + want + "P 档，已退回最高档");
  }
  return cctvMedia(channel, want);
}

function liveMediaForRecovery(room, quality) {
  const channel = String((room && room.id) || "").trim();
  if (channel === "") throw new Error(siteName + "频道标识为空");
  // 丢掉旧清单缓存，重新问一次调度接口
  host.cacheSet("variants:" + channel, "", 1);
  host.cacheSet("media:" + channel, "", 1);
  return cctvMedia(channel, quality);
}

// ===================== 点播四函数（宿主强制要求导出）=====================
function categories(force) {
  return [{ id: "live", name: "直播" }];
}
function validCategory(id) {
  const v = String(id === null || id === undefined ? "" : id).trim();
  return v === "" || v === "live";
}
function catalogPage(page, category) {
  return { items: [], hasMore: false };
}
function detail(sourceId) {
  throw new Error(siteName + "是直播源，请在发现页的直播入口观看");
}
function resolveMedia(task) {
  throw new Error(siteName + "是直播源，请在发现页的直播入口观看");
}

module.exports = {
  categories: categories,
  validCategory: validCategory,
  catalogPage: catalogPage,
  detail: detail,
  resolveMedia: resolveMedia,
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
