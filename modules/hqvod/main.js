// 高清点播 hqvod 站源模块
//
// 站点形态：maccms10 HTML 站 + 独立解析站（签名鉴权 → AES 加密返回 m3u8）
// 关键链路：详情页取 11 条线路的分集 → 播放页取 player_aaaa → 解析站签名 POST → AES 解密 → 直连 m3u8
// 运行环境 goja：无 fetch / URL / Buffer / async，网络走 host.fetch

// ========== 【常量】 ==========

const site = "https://hqvod.com";
const siteName = "高清点播";
const pageSize = 40;
const listTtl = 30 * 60 * 1000;
const searchPageLimit = 60;

const defaultParseHost = "xn--2p1a.bfapi.cyou";
const parseCacheKey = "parse-host";
const parseTtl = 6 * 3600 * 1000;

const desktopUA =
  "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
  "(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36";

// 分类 id 会写进用户数据，发布后不能改。
// 站点分类树：/fenlei/{1..4}.html 是四个频道，频道下每个类型对应一个
// /show/{tid}---{类型}-----{page}---.html；类型清单抓侧栏筛选取到（13/22/17/6 项）。
const baseCategories = [
  { id: "movie", name: "电影" },
  { id: "tv", name: "电视剧" },
  { id: "anime", name: "动漫" },
  { id: "show", name: "综艺" },
];

// maccms type id：fenlei/{tid}-{page}.html
const typeIdOf = { movie: "1", tv: "2", anime: "3", show: "4" };

// 频道下的类型筛选；每项都是站点 /show/ 页真实给过的链接
const classOf = {
  movie: ["喜剧", "爱情", "恐怖", "动作", "科幻", "剧情", "战争", "警匪", "犯罪", "动画", "奇幻", "武侠", "冒险"],
  tv: ["爱情", "言情", "都市", "家庭", "战争", "喜剧", "古装", "武侠", "偶像", "历史", "悬疑", "科幻",
    "冒险", "惊悚", "犯罪", "运动", "恐怖", "剧情", "奇幻", "纪录片", "灾难", "动作"],
  anime: ["科幻", "热血", "推理", "搞笑", "冒险", "校园", "动作", "机战", "运动",
    "战争", "少女", "原创", "亲子"],
  show: ["真人秀", "音乐", "喜剧", "脱口秀", "文化", "美食"],
};

// ========== 【工具】 ==========

function clean(text) {
  return String(text === undefined || text === null ? "" : text).replace(/\s+/g, " ").trim();
}

function truncate(text, limit) {
  const chars = Array.from(clean(text));
  return chars.length <= limit ? chars.join("") : chars.slice(0, limit).join("") + "…";
}

function attr(node, name) {
  return (node && node.attrs && node.attrs[String(name).toLowerCase()]) || "";
}

