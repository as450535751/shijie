// 奈飞工厂 netflixgc · guoapp 站源模块
//
// 站点形态：maccms10 静态页 + 自家 ds_api（POST 表单，返回 JSON 列表）
// 播放链路：播放页 player_aaaa.url 按 encrypt 处理（2 = base64 再 URL 解码）→ 直连 m3u8
// 关键点：config 有单转义和双转义两种，解析要都吃
// 运行环境 goja：无 fetch / URL / Buffer / async

// ========== 【常量】 ==========

const site = "https://www.netflixgc.com";
const siteName = "奈飞工厂";
const detailHost = site + "/index.php/ds_api/vod";
const pageSize = 40;
const listTtl = 20 * 60 * 1000;
const searchPageLimit = 60;

const desktopUA =
  "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
  "(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36";

// 频道：id 会写进用户数据，发布后不能改
const baseCategories = [
  { id: "movie", name: "电影" },
  { id: "tv", name: "电视剧" },
  { id: "anime", name: "漫剧" },
  { id: "show", name: "综艺" },
  { id: "doc", name: "纪录片" },
];

const typeIdOf = { movie: "1", tv: "2", anime: "3", show: "23", doc: "24" };

// 分类二级分组：站点 index.php/ds_api/vod 的 type 是频道，class/area 是两个筛选维度。
// 综艺(4 项) 与纪录片(7 项) 后者够五项，前者并进纪录片组，避免发现页出现短分组。
const groupOf = { movie: "电影", tv: "电视剧", anime: "漫剧", show: "综艺纪录", doc: "综艺纪录" };

// 类型筛选：逐项用 ds_api POST 实测过 total 与分页首条；total 不足 10 条的不做成分类
// （用户下拉一次就到底），实测 0 条的「魔幻」「综艺-搞笑」已剔除。
const genreOf = {
  movie: ["喜剧", "爱情", "恐怖", "动作", "科幻", "剧情", "犯罪", "奇幻", "悬疑", "惊悚", "冒险"],
  tv: ["古装", "战争", "喜剧", "爱情", "家庭", "犯罪", "动作", "奇幻", "剧情", "悬疑"],
  anime: ["搞笑", "热血", "推理", "校园", "战斗", "日常", "恋爱", "冒险"],
  show: ["真人秀", "音乐", "冒险", "脱口秀"],
  doc: ["人物", "历史", "探索", "自然"],
};

