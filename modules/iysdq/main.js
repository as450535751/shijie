// 影视大全 站源模块
"use strict";

const siteName = "影视大全";

const desktopUA =
  "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
  "(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36";

// 内置线路（发布页不可用时兜底）
const SEED_BASE = "https://www.iysdq1.com";
// 发布页（go.html，里面 location.replace 到真实域名）
const PUBLISH_PAGES = ["https://www.ysdqcn.com/go.html"];

const LIST_PREFIX = "/vodshow/";
const LIST_SEP = "--------";
const LIST_TAIL = "---.html";
const DETAIL_PREFIX = "/voddetail/";
const DETAIL_TAIL = ".html";
const PLAY_PREFIX = "/vodplay/";
const SEARCH_URL = "/vodsearch/{kw}-------------.html";
const DETAIL_RE = /\/voddetail\/(\d+)/;
const PAGED = true;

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
  const value = String(text === null || text === undefined ? "" : text).trim();
  if (max <= 0 || value.length <= max) return value;
  return value.slice(0, max).trim() + "…";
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
function pickUsable(variants, referer) {
  let defMedia = null, defUrl = "";
  for (const v of variants) {
    const media = buildMedia(v.url, v.referer || referer, 5000);
    if (media.playlist && media.playlist.length > 0) {
      defMedia = Object.assign({}, media, { quality: v.quality || 0 });
      defUrl = v.url;
      break;
    }
  }
  if (defMedia === null) defMedia = variants[0];
  const out = [defMedia];
  for (const v of variants) {
    if (v.url === defUrl) continue;
    out.push({ url: v.url, referer: v.referer || referer, quality: v.quality || 0 });
  }
  return out;
}