function htmlUnescape(text) {
  const map = {
    "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": '"',
    "&#39;": "'", "&#x27;": "'", "&nbsp;": " ",
  };
  return String(text || "").replace(/&(?:amp|lt|gt|quot|#39|#x27|nbsp);/g, (m) => map[m] || m);
}

function nodeText(node) {
  if (!node) return "";
  if (!node.tag) return node.text || "";
  let text = "";
  for (const child of node.children || []) text += nodeText(child);
  return text;
}

function collect(node, predicate, out) {
  out = out || [];
  if (node.tag && predicate(node)) out.push(node);
  for (const child of node.children || []) collect(child, predicate, out);
  return out;
}

function first(node, predicate) {
  const found = collect(node, predicate);
  return found.length > 0 ? found[0] : null;
}

function classTokens(node) {
  const value = attr(node, "class");
  return value === "" ? [] : value.split(/\s+/);
}

function hasClass(node, name) {
  return classTokens(node).indexOf(name) >= 0;
}

function hasAnyClass(node, names) {
  const tokens = classTokens(node);
  for (const name of names) if (tokens.indexOf(name) >= 0) return true;
  return false;
}

function readState(name) {
  try {
    const raw = host.loadState(name);
    if (!raw) return {};
    const value = JSON.parse(raw);
    return value !== null && typeof value === "object" ? value : {};
  } catch (error) {
    return {};
  }
}

function writeState(name, value) {
  try {
    host.saveState(name, JSON.stringify(value));
  } catch (error) {
    host.log(siteName + "写入状态失败：" + message(error));
  }
}

function message(error) {
  const text = error && error.message ? String(error.message) : String(error);
  return text.length > 160 ? text.slice(0, 160) : text;
}

function absolute(address) {
  const value = clean(address);
  if (value === "") return "";
  if (value.indexOf("//") === 0) return "https:" + value;
  if (/^https?:\/\//i.test(value)) return value;
  return host.resolveUrl(site + "/", value);
}

// ========== 【解析站】签名与解密 ==========

// 必需的 8 个工具函数之一：取 md5 小写 hex
function md5Hex(text) {
  return host.hexEncode(host.md5(host.utf8Encode(String(text))));
}

// RC4，返回字节数组（不能拼字符串：解析站的密文是任意字节）
function rc4Bytes(keyText, dataBytes) {
  const s = [];
  for (let i = 0; i < 256; i++) s[i] = i;
  const key = host.utf8Encode(keyText);
  let j = 0;
  for (let i = 0; i < 256; i++) {
    j = (j + s[i] + key[i % key.length]) & 255;
    const swap = s[i]; s[i] = s[j]; s[j] = swap;
  }
  const out = new Uint8Array(dataBytes.length);
  let a = 0; j = 0;
  for (let n = 0; n < dataBytes.length; n++) {
    a = (a + 1) & 255;
    j = (j + s[a]) & 255;
    const swap = s[a]; s[a] = s[j]; s[j] = swap;
    out[n] = dataBytes[n] ^ s[(s[a] + s[j]) & 255];
  }
  return out;
}

function pkcs7Unpad(bytes) {
  if (bytes.length === 0) return bytes;
  const pad = bytes[bytes.length - 1];
  if (pad < 1 || pad > 16) return bytes;
  return bytes.subarray(0, bytes.length - pad);
}

// 解析站缓存键：md5(url) + " P"，取末 22 位
function parseCacheKeyOf(urlValue) {
  return (md5Hex(urlValue) + " P").slice(-22);
}

function sealWithSite(cacheKey, plainText) {
  return host.base64Encode(rc4Bytes(cacheKey, host.utf8Encode(plainText)));
}

// 按播放页参数构造解析接口请求体：url / key / vkey / ckey
function parseBody(token, hostName, next, seconds) {
  const urlValue = token + "&next=" + next;
  const cacheKey = parseCacheKeyOf(urlValue);
  return {
    url: urlValue,
    key: sealWithSite(cacheKey, md5Hex(urlValue + "stray")),
    vkey: sealWithSite(cacheKey, String(seconds) + md5Hex(cacheKey + "stray")),
    ckey: sealWithSite(cacheKey, md5Hex(hostName + "stray")),
  };
}

function urlEncodeForm(body) {
  const pairs = [];
  for (const key of ["url", "key", "vkey", "ckey"]) {
    pairs.push(key + "=" + encodeURIComponent(body[key]));
  }
  return pairs.join("&");
}

function parseHostCache() {
  const cached = host.cacheGet(parseCacheKey);
  if (cached) return clean(cached);
  return "";
}

function currentParseHost() {
  const state = readState("parse");
  const saved = clean(state.host);
  if (saved !== "") return saved;
  return parseHostCache() || defaultParseHost;
}

// 从 static/player/parse.js 里抓当前解析站域名（站点换域时无需发新版）
function discoverParseHost() {
  try {
    const response = host.fetchText({
      url: site + "/static/player/parse.js",
      referer: site + "/",
      userAgent: desktopUA,
    });
    const match = /https?:\/\/([a-z0-9][a-z0-9.-]*)\/player\//i.exec(response.body || "");
    if (match) {
      const found = match[1].toLowerCase();
      host.cacheSet(parseCacheKey, found, parseTtl);
      return found;
    }
  } catch (error) {
    host.log(siteName + "解析站域名提取失败：" + message(error));
  }
  return "";
}

// ========== 【取数】 ==========

// 带 Set-Cookie 挑战的两段式请求：maccms 播放页首次常回 403 + 一个 cookie
function fetchTextWithCookieCookie(url, referer) {
  let response;
  try {
    response = host.fetch({
      url: url,
      headers: {
        "User-Agent": desktopUA,
        Accept: "text/html,application/xhtml+xml",
        Referer: referer || site + "/",
      },
      timeoutMs: 20000,
      limit: 3 * 1024 * 1024,
      followRedirects: true,
      anyStatus: true,
    });
  } catch (error) {
    throw new Error(siteName + "请求失败：" + message(error));
  }

  let body = String(response.body || "");
  if (response.status === 200 && body.indexOf("player_aaaa") >= 0) return body;

  const cookies = cookieHeaderOf(response.headers);
  if (cookies === "") {
    if (response.status >= 400) {
      throw new Error(siteName + "播放页被拦截（HTTP " + response.status + "）");
    }
    return body;
  }

  const retry = host.fetch({
    url: url,
    headers: {
      "User-Agent": desktopUA,
      Accept: "text/html,application/xhtml+xml",
      Referer: referer || site + "/",
      Cookie: cookies,
    },
    timeoutMs: 20000,
    limit: 3 * 1024 * 1024,
    followRedirects: true,
    anyStatus: true,
  });
  body = String(retry.body || "");
  if (retry.status >= 400 && body.indexOf("player_aaaa") < 0) {
    throw new Error(siteName + "播放页被拦截（HTTP " + retry.status + "）");
  }
  return body;
}

function cookieHeaderOf(headers) {
  if (!headers) return "";
  let raw = headers["Set-Cookie"] || headers["set-cookie"] || "";
  if (Array.isArray(raw)) raw = raw.join("\n");
  const pairs = [];
  for (const line of String(raw).split(/\n+/)) {
    const head = clean(line).split(";")[0];
    if (head !== "" && head.indexOf("=") > 0) pairs.push(head);
  }
  return pairs.join("; ");
}

function fetchHtml(path, referer) {
  const address = path.indexOf("http") === 0 ? path : site + path;
  const cached = host.cacheGet("html-" + address);
  if (cached !== null) return cached;
  const response = host.fetch({
    url: address,
    headers: {
      "User-Agent": desktopUA,
      Accept: "text/html,application/xhtml+xml",
      Referer: referer || site + "/",
    },
    timeoutMs: 20000,
    limit: 4 * 1024 * 1024,
    followRedirects: true,
    anyStatus: true,
  });
  const body = String(response.body || "");
  if (response.status >= 400 || body.length < 200) {
    throw new Error(siteName + "页面打不开（HTTP " + response.status + "）");
  }
  try { host.cacheSet("html-" + address, body, listTtl); } catch (error) { /* 缓存失败不影响 */ }
  return body;
}

// 列表页路径：频道第 1 页 /fenlei/1.html，第 N 页 /fenlei/1-N.html；
// 类型筛选第 N 页 /show/1---喜剧-----N---.html
function listPath(category, page) {
  const parts = String(category || "").split("-");
  const tid = typeIdOf[parts[0]];
  if (!tid) return "";
  const cls = parts.length > 1 ? parts.slice(1).join("-") : "";
  if (cls === "") {
    return page === 1 ? "/fenlei/" + tid + ".html" : "/fenlei/" + tid + "-" + page + ".html";
  }
  return "/show/" + tid + "---" + encodeURIComponent(cls) + "-----" + page + "---.html";
}

// ========== 【解析：列表】 ==========

function slugOfHref(href) {
  const match = /\/xiangqing\/(\d+)\.html/i.exec(clean(href));
  return match ? match[1] : "";
}

function dramaOfCard(anchor, image, categoryName) {
  const sourceId = slugOfHref(attr(anchor, "href"));
  if (sourceId === "") return null;
  const title =
    htmlUnescape(clean(attr(anchor, "title"))) ||
    htmlUnescape(clean(attr(image, "alt"))).replace(/封面图$/, "") ||
    sourceId;

  // 卡片上叠的两个角标：public-prt 是评分，public-list-prb 是状态（HD / 已完结·全12集）
  let score = "";
  let badge = "";
  for (const span of collect(anchor, (node) => node.tag === "span")) {
    if (hasClass(span, "public-prt") && score === "") score = htmlUnescape(clean(nodeText(span)));
    if (hasClass(span, "public-list-prb") && badge === "") badge = htmlUnescape(clean(nodeText(span)));
  }
  const scoreValue = Number(score);

  return {
    id: host.dramaId(sourceId),
    source: host.source,
    sourceId: sourceId,
    title: title,
    name: title,
    cover: absolute(attr(image, "data-src") || attr(image, "src")),
    categoryName: categoryName || "",
    score: scoreValue > 0 ? scoreValue.toFixed(1) : undefined,
    badge: badge !== "" ? badge : undefined,
  };
}

function listOf(html, categoryName) {
  const tree = host.parseHtml(html);
  const anchors = collect(tree, (node) =>
    node.tag === "a" && slugOfHref(attr(node, "href")) !== "" && attr(node, "title") !== "");

  const items = [];
  const seen = {};
  for (const anchor of anchors) {
    const image = first(anchor, (node) => node.tag === "img");
    const drama = dramaOfCard(anchor, image || {}, categoryName);
    if (!drama || seen[drama.sourceId]) continue;
    seen[drama.sourceId] = true;
    items.push(drama);
  }
  return items;
}

function hasNextPage(html, page) {
  return html.indexOf("第" + (page + 1) + "页") >= 0;
}

// 详情简介：占位串当空值，避免把「暂无简介」当正文展示
function introText(value) {
  const text = clean(value).replace(/^(描述|简介)[:：]\s*/, "");
  if (/^(暂无简介|暂无介绍|暂无概要|暂无|无简介|-+)/.test(text)) return "";
  return text;
}

// ========== 【解析：详情与分集】 ==========

function detailMeta(html) {
  const tree = host.parseHtml(html);
  const titleNode = first(tree, (node) => hasClass(node, "this-desc-title"));
  const title = htmlUnescape(clean(nodeText(titleNode)));

  const backdrop = /class="this-pic-bj"[^>]*background-image:\s*url\('([^']+)'\)/i.exec(html);
  const cover = backdrop ? absolute(backdrop[1]) : "";

  const descNode = first(tree, (node) => attr(node, "id") === "height_limit");
  let intro = htmlUnescape(clean(nodeText(descNode)));
  intro = intro.replace(/^描述:\s*/, "");

  const scoreMatch = /class="fraction">([\d.]+)</.exec(html);
  const yearMatch = /<span>(19|20)\d{2}<\/span>/.exec(html);
  const finished = /<span>已完结<\/span>/.test(html);
  const tags = [];
  const tagBox = first(tree, (node) => hasClass(node, "this-desc-tags"));
  if (tagBox) {
    for (const span of collect(tagBox, (node) => node.tag === "span")) {
      const value = htmlUnescape(clean(nodeText(span)));
      if (value !== "" && tags.indexOf(value) < 0) tags.push(value);
    }
  }
  return {
    title: title,
    cover: cover,
    intro: intro,
    score: scoreMatch ? scoreMatch[1] : "",
    onlineDate: yearMatch ? yearMatch[0].replace(/<[^>]+>/g, "") : "",
    tags: tags,
    releaseStatus: finished ? "finished" : undefined,
  };
}

// 详情页结构：anthology-tab 里是线路名（顺序与 anthology-list-box 一一对应）
// 线路名后面可能跟一个 <span class="badge">集数</span>，要剔掉
function lineNamesOf(tree) {
  const names = [];
  const tab = first(tree, (node) => hasClass(node, "anthology-tab"));
  if (!tab) return names;
  const slides = collect(tab, (node) => hasAnyClass(node, ["swiper-slide"]));
  for (const slide of slides) {
    let text = "";
    for (const child of slide.children || []) {
      if (child.tag && hasClass(child, "badge")) continue;
      text += nodeText(child);
    }
    names.push(htmlUnescape(clean(text)));
  }
  return names;
}

function lineBoxesOf(tree) {
  return collect(tree, (node) => hasClass(node, "anthology-list-box"));
}

function episodesOfBox(box) {
  const links = collect(box, (node) => node.tag === "a" && /\d+-\d+\.html$/.test(attr(node, "href")));
  const episodes = [];
  for (const link of links) {
    const href = clean(attr(link, "href"));
    const label = htmlUnescape(clean(nodeText(link)));
    const order = /-(\d+)\.html$/.exec(href);
    if (href === "") continue;
    episodes.push({ href: href, label: label, order: order ? Number(order[1]) : episodes.length + 1 });
  }
  episodes.sort((left, right) => left.order - right.order);
  return episodes;
}

function chapterTitle(lineName, label, index) {
  const epName = label !== "" ? label : "第 " + (index + 1) + " 集";
  return lineName !== "" ? lineName + " · " + epName : epName;
}

// ========== 【导出】 ==========

// 解析站只给一条地址；只有清单里真有多个 #EXT-X-STREAM-INF 才是清晰度，
// 否则原样返回（不造 quality 全是 0 的 variants）
function streamVariants(text, masterUrl) {
  const base = String(masterUrl).replace(/[?#].*$/, "").replace(/\/[^/]*$/, "/");
  const out = [];
  let attributes = "";
  for (const raw of String(text || "").split(/\r?\n/)) {
    const line = raw.trim();
    if (line === "") continue;
    if (line.indexOf("#EXT-X-STREAM-INF") === 0) { attributes = line; continue; }
    if (line.charAt(0) === "#" || attributes === "") continue;
    const match = /RESOLUTION=(\d+)x(\d+)/i.exec(attributes);
    const height = match ? Number(match[2]) : 0;
    out.push({
      url: /^https?:\/\//i.test(line) ? line : base + line,
      quality: height,
      qualityLabel: qualityLabelOf(height),
    });
    attributes = "";
  }
  return out;
}

function qualityLabelOf(height) {
  if (height >= 2160) return "4K";
  if (height >= 1440) return "1440P";
  if (height >= 1080) return "1080P";
  if (height >= 720) return "720P";
  if (height >= 480) return "480P";
  return height > 0 ? height + "P" : "";
}

// 抓一次清单判定清晰度；抓不到就保持原地址（播放器自己可能能拉通）
function withQuality(media) {
  const address = String(media.url || "");
  if (!/\.m3u8(\?|$)/i.test(address)) return media;
  let text = "";
  try {
    const got = host.fetchPlaylist({
      url: address,
      referer: media.referer,
      credentials: { referer: media.referer, userAgent: desktopUA },
    });
    text = got && typeof got.playlist === "string" ? got.playlist : "";
  } catch (error) {
    return media;
  }
  if (text.indexOf("#EXT-X-STREAM-INF") < 0) return media;

  const list = streamVariants(text, address);
  if (list.length === 0) return media;
  list.sort((left, right) => right.quality - left.quality);
  media.url = list[0].url;
  media.quality = list[0].quality;
  if (list.length > 1) media.variants = list;
  return media;
}

module.exports = {
  validCategory(category) {
    const value = clean(category);
    if (value === "") return true;
    const parts = value.split("-");
    if (!typeIdOf[parts[0]]) return false;
    if (parts.length === 1) return true;
    return (classOf[parts[0]] || []).indexOf(parts.slice(1).join("-")) >= 0;
  },

  categories(force) {
    if (!force) {
      const cached = host.cacheGet("categories-v2");
      if (cached !== null) {
        try { return JSON.parse(cached); } catch (error) { /* 缓存坏了就用常量 */ }
      }
    }
    const items = [];
    for (const base of baseCategories) {
      items.push({ id: base.id, name: base.name, group: base.name });
      for (const cls of classOf[base.id] || []) {
        items.push({ id: base.id + "-" + cls, name: cls, group: base.name });
      }
    }
    try { host.cacheSet("categories-v2", JSON.stringify(items), 12 * 3600 * 1000); }
    catch (error) { host.log(siteName + "分类缓存写入失败：" + message(error)); }
    return items;
  },

  catalogPage(page, category) {
    const current = Math.max(1, Math.floor(Number(page) || 1));
    // 旧版本留下的 rank/new 之类的 id 直接回落到电影频道，避免发现页报错
    const selected = this.validCategory(clean(category)) && clean(category) !== "" ? clean(category) : "movie";
    const parts = selected.split("-");
    const cls = parts.length > 1 ? parts.slice(1).join("-") : "";
    const nameOf = baseCategories.filter((entry) => entry.id === parts[0])[0];
    const categoryName = cls !== "" ? cls : (nameOf ? nameOf.name : "");

    const path = listPath(selected, current);
    if (path === "") return { items: [], hasMore: false };

    const html = fetchHtml(path, site + "/");
    const items = listOf(html, categoryName);

    return {
      items: items,
      hasMore: items.length >= pageSize && hasNextPage(html, current),
      warning: items.length === 0 ? siteName + "第 " + current + " 页没有内容" : "",
    };
  },

  search(page, query) {
    const keyword = clean(query);
    const current = Math.max(1, Math.floor(Number(page) || 1));
    if (keyword === "" || current > searchPageLimit) return { items: [], hasMore: false };

    const key = encodeURIComponent(keyword);
    const suffix = current > 1 ? "----------" + current + "---.html" : "-------------.html";
    const html = fetchHtml("/sousuo/" + key + suffix, site + "/sousuo/");
    const items = listOf(html, "");
    return { items: items, hasMore: items.length > 0 && hasNextPage(html, current) };
  },

  detail(sourceId) {
    const id = clean(sourceId);
    if (id === "") throw new Error(siteName + "影片 ID 为空");

    const html = fetchHtml("/xiangqing/" + id + ".html", site + "/");
    const tree = host.parseHtml(html);
    const meta = detailMeta(html);

    const lineNames = lineNamesOf(tree);
    const boxes = lineBoxesOf(tree);
    if (boxes.length === 0) throw new Error(siteName + "该片暂时没有可播放的分集");

    // 线路名要唯一：宿主按「 · 」前的整串分组，重名会被合并成一条线路
    const usedNames = {};
    const chapters = [];
    for (let i = 0; i < boxes.length; i++) {
      const episodes = episodesOfBox(boxes[i]);
      if (episodes.length === 0) continue;

      let lineName = clean(lineNames[i] || "");
      if (lineName === "") lineName = "线路" + (i + 1);
      if (usedNames[lineName]) {
        usedNames[lineName] = usedNames[lineName] + 1;
        lineName = lineName + " " + usedNames[lineName];
      } else {
        usedNames[lineName] = 1;
      }

      for (let j = 0; j < episodes.length; j++) {
        const episode = episodes[j];
        const episodeName = episode.label !== "" ? episode.label : "第 " + (j + 1) + " 集";
        chapters.push({
          id: host.chapterId(id, "L" + (i + 1) + "E" + (j + 1)),
          source: host.source,
          // 多线路才挂线路名分组；单线路不加前缀，选集面板不会多一层
          title: boxes.length > 1 ? chapterTitle(lineName, episode.label, j) : episodeName,
          currentEpisode: j + 1,
          pageUrl: absolute(episode.href),
          referer: site + "/xiangqing/" + id + ".html",
        });
      }
    }

    if (chapters.length === 0) throw new Error(siteName + "该片暂时没有可播放的分集");

    const drama = {
      id: host.dramaId(id),
      source: host.source,
      sourceId: id,
      title: meta.title || id,
      name: meta.title || id,
      intro: truncate(introText(meta.intro), 600),
      desc: truncate(introText(meta.intro), 600),
      cover: meta.cover,
      score: meta.score || undefined,
      onlineDate: meta.onlineDate || undefined,
      tags: meta.tags && meta.tags.length > 0 ? meta.tags : undefined,
      releaseStatus: meta.releaseStatus,
      totalEpisode: chapters.length,
    };
    return { drama: drama, chapters: chapters };
  },

  resolveMedia(task) {
    const chapter = (task && task.chapter) || {};
    const playUrl = clean(chapter.pageUrl);
    if (playUrl === "" || playUrl.indexOf("/bofang/") < 0) {
      throw new Error(siteName + "播放信息无效，请刷新详情后重试");
    }

    const html = fetchTextWithCookieCookie(playUrl, clean(chapter.referer) || site + "/");
    const config = playerConfigOf(html);
    if (!config) throw new Error(siteName + "播放页没有取到播放配置，可能已改版");

    const token = clean(config.url);
    if (token === "") throw new Error(siteName + "该集暂无可播放地址");

    // 直连线路：站点自己给了完整媒体地址
    if (/^https?:\/\//i.test(token)) {
      if (/\.(m3u8|mp4|m4v|flv|ts)(\?|$)/i.test(token)) {
        return withQuality({ url: token, referer: site + "/" });
      }
      throw new Error(siteName + "这条线路要网页解析器才能播，换一条线路试试");
    }

    const nextLink = clean(config.link_next) !== ""
      ? site + clean(config.link_next)
      : playUrl;
    const result = requestParse(token, nextLink, playUrl);
    if (result.variants.length === 0) {
      throw new Error(siteName + "该线路暂不可用，换一条线路试试" + (result.reason ? "（" + result.reason + "）" : ""));
    }
    const picked = result.variants[0];
    return withQuality({ url: picked.url, referer: picked.referer || site + "/" });
  },

  // ---- 定制功能：解析站面板 ----
  customActionUi(state) {
    const current = currentParseHost();
    const rows = [
      { type: "label", name: "当前解析站：" + current },
      { type: "label", name: "线路在详情页按「线路名 · 集名」分组显示" },
      { type: "button", name: "重新探测解析站", action: "discover" },
      { type: "text", key: "manual", name: "手动填解析站域名", value: "", hint: "例如 " + defaultParseHost },
      { type: "button", name: "使用手填域名", action: "apply" },
      { type: "button", name: "恢复默认", action: "reset" },
    ];
    return { rows: rows };
  },

  customAction(action, state, form) {
    if (action === "discover") {
      const found = discoverParseHost();
      if (found === "") return { error: { message: "没从 parse.js 里读到解析站域名" } };
      writeState("parse", { host: found });
      return { state: {}, ui: this.customActionUi({}) };
    }
    if (action === "apply") {
      const value = clean(form && form.manual).toLowerCase().replace(/^https?:\/\//, "").replace(/\/.*$/, "");
      if (value === "") return { error: { message: "先填一个域名" } };
      writeState("parse", { host: value });
      return { state: {}, ui: this.customActionUi({}) };
    }
    if (action === "reset") {
      writeState("parse", { host: "" });
      host.cacheSet(parseCacheKey, "", 1);
      return { state: {}, ui: this.customActionUi({}) };
    }
    return { error: { message: "未知操作" } };
  },
};

// ========== 【解析站调用】 ==========

// 从播放页 HTML 里抠出 player_aaaa 配置
function playerConfigOf(html) {
  const match = /var\s+player_aaaa\s*=\s*(\{[\s\S]*?\})\s*<\/script>/.exec(html);
  if (!match) return null;
  try {
    const value = host.preserveIntegers(match[1]);
    const parsed = JSON.parse(value);
    return parsed && typeof parsed === "object" ? parsed : null;
  } catch (error) {
    host.log(siteName + "播放配置解析失败：" + message(error));
    return null;
  }
}

// 签名 POST → 取 aes_key / aes_iv → 解出 m3u8
function requestParse(token, nextLink, referer) {
  const reasons = [];
  const hosts = [];
  const saved = currentParseHost();
  if (saved !== "") hosts.push(saved);
  const discovered = discoverParseHost();
  if (discovered !== "" && hosts.indexOf(discovered) < 0) hosts.push(discovered);
  if (hosts.indexOf(defaultParseHost) < 0) hosts.push(defaultParseHost);

  for (const hostName of hosts) {
    try {
      const variants = callParseApi(hostName, token, nextLink);
      if (variants.length > 0) {
        if (hostName !== saved) {
          writeState("parse", { host: hostName });
          host.cacheSet(parseCacheKey, hostName, parseTtl);
        }
        return { variants: variants, reason: "" };
      }
      reasons.push(hostName + " 没有返回地址");
    } catch (error) {
      reasons.push(hostName + "：" + message(error));
    }
  }
  return { variants: [], reason: reasons.join("；") };
}

function callParseApi(hostName, token, nextLink) {
  const next = nextLink.replace(/^https?:\/\//, "//");
  const seconds = Math.floor(Date.now() / 1000);
  const body = parseBody(token, hostName, next, seconds);

  const response = host.fetch({
    method: "POST",
    url: "https://" + hostName + "/player/api.php",
    headers: {
      "User-Agent": desktopUA,
      Accept: "application/json, text/plain, */*",
      "Content-Type": "application/x-www-form-urlencoded; charset=UTF-8",
      "X-Requested-With": "XMLHttpRequest",
      Origin: "https://" + hostName,
      Referer: "https://" + hostName + "/player/",
    },
    body: urlEncodeForm(body),
    timeoutMs: 20000,
    limit: 2 * 1024 * 1024,
    followRedirects: true,
    anyStatus: true,
  });

  const text = String(response.body || "");
  let data;
  try {
    data = JSON.parse(host.preserveIntegers(text));
  } catch (error) {
    throw new Error("解析站返回的不是 JSON（HTTP " + response.status + "）");
  }
  if (!data || Number(data.code) !== 200) {
    throw new Error(clean(data && data.msg) || "解析站拒绝了请求");
  }

  const raw = clean(data.url);
  if (raw === "") throw new Error("解析站没有给地址");
  if (/^https?:\/\//i.test(raw)) return [{ url: raw, referer: "https://" + hostName + "/" }];

  const plain = decryptMedia(raw, clean(data.aes_key), clean(data.aes_iv), parseCacheKeyOf(body.url));
  if (plain === "") throw new Error("播放地址解密失败");
  const quality = Number(data.quality) || 0;
  return [{ url: plain, quality: quality, referer: "https://" + hostName + "/" }];
}

// 解析站密钥：aes_key / aes_iv 先经 RC4(缓存键) 还原，再 AES-CBC 解 ciphertext
function decryptMedia(cipherText, keyBase64, ivBase64, cacheKey) {
  if (keyBase64 === "" || ivBase64 === "") return "";
  const keyBytes = host.base64Decode(keyBase64);
  const ivBytes = host.base64Decode(ivBase64);
  if (keyBytes.length !== 16 || ivBytes.length !== 16) return "";

  const key = rc4Bytes(cacheKey, keyBytes);
  const iv = rc4Bytes(cacheKey, ivBytes);
  const sealed = host.base64Decode(cipherText);
  if (sealed.length === 0 || sealed.length % 16 !== 0) return "";
  try {
    const plain = pkcs7Unpad(host.aesCbcDecrypt(key, iv, sealed));
    return clean(host.utf8Decode(plain));
  } catch (error) {
    host.log(siteName + "AES 解密失败：" + message(error));
    return "";
  }
}