// 地区筛选（ds_api 的 area 参数）：站点以地区分剧，日/韩/泰剧与美片是主要入口
const areaOf = {
  movie: [["美国", "美国电影"], ["日本", "日本电影"], ["韩国", "韩国电影"], ["大陆", "大陆电影"]],
  tv: [["日本", "日剧"], ["韩国", "韩剧"], ["泰国", "泰剧"], ["欧美", "欧美剧"]],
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

function stripTags(text) {
  return clean(htmlUnescape(String(text || "").replace(/<[^>]*>/g, " ")));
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

// ========== 【封面】 ==========
// 站点把一部分封面套了百度图片代理（image.baidu.com/search/down?url=）。
// 实测该代理回 200 但 body 为 0 字节，属于假成功；要拆出真实地址。
function coverOf(raw) {
  let value = clean(raw);
  if (value === "") return "";

  const wrapped = /[?&]url=([^&]+)/.exec(value);
  if (value.indexOf("image.baidu.com") >= 0 && wrapped) {
    try { value = decodeURIComponent(wrapped[1]); } catch (error) { value = wrapped[1]; }
  }
  if (value.indexOf("//") === 0) return "https:" + value;
  if (/^https?:\/\//i.test(value)) return value;
  return "";
}

// ========== 【取数】 ==========

function fetchHtml(path) {
  const address = path.indexOf("http") === 0 ? path : site + path;
  const cached = host.cacheGet("html-" + address);
  if (cached !== null) return cached;

  const response = host.fetch({
    url: address,
    headers: {
      "User-Agent": desktopUA,
      Accept: "text/html,application/xhtml+xml",
      Referer: site + "/",
    },
    timeoutMs: 20000,
    limit: 4 * 1024 * 1024,
    followRedirects: true,
    anyStatus: true,
  });
  const body = String(response.body || "");
  if (response.status >= 400 || body.length < 500) {
    throw new Error(siteName + "页面打不开（HTTP " + response.status + "）");
  }
  try { host.cacheSet("html-" + address, body, listTtl); } catch (error) { /* 忽略 */ }
  return body;
}

// ds_api：POST 表单，返回 { code, page, pagecount, total, list[] }
function fetchList(form, cacheKey) {
  if (cacheKey) {
    const cached = host.cacheGet("api-" + cacheKey);
    if (cached !== null) {
      try { return JSON.parse(cached); } catch (error) { /* 忽略 */ }
    }
  }
  const response = host.fetch({
    method: "POST",
    url: detailHost,
    headers: {
      "User-Agent": desktopUA,
      Accept: "application/json, text/plain, */*",
      "Content-Type": "application/x-www-form-urlencoded; charset=UTF-8",
      Referer: site + "/",
    },
    body: form,
    timeoutMs: 20000,
    limit: 4 * 1024 * 1024,
    followRedirects: true,
    anyStatus: true,
  });
  const text = String(response.body || "");
  let data;
  try {
    data = JSON.parse(host.preserveIntegers(text));
  } catch (error) {
    throw new Error(siteName + "列表接口返回的不是 JSON（HTTP " + response.status + "）");
  }
  if (!data || !Array.isArray(data.list)) {
    throw new Error(siteName + "列表接口没有返回数据");
  }
  if (cacheKey) {
    try { host.cacheSet("api-" + cacheKey, JSON.stringify(data), listTtl); } catch (error) { /* 忽略 */ }
  }
  return data;
}

// ========== 【解析：列表】 ==========

function slugOf(url) {
  const match = /\/voddetail\/(\d+)\.html/i.exec(clean(url));
  return match ? match[1] : "";
}

function dramaOfApi(item, categoryName) {
  const sourceId = clean(item && (item.vod_id || slugOf(item.url)));
  if (sourceId === "") return null;

  const title = stripTags(item.vod_name) || sourceId;
  const tags = stripTags(item.vod_tag);
  const drama = {
    id: host.dramaId(sourceId),
    source: host.source,
    sourceId: sourceId,
    title: title,
    name: title,
    intro: isIntroPlaceholder(item.vod_blurb) ? undefined : (truncate(stripTags(item.vod_blurb), 160) || undefined),
    cover: coverOf(item.vod_pic) || undefined,
    categoryName: categoryName || "",
    score: item.vod_douban_score ? String(item.vod_douban_score) : undefined,
    badge: stripTags(item.vod_remarks) || undefined,
  };
  if (tags !== "") drama.tags = [tags];
  return drama;
}

function listOfApi(data, categoryName) {
  const items = Array.isArray(data && data.list) ? data.list : [];
  const out = [];
  const seen = {};
  for (const item of items) {
    const drama = dramaOfApi(item, categoryName);
    if (!drama || seen[drama.sourceId]) continue;
    seen[drama.sourceId] = true;
    out.push(drama);
  }
  return out;
}

// 搜索页是 HTML：卡片外层 div.flex.rel.overflow，标题在 h3.slide-info-title
function listOfHtml(html, categoryName) {
  const tree = host.parseHtml(html);
  const cards = collect(tree, (node) => {
    if (node.tag !== "div") return false;
    const tokens = classTokens(node);
    return tokens.indexOf("overflow") >= 0 && tokens.indexOf("flex") >= 0;
  });

  const out = [];
  const seen = {};
  for (const card of cards) {
    const link = first(card, (node) =>
      node.tag === "a" && slugOf(attr(node, "href")) !== "");
    if (!link) continue;

    const sourceId = slugOf(attr(link, "href"));
    if (sourceId === "" || seen[sourceId]) continue;

    const titleNode = first(card, (node) => hasAnyClass(node, ["slide-info-title"]));
    const title = stripTags(nodeText(titleNode)) || sourceId;

    const image = first(card, (node) => node.tag === "img");
    const cover = image ? coverOf(attr(image, "data-src") || attr(image, "src")) : "";

    const remarks = [];
    for (const node of collect(card, (child) => hasClass(child, "slide-info-remarks"))) {
      const value = stripTags(nodeText(node));
      if (value !== "" && remarks.indexOf(value) < 0) remarks.push(value);
    }

    seen[sourceId] = true;
    out.push({
      id: host.dramaId(sourceId),
      source: host.source,
      sourceId: sourceId,
      title: title,
      name: title,
      cover: cover || undefined,
      categoryName: categoryName || "",
      badge: remarks.length > 0 ? remarks[0] : undefined,
    });
  }
  return out;
}

// 站点的「暂无简介」占位串要当空值处理，否则详情页会显示一行「暂无简介」
const introPlaceholderRe = /^(暂无简介|暂无介绍|暂无概要|暂无|无简介|N\/A|-+)/i;

function isIntroPlaceholder(text) {
  return introPlaceholderRe.test(clean(text));
}

// 正文没有简介块时的三条兜底（meta description / og / JSON-LD）
function metaDescription(html) {
  const source = String(html || "");
  const patterns = [
    /<meta[^>]+name="description"[^>]+content="([^"]*)"/i,
    /<meta[^>]+property="og:description"[^>]+content="([^"]*)"/i,
    /"description"\s*:\s*"([^"]{6,})"/i,
  ];
  for (const pattern of patterns) {
    const match = pattern.exec(source);
    if (!match) continue;
    const value = stripTags(htmlUnescape(match[1]));
    if (!isIntroPlaceholder(value) && value.length >= 6) return value;
  }
  return "";
}

