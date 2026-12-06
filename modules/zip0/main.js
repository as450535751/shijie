// zip0 站源模块（Next/React SSR 聚合站）
"use strict";

const siteName = "zip0";

const desktopUA =
  "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
  "(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36";

const SITE = "https://zip0.com";

// 分类：一级是站点的 6 个频道（sitemap.xml 只有这 6 条 /category/ 路由），
// 二级是站点卡片自带的 category 题材字段（上游 MacCMS 类型名）。
// 站点没有题材筛选路由（/category/movie?genre=… 实测无效），所以题材分类走本地切片：
// 抓该频道前几页建池、按题材过滤、每页 10 条。题材都在 3 页样本里核过条数。
const CATEGORIES = [
  { id: "movie", name: "电影", top: "movie", group: "电影" },
  { id: "movie:剧情片", name: "剧情片", top: "movie", genre: "剧情片", group: "电影" },
  { id: "movie:恐怖片", name: "恐怖片", top: "movie", genre: "恐怖片", group: "电影" },
  { id: "movie:喜剧片", name: "喜剧片", top: "movie", genre: "喜剧片", group: "电影" },
  { id: "movie:动作片", name: "动作片", top: "movie", genre: "动作片", group: "电影" },

  { id: "tv", name: "电视剧", top: "tv", group: "剧集综艺" },
  { id: "tv:欧美剧", name: "欧美剧", top: "tv", genre: "欧美剧", group: "剧集综艺" },
  { id: "tv:日本剧", name: "日本剧", top: "tv", genre: "日本剧", group: "剧集综艺" },
  { id: "tv:国产剧", name: "国产剧", top: "tv", genre: "国产剧", group: "剧集综艺" },
  { id: "variety", name: "综艺", top: "variety", group: "剧集综艺" },
  { id: "variety:大陆综艺", name: "大陆综艺", top: "variety", genre: "大陆综艺", group: "剧集综艺" },
  { id: "variety:港台综艺", name: "港台综艺", top: "variety", genre: "港台综艺", group: "剧集综艺" },
  { id: "variety:日韩综艺", name: "日韩综艺", top: "variety", genre: "日韩综艺", group: "剧集综艺" },

  { id: "short", name: "短剧", top: "short", group: "短剧" },
  { id: "short:现代都市", name: "现代都市", top: "short", genre: "现代都市", group: "短剧" },
  { id: "short:爽文短剧", name: "爽文短剧", top: "short", genre: "爽文短剧", group: "短剧" },
  { id: "short:反转爽文", name: "反转爽文", top: "short", genre: "反转爽文", group: "短剧" },
  { id: "short:古装仙侠", name: "古装仙侠", top: "short", genre: "古装仙侠", group: "短剧" },

  { id: "documentary", name: "纪录片", top: "documentary", group: "纪录体育" },
  { id: "documentary:记录片", name: "记录片", top: "documentary", genre: "记录片", group: "纪录体育" },
  { id: "sports", name: "体育", top: "sports", group: "纪录体育" },
  { id: "sports:足球", name: "足球", top: "sports", genre: "足球", group: "纪录体育" },
  { id: "sports:篮球", name: "篮球", top: "sports", genre: "篮球", group: "纪录体育" },
  { id: "sports:斯诺克", name: "斯诺克", top: "sports", genre: "斯诺克", group: "纪录体育" },
];