// ===================== 换源（发布页）=====================
const PROBE_TIMEOUT = 5000;
// 发布页是 go.html，里面用 location.replace 跳到真实域名
function parsePublish(html) {
  const m = /location\.replace\(\s*["']([^"']+)["']\s*\)/.exec(String(html || ""));
  if (!m) return "";
  const url = m[1].trim();
  return /^https?:\/\//i.test(url) ? url : "";
}
function loadLines(force) {
  if (force !== true) {
    const cached = host.cacheGet("lines");
    if (cached) { try { const p = JSON.parse(String(cached)); if (Array.isArray(p) && p.length > 0) return p; } catch (e) {} }
  }
  const lines = [];
  const seen = {};
  for (const page of PUBLISH_PAGES) {
    const html = fetchText(page, page, 15000);
    if (html === "") continue;
    const url = parsePublish(html);
    if (url === "") continue;
    const host = /^(?:https?):\/\/([^/?#]+)/i.exec(url);
    if (!host || seen[host[1]]) continue;
    seen[host[1]] = true;
    lines.push({ url: url, testUrl: url + "/", host: host[1] });
  }
  if (lines.length > 0) host.cacheSet("lines", JSON.stringify(lines), 6 * 3600 * 1000);
  return lines.length > 0 ? lines : null;
}
function currentLine() {
  const state = readState("site");
  if (state.line) return state.line;
  return SEED_BASE;
}
function setLine(url) {
  host.exclusive(function () {
    const state = readState("site");
    state.line = url;
    state.lineAt = Date.now();
    writeState("site", state);
  });
}
function probeLine(line) {
  const started = Date.now();
  try {
    const r = host.fetch({
      url: line.testUrl || line.url,
      headers: { "User-Agent": desktopUA, Accept: "*/*" },
      timeoutMs: PROBE_TIMEOUT, limit: 64 * 1024, followRedirects: true, anyStatus: true, direct: true,
    });
    if (r.status === 200 || r.status === 301 || r.status === 302) return Date.now() - started;
    return -1;
  } catch (e) { return -1; }
}
function rankLines(lines) {
  const res = [];
  for (const line of lines) res.push({ line: line, cost: probeLine(line) });
  res.sort(function (a, b) {
    if (a.cost < 0 && b.cost < 0) return 0;
    if (a.cost < 0) return 1;
    if (b.cost < 0) return -1;
    return a.cost - b.cost;
  });
  return res;
}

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

// ===================== 站点解析 =====================
const CATEGORIES = [
  ["1", "电影"], ["2", "电视剧"], ["3", "综艺"], ["4", "动漫"], ["5", "短剧"],
];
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

const ROUTES = {
  list: function (base, cat, page) {
    const origin = originOf(base);
    // 不分页的站点（ixcyy）用 /v/1.html，带页码会 404
    if (PAGED !== true) return origin + LIST_PREFIX + cat + LIST_TAIL;
    return origin + LIST_PREFIX + cat + LIST_SEP + page + LIST_TAIL;
  },
  detail: function (base, id) { return originOf(base) + DETAIL_PREFIX + id + DETAIL_TAIL; },
  play: function (base, id, line, ep) {
    return originOf(base) + PLAY_PREFIX + id + "-" + line + "-" + ep + ".html";
  },
  search: function (base, kw, page) {
    return originOf(base) + SEARCH_URL.replace("{kw}", encodeURIComponent(kw)).replace("{page}", page);
  },
};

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

// 卡片：div.public-list-box
function parseList(html, base) {
  const tree = host.parseHtml(html);
  const cards = collect(tree, function (n) { return hasClass(n, "public-list-box"); });
  const items = [];
  const seen = {};
  for (const card of cards) {
    const link = first(card, function (n) { return n.tag === "a" && hasClass(n, "public-list-exp"); });
    if (!link) continue;
    const href = attr(link, "href");
    const m = DETAIL_RE.exec(href);
    if (!m) continue;
    const nativeId = m[1];
    if (seen[nativeId]) continue;
    seen[nativeId] = true;

    const image = first(card, function (n) { return n.tag === "img"; });
    const titleLink = first(card, function (n) { return n.tag === "a" && hasClass(n, "time-title"); });
    // 列表页标题在 a.time-title，搜索页在 div.thumb-txt
    const thumbTxt = first(card, function (n) { return hasClass(n, "thumb-txt"); });
    let title = clean(attr(titleLink, "title")) || clean(nodeText(titleLink)) || clean(attr(link, "title"));
    if (title === "") title = clean(nodeText(thumbTxt));
    if (title === "") title = clean(attr(image, "alt")).replace(/封面图$/, "");
    if (title === "") continue;

    const item = { nativeId: nativeId, title: title };
    const cover = absolute(base, attr(image, "data-src") || attr(image, "src"));
    if (cover !== "" && cover.indexOf("img-bj-k") < 0) item.cover = cover;

    const note = first(card, function (n) { return hasClass(n, "public-list-prb"); });
    if (note) { const t = clean(nodeText(note)); if (t !== "") item.badge = t; }
    items.push(item);
  }
  return items;
}

function catalogPage(page, category) {
  const current = Math.max(1, Number(page) || 1);
  const id = String(category === null || category === undefined ? "" : category).trim();
  const cat = /^[0-9]+$/.test(id) ? id : "1";
  const base = currentLine();
  const html = fetchText(ROUTES.list(base, cat, current), originOf(base) + "/", 20000);
  if (html === "") throw new Error(siteName + "列表加载失败，换一条线路试试");

  const raw = parseList(html, base);
  const items = [];
  for (const e of raw) {
    items.push({
      id: host.dramaId(e.nativeId),
      source: host.source,
      sourceId: e.nativeId,
      title: e.title,
      cover: e.cover || "",
      badge: e.badge || "",
      categoryName: categoryName(cat),
      category: categoryName(cat),
    });
  }
  return { items: items, hasMore: PAGED === true ? items.length >= 20 : false };
}

// 详情：多组 anthology-list-box，每组一条线路
function parseDetail(html, base, nativeId) {
  const tree = host.parseHtml(html);

  const titleNode = first(tree, function (n) { return n.tag === "h3" && hasClass(n, "slide-info-title"); });
  const title = clean(nodeText(titleNode)) || nativeId;

  const image = first(tree, function (n) { return n.tag === "img" && hasClass(n, "lazy"); });
  const cover = image ? absolute(base, attr(image, "data-src") || attr(image, "src")) : "";

  const introNode = first(tree, function (n) { return hasClass(n, "slide-info") && !hasClass(n, "hide"); });
  const intro = introNode ? truncate(clean(nodeText(introNode)), 800) : "";

  // 线路名只在 anthology-tab 容器里取，否则会抓到顶部导航的「首页/电影」
  const lineNames = [];
  const tabBox = first(tree, function (n) { return hasClass(n, "anthology-tab"); });
  if (tabBox) {
    for (const tab of collect(tabBox, function (n) { return hasClass(n, "swiper-slide"); })) {
      const t = clean(nodeText(tab));
      if (t !== "" && t.indexOf("http") < 0) lineNames.push(t);
    }
  }

  const boxes = collect(tree, function (n) { return hasClass(n, "anthology-list-box"); });
  const chapters = [];
  let lineIndex = 0;
  for (const box of boxes) {
    const links = collect(box, function (n) { return n.tag === "a" && /\/[a-z]+\/[0-9]+-[0-9]+-[0-9]+\.html/.test(attr(n, "href")); });
    if (links.length === 0) continue;
    const lineName = lineNames[lineIndex] || ("线路" + (lineIndex + 1));
    lineIndex++;
    for (let i = 0; i < links.length; i++) {
      const href = attr(links[i], "href");
      const label = clean(nodeText(links[i])) || ("第" + (i + 1) + "集");
      chapters.push({ key: lineIndex + "_" + i, title: lineName + " · " + label, videoUrl: absolute(base, href) });
    }
  }
  if (chapters.length === 0) return null;

  const drama = { title: title, sourceId: nativeId };
  if (cover !== "") drama.cover = cover;
  if (intro !== "") drama.intro = intro;
  return { drama: drama, chapters: chapters };
}

function detail(sourceId) {
  const nativeId = String(sourceId === null || sourceId === undefined ? "" : sourceId).trim();
  if (nativeId === "") throw new Error(siteName + "剧集标识无效，请刷新后重试");
  const base = currentLine();
  const html = fetchText(ROUTES.detail(base, nativeId), originOf(base) + "/", 20000);
  if (html === "") throw new Error(siteName + "详情加载失败，换一条线路试试");

  const parsed = parseDetail(html, base, nativeId);
  if (!parsed || !parsed.drama) throw new Error(siteName + "详情解析失败，换一条线路试试");

  const drama = parsed.drama;
  drama.id = host.dramaId(nativeId);
  drama.source = host.source;
  drama.sourceId = nativeId;
  drama.totalEpisode = parsed.chapters.length;

  const chapters = [];
  for (const c of parsed.chapters) {
    chapters.push({
      id: host.chapterId(nativeId, c.key),
      source: host.source,
      title: c.title,
      currentEpisode: Number(c.key.split("_").pop()) + 1 || 1,
      videoUrl: c.videoUrl,
      referer: originOf(base) + "/",
    });
  }
  if (chapters.length === 0) throw new Error(siteName + "该剧暂时没有可播放的分集");
  return { drama: drama, chapters: chapters };
}

// 播放页 player_aaaa，encrypt=0 明文
function playerConfigOf(html) {
  const text = String(html || "");
  const idx = text.indexOf("player_aaaa");
  if (idx < 0) return null;
  const start = text.indexOf("{", idx);
  if (start < 0) return null;
  let depth = 0, inStr = false, esc = false, end = -1;
  for (let i = start; i < text.length; i++) {
    const ch = text.charAt(i);
    if (inStr) {
      if (esc) esc = false;
      else if (ch === "\\") esc = true;
      else if (ch === '"') inStr = false;
      continue;
    }
    if (ch === '"') { inStr = true; continue; }
    if (ch === "{") depth++;
    else if (ch === "}") { depth--; if (depth === 0) { end = i; break; } }
  }
  if (end < 0) return null;
  try { return JSON.parse(text.slice(start, end + 1)); } catch (e) { return null; }
}

function resolveMedia(task) {
  const chapter = (task && task.chapter) || {};
  const pageUrl = String(chapter.videoUrl || "").trim();
  if (pageUrl === "") throw new Error(siteName + "该集暂无可播放地址，换一集试试");

  const base = currentLine();
  const html = fetchText(pageUrl, originOf(base) + "/", 20000);
  if (html === "") throw new Error(siteName + "播放页加载失败，换一条线路试试");

  const config = playerConfigOf(html);
  if (!config) throw new Error(siteName + "该集没有解析到播放数据，换一条线路试试");
  if (Number(config.encrypt) !== 0) throw new Error(siteName + "该线路加密方式不支持，换一条线路试试");

  let address = String(config.url || "").replace(/\\\//g, "/").trim();
  if (address === "") throw new Error(siteName + "该集没有播放地址，换一条线路试试");
  if (!/^https?:\/\//i.test(address)) address = absolute(originOf(base) + "/", address);

  return buildMedia(address, originOf(base) + "/");
}

function search(page, query) {
  const kw = String(query === null || query === undefined ? "" : query).trim();
  if (kw === "") return { items: [], hasMore: false };
  const current = Math.max(1, Number(page) || 1);
  const base = currentLine();
  const html = fetchText(ROUTES.search(base, kw, current), originOf(base) + "/", 20000);
  if (html === "") return { items: [], hasMore: false };

  const raw = parseList(html, base);
  const items = [];
  for (const e of raw) {
    items.push({
      id: host.dramaId(e.nativeId),
      source: host.source,
      sourceId: e.nativeId,
      title: e.title,
      cover: e.cover || "",
      badge: e.badge || "",
    });
  }
  return { items: items, hasMore: PAGED === true ? items.length >= 20 : false };
}

// ===================== 定制功能：换源 =====================
function customActionUi(state) {
  const lines = loadLines(false);
  const base = currentLine();
  const rows = [{ type: "label", name: "当前线路：" + base }];
  rows.push({ type: "button", name: "自动测速并选择最快线路", action: "auto" });
  if (lines && lines.length > 0) {
    rows.push({ type: "label", name: "发布页共 " + lines.length + " 条线路" });
    for (const item of lines.slice(0, 10)) rows.push({ type: "button", name: "使用 " + item.host, action: "use:" + item.url });
  } else {
    rows.push({ type: "label", name: "未取到发布页线路，点下面按钮重抓" });
  }
  rows.push({ type: "button", name: "重新抓取发布页", action: "refresh" });
  return { rows: rows };
}

function customAction(action, state, form) {
  const cur = state && typeof state === "object" ? state : {};
  if (action === "refresh") {
    const fresh = loadLines(true);
    if (!fresh) return { error: { message: "发布页抓取失败，稍后重试" } };
    return { state: cur, ui: customActionUi(cur) };
  }
  if (action === "auto") {
    const lines = loadLines(false);
    if (!lines || lines.length === 0) return { error: { message: "没有可测速的线路" } };
    const ranked = rankLines(lines);
    const best = ranked.find(function (x) { return x.cost >= 0; });
    if (!best) return { error: { message: "所有线路都超时，稍后重试" } };
    setLine(best.line.url);
    const rows = [{ type: "label", name: "已切到最快：" + best.line.host + " (" + best.cost + "ms)" }];
    for (const item of ranked.slice(0, 10)) {
      rows.push({ type: "button", name: "[" + (item.cost >= 0 ? item.cost + "ms" : "超时") + "] " + item.line.host, action: "use:" + item.line.url });
    }
    rows.push({ type: "button", name: "重新抓取发布页", action: "refresh" });
    return { state: cur, ui: { rows: rows } };
  }
  if (action.indexOf("use:") === 0) { setLine(action.slice(4)); return { state: cur }; }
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