function pickIntro(raw, html) {
  const value = clean(raw);
  if (!isIntroPlaceholder(value)) return value;
  return metaDescription(html);
}

// ========== 【解析：播放配置】 ==========
// 站点给的 config 有两种：正常 JSON，和被二次转义的 JSON（\" 和 \\\/）。
// 先按原样找花括号配平；失败再去掉多余反斜杠重试。

function balancedJson(text, start) {
  let depth = 0, inString = false, escaped = false, end = -1;
  for (let i = start; i < text.length; i++) {
    const ch = text.charAt(i);
    if (inString) {
      if (escaped) escaped = false;
      else if (ch === "\\") escaped = true;
      else if (ch === '"') inString = false;
      continue;
    }
    if (ch === '"') inString = true;
    else if (ch === "{") depth++;
    else if (ch === "}") {
      depth--;
      if (depth === 0) { end = i; break; }
    }
  }
  return end < 0 ? "" : text.substring(start, end + 1);
}

function playerConfigOf(html) {
  const marker = "var player_aaaa=";
  const position = html.indexOf(marker);
  if (position < 0) return null;

  let rest = html.substring(position + marker.length);
  const candidates = [rest, rest.replace(/\\"/g, '"').replace(/\\{2,}\//g, "/")];

  for (const candidate of candidates) {
    const start = candidate.indexOf("{");
    if (start < 0) continue;
    const payload = balancedJson(candidate, start);
    if (payload === "") continue;
    try {
      const value = JSON.parse(host.preserveIntegers(payload));
      if (value && typeof value === "object") return value;
    } catch (error) {
      /* 换下一个候选 */
    }
  }
  return null;
}

// encrypt: 0 = 明文 | 1 = URL 编码 | 2 = base64(URL 编码)
function decodePlayUrl(raw, encrypt) {
  const value = clean(raw);
  if (value === "") return "";
  if (encrypt === 0) return value.replace(/\\\//g, "/");

  if (encrypt === 2) {
    const decoded = base64ToText(value);
    return percentDecode(decoded || value);
  }
  return percentDecode(value);
}

// 纯 JS base64：解码结果只含 ASCII（%xx 形式），逐字节拼即可
const b64Table = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

function base64ToText(input) {
  const text = String(input).replace(/[^A-Za-z0-9+/]/g, "");
  let out = "", index = 0;
  while (index + 1 < text.length) {
    const a = b64Table.indexOf(text.charAt(index++));
    const b = b64Table.indexOf(text.charAt(index++));
    const c = index < text.length ? b64Table.indexOf(text.charAt(index++)) : -1;
    const d = index < text.length ? b64Table.indexOf(text.charAt(index++)) : -1;
    if (a < 0 || b < 0) break;
    const code = (a << 18) | (b << 12) | ((c < 0 ? 0 : c) << 6) | (d < 0 ? 0 : d);
    out += String.fromCharCode((code >>> 16) & 255);
    if (c >= 0) out += String.fromCharCode((code >>> 8) & 255);
    if (d >= 0) out += String.fromCharCode(code & 255);
  }
  return out;
}

// 只解 %xx，不碰 +（否则会把路径里的 + 变成空格）
function percentDecode(text) {
  let s = String(text);
  // 先处理 JS 风格的 %uXXXX（4 位十六进制），站点部分线路用这种编码，
  // 只按 %XX 解会残留 %u 导致 URL 400
  s = s.replace(/%u([0-9A-Fa-f]{4})/g, (whole, hex) =>
    String.fromCharCode(parseInt(hex, 16)));
  s = s.replace(/%([0-9A-Fa-f]{2})/g, (whole, hex) =>
    String.fromCharCode(parseInt(hex, 16)));
  return s;
}

// ========== 【解析：详情】 ==========

function detailOf(html) {
  const tree = host.parseHtml(html);

  const titleNode = first(tree, (node) => hasClass(node, "slide-info-title"));
  const title = stripTags(nodeText(titleNode));

  const image = first(tree, (node) =>
    hasAnyClass(node, ["detail-pic"]) ||
    (node.tag === "img" && attr(node, "data-src").indexOf("/upload/") >= 0));
  let cover = "";
  if (image && image.tag === "img") {
    cover = coverOf(attr(image, "data-src") || attr(image, "src"));
  } else if (image) {
    const inner = first(image, (node) => node.tag === "img");
    cover = coverOf(attr(inner, "data-src") || attr(inner, "src"));
  }

  const introNode = first(tree, (node) => attr(node, "id") === "height_limit");
  const intro = stripTags(nodeText(introNode));

  // 类型 / 演员：slide-info 里 <strong>类型 :</strong> 后面跟 <a>
  let kind = "";
  let author = "";
  for (const block of collect(tree, (node) => hasClass(node, "slide-info"))) {
    const label = clean(nodeText(first(block, (node) => node.tag === "strong")));
    const values = collect(block, (node) => node.tag === "a")
      .map((node) => stripTags(nodeText(node)))
      .filter((value) => value !== "");
    if (label.indexOf("类型") === 0 && kind === "") kind = values.join("/");
    if (label.indexOf("演员") === 0 && author === "") author = values.slice(0, 5).join("/");
  }

  // 年份 / 地区 / 语言：deployment 那一行
  const years = [];
  const deploy = first(tree, (node) => hasClass(node, "deployment"));
  if (deploy) {
    for (const span of collect(deploy, (node) => node.tag === "span")) {
      if (hasClass(span, "division")) continue;
      const value = stripTags(nodeText(span));
      if (value !== "" && value.indexOf("详情") < 0) years.push(value);
    }
  }

  const scoreNode = first(tree, (node) => hasClass(node, "fraction"));
  const score = scoreNode ? stripTags(nodeText(scoreNode)) : "";

  const remarks = [];
  for (const node of collect(tree, (node) => hasClass(node, "slide-info-remarks"))) {
    const value = stripTags(nodeText(node));
    if (value !== "" && remarks.indexOf(value) < 0) remarks.push(value);
  }

  return {
    title: title,
    cover: cover,
    intro: intro,
    kind: kind,
    author: author,
    score: score,
    year: years.length > 0 ? years[0] : "",
    area: years.length > 1 ? years[1] : "",
    remarks: remarks.length > 0 ? remarks[0] : "",
  };
}

// 资源列表：anthology-tab 的线路名 与 anthology-list-box 一一对应
function lineNamesOf(tree) {
  const names = [];
  const tab = first(tree, (node) => hasClass(node, "anthology-tab"));
  if (!tab) return names;
  for (const slide of collect(tab, (node) => hasAnyClass(node, ["swiper-slide"]))) {
    // tab 文本会把播放量并进线路名（如「蓝光-3291」），去掉数字尾巴
    let text = stripTags(nodeText(slide)).replace(/-\d+$/, "").trim();
    if (text === "") text = "线路" + (names.length + 1);
    names.push(text);
  }
  return names;
}

function chaptersOf(tree, sourceId) {
  const names = lineNamesOf(tree);
  const boxes = collect(tree, (node) => hasClass(node, "anthology-list-box"));
  const chapters = [];
  const used = {};
  // 只有多线路才在 title 前挂线路名 + 「 · 」；单线路不加前缀，否则选集面板会多一层分组
  const grouped = boxes.length > 1;

  for (let i = 0; i < boxes.length; i++) {
    const links = collect(boxes[i], (node) =>
      node.tag === "a" && /\/vodplay\/\d+-\d+-\d+\.html/.test(attr(node, "href")));
    if (links.length === 0) continue;

    let lineName = clean(names[i] || "");
    if (lineName === "") lineName = "线路" + (i + 1);
    if (used[lineName]) {
      used[lineName] = used[lineName] + 1;
      lineName = lineName + " " + used[lineName];
    } else {
      used[lineName] = 1;
    }

    for (let j = 0; j < links.length; j++) {
      const link = links[j];
      const label = stripTags(nodeText(link)) || "第 " + (j + 1) + " 集";
      chapters.push({
        id: host.chapterId(sourceId, "L" + (i + 1) + "E" + (j + 1)),
        source: host.source,
        title: grouped ? lineName + " · " + label : label,
        currentEpisode: j + 1,
        pageUrl: absolute(attr(link, "href")),
        referer: site + "/voddetail/" + sourceId + ".html",
      });
    }
  }
  return chapters;
}

// ========== 【导出】 ==========

// 该站 CDN 域名随线路漂移、且分片主机只支持 TLS1.0，无法预取清单。
// 退而求其次：从播放地址里能读到的清晰度（如 2000k_1080）标出来
function qualityFromUrl(address) {
  const m = /(?:^|[\/_])(\d{3,4})(?:k|p|\/)/i.exec(String(address || ""));
  if (m) {
    const h = Number(m[1]);
    if (h >= 240 && h <= 4320) return h;
  }
  return 0;
}

module.exports = {
  validCategory(category) {
    const value = clean(category);
    if (value === "") return true;
    if (typeIdOf[value]) return true;
    // 形如 movie-动作
    const parts = value.split("-");
    return Boolean(typeIdOf[parts[0]]);
  },

  categories(force) {
    if (!force) {
      const cached = host.cacheGet("categories");
      if (cached !== null) {
        try { return JSON.parse(cached); } catch (error) { /* 忽略 */ }
      }
    }
    const items = [];
    for (const base of baseCategories) {
      const group = groupOf[base.id] || base.name;
      items.push({ id: base.id, name: base.name, group: group });
      for (const genre of genreOf[base.id] || []) {
        items.push({ id: base.id + "-" + genre, name: genre, group: group });
      }
      for (const area of areaOf[base.id] || []) {
        items.push({ id: base.id + "-area-" + area[0], name: area[1], group: group });
      }
    }
    try { host.cacheSet("categories", JSON.stringify(items), 12 * 3600 * 1000); }
    catch (error) { host.log(siteName + "分类缓存写入失败：" + message(error)); }
    return items;
  },

  catalogPage(page, category) {
    const current = Math.max(1, Math.floor(Number(page) || 1));
    const selected = clean(category) || "movie";
    const parts = selected.split("-");
    const channel = parts[0];
    // movie-area-美国 走地区筛选，movie-喜剧 走类型筛选
    let area = "";
    let genre = "";
    if (parts[1] === "area") area = parts.slice(2).join("-");
    else genre = parts.length > 1 ? parts.slice(1).join("-") : "";

    const tid = typeIdOf[channel];
    if (!tid) throw new Error(siteName + "没有分类 " + selected);
    if (current > 1200) return { items: [], hasMore: false };

    const form = "type=" + tid +
      "&class=" + encodeURIComponent(genre) +
      "&area=" + encodeURIComponent(area) +
      "&year=&lang=&letter=&by=time&page=" + current;
    const data = fetchList(form, selected + "-" + current);

    const nameOf = baseCategories.filter((item) => item.id === channel)[0];
    const filterName = genre !== "" ? genre : area;
    const categoryName = (nameOf ? nameOf.name : "") + (filterName !== "" ? "/" + filterName : "");
    const items = listOfApi(data, categoryName);

    const totalPages = Number(data.pagecount) || 0;
    return {
      items: items,
      hasMore: items.length > 0 && (totalPages === 0 ? false : current < totalPages),
      warning: items.length === 0 ? siteName + "第 " + current + " 页没有内容" : "",
    };
  },

  search(page, query) {
    const keyword = clean(query);
    const current = Math.max(1, Math.floor(Number(page) || 1));
    if (keyword === "" || current > searchPageLimit) return { items: [], hasMore: false };

    const key = encodeURIComponent(keyword);
    const path = "/vodsearch/" + key + "----------" + current + "---.html";
    const html = fetchHtml(path);
    const items = listOfHtml(html, "");

    const match = /当前\s*\d+\s*\/\s*(\d+)\s*页/.exec(html);
    const totalPages = match ? Number(match[1]) : 0;
    let more;
    if (totalPages > 0) {
      more = current < totalPages;
    } else {
      // 没有总数提示时，按「本页条数达到整页」保守判断
      more = items.length > 0 && items.length >= 10 && hasNextLink(html, current);
    }
    return { items: items, hasMore: more };
  },

  detail(sourceId) {
    const id = clean(sourceId);
    if (id === "") throw new Error(siteName + "影片 ID 为空");

    const html = fetchHtml("/voddetail/" + id + ".html");
    const tree = host.parseHtml(html);
    const meta = detailOf(html);

    const chapters = chaptersOf(tree, id);
    if (chapters.length === 0) throw new Error(siteName + "该片暂时没有可播放的分集");

    const tags = [];
    if (meta.kind !== "") {
      for (const value of meta.kind.split("/")) {
        if (value !== "" && tags.indexOf(value) < 0) tags.push(value);
      }
    }

    const drama = {
      id: host.dramaId(id),
      source: host.source,
      sourceId: id,
      title: meta.title || id,
      name: meta.title || id,
      intro: truncate(pickIntro(meta.intro, html), 600) || undefined,
      cover: meta.cover || undefined,
      categoryName: meta.kind || "",
      score: meta.score || undefined,
      onlineDate: meta.year || undefined,
      badge: meta.remarks || undefined,
      tags: tags.length > 0 ? tags : undefined,
      totalEpisode: chapters.length,
    };
    return { drama: drama, chapters: chapters };
  },


  resolveMedia(task) {
    const chapter = (task && task.chapter) || {};
    const playUrl = clean(chapter.pageUrl);
    if (playUrl === "" || playUrl.indexOf("/vodplay/") < 0) {
      throw new Error(siteName + "播放信息无效，请刷新详情后重试");
    }

    const html = fetchHtml(playUrl);
    const config = playerConfigOf(html);
    if (!config) throw new Error(siteName + "播放页没有取到播放配置，可能已改版");

    const encrypt = Number(config.encrypt) || 0;
    const address = decodePlayUrl(config.url, encrypt);
    if (address === "") throw new Error(siteName + "该集暂无可播放地址");
    if (!/^https?:\/\//i.test(address)) {
      throw new Error(siteName + "播放地址无法识别，换一条线路试试");
    }
    // 媒体域名随线路变化（fengbao13/14、dytt-tvs、wsyzy 等），无法全部写进 hosts，
    // 所以这里只做格式校验，不预取清单，交给播放器自己拉
    if (!/\.(m3u8|mp4)(\?|$)/i.test(address)) {
      throw new Error(siteName + "该线路给的不是可播放地址，换一条线路试试");
    }
    const quality = qualityFromUrl(address);
    return { url: address, referer: site + "/", quality: quality };
  },
};

// 搜索页分页链接只在有下一页时出现
function hasNextLink(html, current) {
  return html.indexOf("----------" + (current + 1) + "---") >= 0;
}
