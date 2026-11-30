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
  return [{ id: "cctv", name: "央视频道" }];
}

function liveRooms(category) {
  const cached = host.cacheGet("rooms");
  if (cached) {
    try {
      const parsed = JSON.parse(String(cached));
      if (Array.isArray(parsed) && parsed.length > 0) return parsed;
    } catch (error) {
      // 缓存坏了重新解析
    }
  }

  const html = fetchText(INDEX_URL, 15000);
  const rooms = [];
  const seen = {};
  if (html !== "") {
    const re = /<dt><a href="https:\/\/tv\.cctv\.com\/live\/([a-z0-9]+)\/"[^>]*>([^<]+)<\/a>/g;
    let matched = re.exec(html);
    while (matched !== null) {
      const id = matched[1];
      const name = clean(matched[2]);
      if (id !== "" && name !== "" && !seen[id]) {
        seen[id] = true;
        rooms.push({ id: id, name: name });
      }
      matched = re.exec(html);
    }
  }

  const result = rooms.length > 0 ? rooms : FALLBACK_ROOMS;
  if (result.length > 0) host.cacheSet("rooms", JSON.stringify(result), 12 * 3600 * 1000);
  return result;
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

function candidateUrls(data) {
  const out = [];
  const hls = (data && data.hls_url) || {};
  // hls_url 里既有 http 直链，也有 "yangshi?group..." 这种站内占位，跳过
  for (const key of Object.keys(hls)) {
    const value = hls[key];
    if (typeof value !== "string") continue;
    if (!/^https?:\/\//i.test(value)) continue;
    if (value.indexOf(".m3u8") < 0) continue;
    if (out.indexOf(value) < 0) out.push(value);
  }
  return out;
}

function liveMedia(room) {
  const channel = String((room && room.id) || "").trim();
  if (channel === "") throw new Error(siteName + "频道标识为空");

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

  // 注意：channel 里的 "pw://" 不能做 URL 编码。
  // 编码成 pw%3A%2F%2F 后服务端识别不出，一律返回 ack:no。
  const query =
    VDN_URL +
    "?channel=pw://cctv_p2p_hd" + encodeURIComponent(channel) +
    "&channel_id=" + encodeURIComponent(channel) +
    "&video_player=1&im=1";
  const body = fetchText(query, 15000);
  if (body === "") throw new Error(siteName + "直播调度接口无响应，稍后重试");

  const data = parseVdn(body);
  if (!data) throw new Error(siteName + "该频道暂不提供直播流，换一个频道试试");

  const urls = candidateUrls(data);
  if (urls.length === 0) throw new Error(siteName + "该频道暂无可用直播地址");

  // 逐个探测，取第一个真能出清单的
  let picked = "";
  let playlist = "";
  for (const url of urls) {
    const text = fetchText(url, 10000);
    if (text === "" || text.indexOf("#EXTM3U") !== 0) continue;
    picked = url;
    playlist = text;
    break;
  }
  if (picked === "") throw new Error(siteName + "未收到有效的直播清单");

  const result = buildMedia(picked, playlist);
  result.userAgent = desktopUA;
  result.variants = (result.variants || []).concat(
    urls.filter(function (url) { return url !== picked; }).map(function (url) {
      return { url: url };
    })
  );
  host.cacheSet(cacheKey, JSON.stringify(result), 5 * 60 * 1000);
  return result;
}

// master 里每档 RESOLUTION 换算 quality（画面高度），默认交最高档
function buildMedia(masterUrl, text) {
  const referer = REFERER;
  if (text.indexOf("#EXT-X-STREAM-INF") < 0) {
    // 已经是媒体清单
    return { url: masterUrl, referer: referer };
  }

  const origin = /^(https?:\/\/[^/]+)/i.exec(masterUrl);
  const base = origin ? origin[1] : "";
  const list = [];
  let pending = "";
  for (const raw of text.split(/\r?\n/)) {
    const line = raw.trim();
    if (line === "") continue;
    if (line.indexOf("#EXT-X-STREAM-INF") === 0) { pending = line; continue; }
    if (line.charAt(0) === "#") continue;
    if (pending === "") continue;

    const resolution = /RESOLUTION=(\d+)x(\d+)/i.exec(pending);
    const height = resolution ? Number(resolution[2]) : 0;
    let address = line;
    if (address.charAt(0) === "/") address = base + address;
    else if (!/^https?:\/\//i.test(address)) {
      address = masterUrl.replace(/[?#].*$/, "").replace(/\/[^/]*$/, "/") + address;
    }
    const item = { url: address, referer: referer };
    if (height > 0) item.quality = height;
    list.push(item);
    pending = "";
  }

  if (list.length === 0) return { url: masterUrl, referer: referer };
  list.sort(function (a, b) { return (b.quality || 0) - (a.quality || 0); });
  return { url: masterUrl, referer: referer, variants: list };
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
};
