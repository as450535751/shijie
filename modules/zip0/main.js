// zip0 站源模块（Next/React SSR 聚合站）
"use strict";

const siteName = "zip0";

const desktopUA =
  "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
  "(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36";

const SITE = "https://zip0.com";

// 分类（分类页是 SSR，直接解析）
const CATEGORIES = [
  ["movie", "电影"],
  ["tv", "电视剧"],
  ["variety", "综艺"],
  ["short", "短剧"],
  ["documentary", "纪录片"],
  ["sports", "体育"],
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
const AD_MAX_RATIO = 0.02;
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
  const adDirs = Object.keys(counts).filter(function (d) { return d !== mainDir && counts[d] / total < AD_MAX_RATIO; });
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
function parseVariants(master, baseUrl) {
  const out = [];
  let pending = "";
  for (const raw of String(master || "").split(/\r?\n/)) {
    const line = raw.trim();
    if (line === "") continue;
    if (line.indexOf("#EXT-X-STREAM-INF") === 0) { pending = line; continue; }
    if (line.charAt(0) === "#") continue;
    if (pending === "") continue;
    const m = /RESOLUTION=(\d+)x(\d+)/i.exec(pending);
    out.push({ url: absolute(baseUrl, line), quality: m ? Number(m[2]) : 0 });
    pending = "";
  }
  out.sort(function (a, b) { return b.quality - a.quality; });
  return out;
}
function buildMedia(address, referer, timeoutMs) {
  const timeout = timeoutMs && timeoutMs > 0 ? timeoutMs : 7000;
  const master = fetchText(address, referer, timeout);
  if (master === "" || master.indexOf("#EXTM3U") !== 0) return { url: address, referer: referer };
  if (master.length < 400 && master.indexOf("tip.ts") >= 0) return { url: address, referer: referer };
  if (master.indexOf("#EXT-X-STREAM-INF") < 0) {
    return { url: address, referer: referer, playlist: stripAdSegments(absolutizePlaylist(master, address)) };
  }
  const variants = parseVariants(master, address);
  if (variants.length === 0) return { url: address, referer: referer };
  const top = variants[0];
  const topText = fetchText(top.url, referer, timeout);
  const list = [];
  for (const v of variants) {
    const item = { url: v.url, referer: referer };
    if (v.quality > 0) item.quality = v.quality;
    if (v === top && topText !== "" && topText.indexOf("#EXTM3U") === 0) {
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
function categoryName(id) {
  for (const item of CATEGORIES) if (item[0] === id) return item[1];
  return "影视";
}
function validCategory(id) {
  const v = String(id === null || id === undefined ? "" : id).trim();
  if (v === "") return true;
  for (const item of CATEGORIES) if (item[0] === v) return true;
  return false;
}
function categories(force) {
  if (force !== true) {
    const cached = host.cacheGet("categories");
    if (cached) { try { const p = JSON.parse(String(cached)); if (Array.isArray(p) && p.length > 0) return p; } catch (e) {} }
  }
  const items = [];
  for (const item of CATEGORIES) items.push({ id: item[0], name: item[1] });
  host.cacheSet("categories", JSON.stringify(items), 12 * 3600 * 1000);
  return items;
}

// 卡片：article.video-card，链接 /watch?source=xx&id=yy&episode=1
function parseCards(html, base) {
  const tree = host.parseHtml(html);
  const cards = collect(tree, function (n) { return n.tag === "article" && hasClass(n, "video-card"); });
  const items = [];
  const seen = {};
  for (const card of cards) {
    const link = first(card, function (n) { return n.tag === "a" && attr(n, "href").indexOf("/watch?") >= 0; });
    if (!link) continue;
    const href = attr(link, "href").replace(/&amp;/g, "&");
    const ms = /[?&]source=([^&]+)/.exec(href);
    const mi = /[?&]id=([0-9]+)/.exec(href);
    if (!ms || !mi) continue;
    const nativeId = ms[1] + "|" + mi[1];
    if (seen[nativeId]) continue;
    seen[nativeId] = true;

    const image = first(card, function (n) { return n.tag === "img"; });
    let title = clean(attr(image, "alt")).replace(/^《|》封面$/g, "").replace(/封面$/, "");
    if (title === "") {
      const t = first(card, function (n) { return hasClass(n, "video-card__title"); });
      title = clean(nodeText(t));
    }
    if (title === "") continue;

    const item = { nativeId: nativeId, title: title };
    const cover = absolute(base, attr(image, "src") || attr(image, "data-src"));
    if (cover !== "") item.cover = cover;
    items.push(item);
  }
  return items;
}

function catalogPage(page, category) {
  const current = Math.max(1, Number(page) || 1);
  const id = String(category === null || category === undefined ? "" : category).trim();
  const cat = /^[a-z]+$/.test(id) ? id : "movie";
  const url = SITE + "/category/" + cat + (current > 1 ? "?page=" + current : "");
  const html = fetchText(url, SITE + "/", 20000);
  if (html === "") throw new Error(siteName + "列表加载失败，稍后重试");

  const raw = parseCards(html, SITE);
  const items = [];
  for (const e of raw) {
    items.push({
      id: host.dramaId(e.nativeId),
      source: host.source,
      sourceId: e.nativeId,
      title: e.title,
      cover: e.cover || "",
      categoryName: categoryName(cat),
      category: categoryName(cat),
    });
  }
  return { items: items, hasMore: items.length >= 20 };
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

  const drama = { title: title, sourceId: nativeId };
  if (poster !== "") drama.cover = absolute(SITE, poster);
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
    items.push({
      id: host.dramaId(nativeId),
      source: host.source,
      sourceId: nativeId,
      title: title,
      badge: clean(row.remarks) || "",
    });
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