// 本地切片：每个题材页 10 条，池子最多建 3 个频道页
const SLICE_PAGE = 10;
const SLICE_POOL_PAGES = 3;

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
function truncate(text, max) {
  const v = String(text === null || text === undefined ? "" : text).trim();
  if (max <= 0 || v.length <= max) return v;
  return v.slice(0, max).trim() + "…";
}
function readState(name) {
  const raw = host.loadState(name);
  if (!raw) return {};
  try { const p = JSON.parse(raw); return p && typeof p === "object" ? p : {}; } catch (e) { return {}; }
}
function writeState(name, value) { host.saveState(name, JSON.stringify(value)); }
function originOf(base) {
  const m = /^(https?:\/\/[^/]+)/i.exec(String(base || ""));
  return m ? m[1] : String(base || "").replace(/\/+$/, "");
}
function absolute(base, address) {
  const v = String(address === null || address === undefined ? "" : address).trim();
  if (v === "") return "";
  if (v.indexOf("//") === 0) return "https:" + v;
  if (/^https?:\/\//i.test(v)) return v;
  if (v.charAt(0) === "/") return originOf(base) + v;
  return String(base || "").replace(/[?#].*$/, "").replace(/\/[^/]*$/, "/") + v;
}
function fetchOnce(url, referer, timeoutMs) {
  const r = host.fetch({
    url: url,
    headers: {
      "User-Agent": desktopUA,
      Accept: "text/html,application/xhtml+xml,*/*;q=0.8",
      "Accept-Language": "zh-CN,zh;q=0.9",
      Referer: referer || url,
    },
    timeoutMs: timeoutMs || 18000,
    limit: 8 * 1024 * 1024,
    followRedirects: true,
    anyStatus: true,
  });
  if (r.status === 200 || r.status === 500) return { status: r.status, body: String(r.body || "") };
  return { status: r.status, body: "" };
}
function fetchText(url, referer, timeoutMs) {
  let r;
  try { r = fetchOnce(url, referer, timeoutMs); } catch (e) { r = { status: 0, body: "" }; }
  if (r.body !== "") return r.body;
  if (r.status !== 0 && r.status < 502) return "";
  try { return fetchOnce(url, referer, timeoutMs).body; } catch (e) { return ""; }
}

// ===================== 播放清单 =====================
function directoryOf(address) {
  const t = String(address || "").split("?")[0];
  const c = t.lastIndexOf("/");
  return c < 0 ? "" : t.slice(0, c + 1);
}
function absolutizePlaylist(playlist, baseUrl) {
  const out = [];
  for (const raw of String(playlist || "").split(/\r?\n/)) {
    const line = raw.trim();
    if (line === "") continue;
    if (line.charAt(0) === "#") {
      out.push(line.replace(/URI="([^"]+)"/g, function (w, uri) { return 'URI="' + absolute(baseUrl, uri) + '"'; }));
      continue;
    }
    out.push(absolute(baseUrl, line));
  }
  return out.join("\n");
}
const MAIN_MIN_RATIO = 0.5;
function stripAdSegments(playlist) {
  const text = String(playlist || "");
  if (text.indexOf("#EXTM3U") < 0) return text;
  const lines = text.split(/\r?\n/);
  const header = [];
  const blocks = [];
  let current = null, keyLine = "";
  for (const raw of lines) {
    const line = raw.trim();
    if (line === "") continue;
    if (line.indexOf("#EXTM3U") === 0 || line.indexOf("#EXT-X-VERSION") === 0 ||
        line.indexOf("#EXT-X-TARGETDURATION") === 0 || line.indexOf("#EXT-X-MEDIA-SEQUENCE") === 0 ||
        line.indexOf("#EXT-X-PLAYLIST-TYPE") === 0) {
      if (blocks.length === 0) header.push(line);
      continue;
    }
    if (line.indexOf("#EXT-X-KEY") === 0) { keyLine = line; if (current) current.key = line; continue; }
    if (line.indexOf("#EXT-X-MAP") === 0) { if (current) current.lines.push(line); continue; }
    if (line.indexOf("#EXT-X-DISCONTINUITY") === 0) {
      if (current && current.segments.length > 0) blocks.push(current);
      current = null; continue;
    }
    if (line.indexOf("#EXTINF") === 0) {
      if (current === null) current = { segments: [], lines: [], key: keyLine };
      current.lines.push(line); continue;
    }
    if (line.charAt(0) === "#") { if (current !== null) current.lines.push(line); continue; }
    if (current === null) current = { segments: [], lines: [], key: keyLine };
    current.lines.push(line); current.segments.push(line);
  }
  if (current && current.segments.length > 0) blocks.push(current);
  if (blocks.length <= 1) return text;
  const counts = {};
  let total = 0;
  for (const b of blocks) for (const s of b.segments) { const d = directoryOf(s); counts[d] = (counts[d] || 0) + 1; total++; }
  if (total === 0) return text;
  let mainDir = "", mainCount = 0;
  for (const d of Object.keys(counts)) if (counts[d] > mainCount) { mainCount = counts[d]; mainDir = d; }
  if (mainDir === "" || mainCount / total < MAIN_MIN_RATIO) return text;
  // 判据只看「哪个目录是正片」：主目录以外整组丢弃，不再设广告占比阈值
  // （短清单上两片广告就超阈值，整份裁剪会静默失效）
  const adDirs = Object.keys(counts).filter(function (d) { return d !== mainDir; });
  if (adDirs.length === 0) return text;
  const kept = [];
  for (const b of blocks) {
    let hasMain = false;
    for (const s of b.segments) if (directoryOf(s) === mainDir) { hasMain = true; break; }
    if (!hasMain) continue;
    const out = [];
    if (b.key && b.key.indexOf("METHOD=NONE") < 0) out.push(b.key);
    for (const line of b.lines) {
      if (line.indexOf("#EXT-X-KEY") === 0) continue;
      if (line.indexOf("#EXT-X-ENDLIST") === 0) continue;
      if (line.charAt(0) !== "#" && directoryOf(line) !== mainDir) continue;
      out.push(line);
    }
    if (out.length > 0) kept.push(out.join("\n"));
  }
  if (kept.length === 0) return text;
  return header.concat(kept.join("\n#EXT-X-DISCONTINUITY\n"), ["#EXT-X-ENDLIST"]).join("\n");
}
// 画面高度折算档位：常规比例按高度，超宽银幕（高/宽 < 0.5）按宽度档
function qualityTier(value) {
  const tiers = [144, 240, 360, 480, 540, 720, 1080, 1440, 2160];
  const size = Number(value) || 0;
  if (size <= 0) return 0;
  for (const tier of tiers) if (Math.abs(size - tier) <= tier * 0.12) return tier;
  return 0;
}

// 清晰度按画面高度取标准档（±12% 内归到最近的档）。
// 对不上标准档的分辨率（如 1080x608）回 0：不显示标签，而不是编一个 608P。
function qualityOf(width, height) {
  const byHeight = qualityTier(height);
  if (byHeight > 0) return byHeight;
  if (Number(width) > 0 && Number(width) === Number(height)) return qualityTier(width);
  return 0;
}
function parseVariants(master, baseUrl) {
  const out = [];
  let pending = "";
  for (const raw of String(master || "").split(/\r?\n/)) {
    const line = raw.trim();
    if (line === "") continue;
    if (line.indexOf("#EXT-X-STREAM-INF") === 0) { pending = line; continue; }
    if (line.charAt(0) === "#" || pending === "") continue;
    const m = /RESOLUTION=(\d+)x(\d+)/i.exec(pending);
    out.push({ url: absolute(baseUrl, line), quality: m ? qualityOf(m[1], m[2]) : 0 });
    pending = "";
  }
  out.sort(function (a, b) { return b.quality - a.quality; });
  return out;
}

// 抓清单走 host.fetchPlaylist（真机不过 hosts 白名单），失败就降级成直连
function playListOf(url) {
  try {
    const r = host.fetchPlaylist({ url: url, referer: SITE + "/" });
    const text = String((r && r.playlist) || "");
    return text.indexOf("#EXTM3U") === 0 ? text : "";
  } catch (e) { return ""; }
}

function labelOf(quality) {
  const q = Number(quality) || 0;
  return q > 0 ? q + "P" : "";
}

function buildMedia(address, referer) {
  const master = playListOf(address);
  if (master === "") return { url: address, referer: referer };
  if (master.length < 400 && master.indexOf("tip.ts") >= 0) return { url: address, referer: referer };

  const variants = parseVariants(master, address);
  if (variants.length === 0) {
    // 普通清单：单条即可，quality 0
    return { url: address, referer: referer, playlist: stripAdSegments(absolutizePlaylist(master, address)) };
  }
  if (variants.length === 1) {
    // 单档 master：不是多清晰度，不给 variants，但仍能读出这一档的画质
    const only = variants[0];
    const text = playListOf(only.url);
    const media = { url: only.url, referer: referer, quality: only.quality };
    const label = labelOf(only.quality);
    if (label !== "") media.qualityLabel = label;
    if (text !== "") media.playlist = stripAdSegments(absolutizePlaylist(text, only.url));
    return media;
  }

  const top = variants[0];
  const topText = playListOf(top.url);
  const list = [];
  for (const v of variants) {
    const item = { url: v.url, referer: referer, quality: Number(v.quality) || 0 };
    const label = labelOf(v.quality);
    if (label !== "") item.qualityLabel = label;
    if (v === top && topText !== "") {
      item.playlist = stripAdSegments(absolutizePlaylist(topText, v.url));
    }
    list.push(item);
  }
  return Object.assign({}, list[0], { variants: list });
}

// ===================== 节点工具 =====================
function classTokens(node) {
  const v = attr(node, "class");
  return v === "" ? [] : v.split(/\s+/);
}
function hasClass(node, name) { return classTokens(node).indexOf(name) >= 0; }
function attr(node, name) { return (node && node.attrs && node.attrs[String(name).toLowerCase()]) || ""; }
function nodeText(node) {
  if (!node) return "";
  if (!node.tag) return node.text || "";
  let t = "";
  for (const c of node.children || []) t += nodeText(c);
  return t;
}
function collect(node, predicate, out) {
  out = out || [];
  if (node && node.tag && predicate(node)) out.push(node);
  for (const c of (node && node.children) || []) collect(c, predicate, out);
  return out;
}
function first(node, predicate) { return collect(node, predicate)[0] || null; }

// ===================== 站点 =====================
function entryOf(id) {
  const v = String(id === null || id === undefined ? "" : id).trim();
  for (const item of CATEGORIES) if (item.id === v) return item;
  return null;
}
function categoryName(id) {
  const entry = entryOf(id);
  return entry === null ? "影视" : entry.name;
}
function validCategory(id) {
  const v = String(id === null || id === undefined ? "" : id).trim();
  if (v === "") return true;
  return entryOf(v) !== null;
}
function categories(force) {
  if (force !== true) {
    const cached = host.cacheGet("categories");
    if (cached) { try { const p = JSON.parse(String(cached)); if (Array.isArray(p) && p.length > 0) return p; } catch (e) {} }
  }
  const items = [];
  for (const item of CATEGORIES) items.push({ id: item.id, name: item.name, group: item.group });
  host.cacheSet("categories", JSON.stringify(items), 12 * 3600 * 1000);
  return items;
}

// 卡片：SSR 数据里每条 {id,source,sourceName,title,poster,year,remarks,category,area,score,...}
// 直接读 RSC 载荷比解析 DOM 更省事，还能拿到评分/题材/集数
function fieldOf(block, key) {
  const re = new RegExp(key + ':"((?:[^"\\\\]|\\\\.)*)"');
  const m = re.exec(String(block || ""));
  if (!m) return "";
  return m[1].replace(/\\"/g, '"').replace(/\\\\/g, "\\");
}

function parseSsrItems(html) {
  const out = [];
  const seen = {};
  const marker = /\{id:"(\d+)",source:"([a-z0-9]+)"/g;
  let m;
  while ((m = marker.exec(String(html || ""))) !== null) {
    const nativeId = m[2] + "|" + m[1];
    if (seen[nativeId]) continue;
    const block = html.slice(m.index, m.index + 1600);
    const title = clean(fieldOf(block, "title"));
    if (title === "") continue;
    seen[nativeId] = 1;
    out.push({
      nativeId: nativeId,
      title: title,
      cover: absolute(SITE, fieldOf(block, "poster")),
      category: clean(fieldOf(block, "category")),
      year: clean(fieldOf(block, "year")),
      remarks: clean(fieldOf(block, "remarks")),
      area: clean(fieldOf(block, "area")),
      score: clean(fieldOf(block, "score")),
      episodeCount: Number(fieldOf(block, "episodeCount")) || 0,
      sourceName: clean(fieldOf(block, "sourceName")),
    });
  }
  return out;
}

function dramaOf(e, categoryLabel) {
  const item = {
    id: host.dramaId(e.nativeId),
    source: host.source,
    sourceId: e.nativeId,
    title: e.title,
    name: e.title,
    cover: e.cover || "",
    categoryName: e.category || categoryLabel || "",
    category: e.category || categoryLabel || "",
  };
  // 站点卡片自带 score（字符串，如 "6.2"），0.0 表示未评分
  const score = Number(e.score);
  if (score > 0) item.score = String(score);
  if (e.year !== "") item.onlineDate = e.year;
  if (e.remarks !== "") item.badge = e.remarks;
  if (e.episodeCount > 0) item.totalEpisode = e.episodeCount;
  if (e.area !== "") item.tags = [e.area];
  return item;
}

// 频道页原始条目
function channelItems(top, page) {
  const url = SITE + "/category/" + top + (page > 1 ? "?page=" + page : "");
  const html = fetchText(url, SITE + "/", 20000);
  if (html === "") return [];
  return parseSsrItems(html);
}

// 题材分类的池子：抓频道前几页，按题材过滤后缓存
function poolOf(top, genre) {
  const key = "pool-" + top + "-" + genre;
  const cached = host.cacheGet(key);
  if (cached) {
    try { const p = JSON.parse(String(cached)); if (Array.isArray(p)) return p; } catch (e) {}
  }
  const pool = [];
  for (let page = 1; page <= SLICE_POOL_PAGES; page++) {
    for (const e of channelItems(top, page)) if (e.category === genre) pool.push(e);
    if (pool.length >= SLICE_PAGE * 4) break;
  }
  host.cacheSet(key, JSON.stringify(pool), 10 * 60 * 1000);
  return pool;
}

function catalogPage(page, category) {
  const current = Math.max(1, Number(page) || 1);
  const entry = entryOf(category) || CATEGORIES[0];
  const label = entry.name;

  if (!entry.genre) {
    const raw = channelItems(entry.top, current);
    if (raw.length === 0) throw new Error(siteName + "列表加载失败，稍后重试");
    const items = [];
    for (const e of raw) items.push(dramaOf(e, label));
    return { items: items, hasMore: items.length >= 20 };
  }

  // 题材分类：本地切片，页内 10 条
  const pool = poolOf(entry.top, entry.genre);
  if (pool.length === 0) return { items: [], hasMore: false };
  const start = (current - 1) * SLICE_PAGE;
  const items = [];
  for (let i = start; i < pool.length && i < start + SLICE_PAGE; i++) items.push(dramaOf(pool[i], label));
  return { items: items, hasMore: start + items.length < pool.length };
}

// watch 页 SSR 数据：title / poster / episodes:[{name,url}]
function watchUrl(nativeId) {
  const parts = String(nativeId || "").split("|");
  return SITE + "/watch?source=" + encodeURIComponent(parts[0] || "") + "&id=" + encodeURIComponent(parts[1] || "") + "&episode=1";
}

function extractField(html, key) {
  // 只匹配 SSR 数据里的 xxx:"..."
  const re = new RegExp(key + ':"([^"]*)"', "");
  const m = re.exec(html);
  return m ? m[1] : "";
}

function detail(sourceId) {
  const nativeId = String(sourceId === null || sourceId === undefined ? "" : sourceId).trim();
  if (nativeId === "") throw new Error(siteName + "剧集标识无效，请刷新后重试");

  const html = fetchText(watchUrl(nativeId), SITE + "/", 20000);
  if (html === "") throw new Error(siteName + "详情加载失败，稍后重试");

  const episodes = [];
  const re = /\{name:"([^"]*)",url:"([^"]*)"\}/g;
  let m;
  while ((m = re.exec(html)) !== null) {
    const name = clean(m[1]) || ("第" + (episodes.length + 1) + "集");
    const url = String(m[2] || "").replace(/\\\//g, "/").trim();
    if (url === "") continue;
    episodes.push({ name: name, url: url });
  }
  if (episodes.length === 0) throw new Error(siteName + "该视频没有可播放的分集");

  let title = clean(extractField(html, "title"));
  if (title === "") title = nativeId.split("|").pop();
  const poster = String(extractField(html, "poster") || "").replace(/\\\//g, "/");

  // SSR 详情：简介 description、评分 score、题材 category 都在同一个条目里
  const intro = truncate(clean(extractField(html, "description")), 600);
  const score = clean(extractField(html, "score"));
  const genre = clean(extractField(html, "category"));
  const year = clean(extractField(html, "year"));
  const remarks = clean(extractField(html, "remarks"));
  const area = clean(extractField(html, "area"));

  const drama = { id: host.dramaId(nativeId), source: host.source, title: title, sourceId: nativeId };
  if (poster !== "") drama.cover = absolute(SITE, poster);
  if (intro !== "") { drama.intro = intro; drama.desc = intro; }
  if (Number(score) > 0) drama.score = String(Number(score));
  if (genre !== "") { drama.categoryName = genre; drama.category = genre; }
  if (year !== "") drama.onlineDate = year;
  if (remarks !== "") drama.badge = remarks;
  if (area !== "") drama.tags = [area];
  drama.totalEpisode = episodes.length;

  const chapters = [];
  for (let i = 0; i < episodes.length; i++) {
    chapters.push({
      id: host.chapterId(nativeId, String(i)),
      source: host.source,
      title: episodes[i].name,
      currentEpisode: i + 1,
      videoUrl: episodes[i].url,
      referer: SITE + "/",
    });
  }
  return { drama: drama, chapters: chapters };
}

function resolveMedia(task) {
  const chapter = (task && task.chapter) || {};
  const address = String(chapter.videoUrl || "").trim();
  if (address === "") throw new Error(siteName + "该集暂无可播放地址，换一集试试");
  if (!/^https?:\/\//i.test(address)) throw new Error(siteName + "播放地址无效，换一集试试");
  return buildMedia(address, SITE + "/");
}

// 搜索走服务端接口 /api/videos/search（列表页是 SSR，搜索是 JSON）
function search(page, query) {
  const kw = String(query === null || query === undefined ? "" : query).trim();
  if (kw === "") return { items: [], hasMore: false };
  const current = Math.max(1, Number(page) || 1);
  const url = SITE + "/api/videos/search?query=" + encodeURIComponent(kw) + "&page=" + current;

  let data;
  try {
    const response = host.fetch({
      url: url,
      headers: { "User-Agent": desktopUA, Accept: "application/json", Referer: SITE + "/" },
      timeoutMs: 20000,
      limit: 4 * 1024 * 1024,
      followRedirects: true,
      anyStatus: true,
    });
    data = JSON.parse(String(response.body || "{}"));
  } catch (error) {
    return { items: [], hasMore: false };
  }
  if (!data || data.success !== true) return { items: [], hasMore: false };

  const rows = Array.isArray(data.data) ? data.data : [];
  const items = [];
  for (const row of rows) {
    const raw = String((row && row.url) || "");
    const ms = /[?&]source=([^&]+)/.exec(raw);
    const mi = /[?&]id=(\d+)/.exec(raw);
    if (!ms || !mi) continue;
    const nativeId = ms[1] + "|" + mi[1];
    const title = clean(row.title);
    if (title === "") continue;
    const item = {
      id: host.dramaId(nativeId),
      source: host.source,
      sourceId: nativeId,
      title: title,
      categoryName: clean(row.category),
      category: clean(row.category),
      badge: clean(row.remarks) || "",
    };
    const score = Number(row.score);
    if (score > 0) item.score = String(score);
    if (clean(row.year) !== "") item.onlineDate = clean(row.year);
    if (Number(row.episodeCount) > 0) item.totalEpisode = Number(row.episodeCount);
    items.push(item);
  }
  const pg = data.pagination || {};
  const hasMore = Number(pg.page || current) < Number(pg.pages || 0);
  return { items: items, hasMore: hasMore };
}

function customActionUi(state) {
  const rows = [
    { type: "label", name: "当前站点：https://zip0.com" },
    { type: "label", name: "该站为 SSR 聚合站，线路固定，无需换源" },
    { type: "button", name: "刷新分类缓存", action: "refresh" },
  ];
  return { rows: rows };
}
function customAction(action, state, form) {
  const cur = state && typeof state === "object" ? state : {};
  if (action === "refresh") {
    host.cacheSet("categories", null, 0);
    return { state: cur, ui: customActionUi(cur) };
  }
  return { state: cur };
}

module.exports = {
  categories: categories,
  validCategory: validCategory,
  catalogPage: catalogPage,
  detail: detail,
  resolveMedia: resolveMedia,
  search: search,
  customActionUi: customActionUi,
  customAction: customAction,
};
