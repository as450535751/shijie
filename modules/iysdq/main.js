// 影视大全 站源模块
// 站群模板：shoutu（maccms10 改造版），列表/详情/播放/搜索全走站内 SEO 路由 + 筛选查询串
"use strict";

const siteName = "影视大全";

const desktopUA =
  "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
  "(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36";

// ===================== 站点常量（站群差异只在这几行）=====================
// iysdq1.com 已 DNS 摘除（解析到 0.0.0.0），iysdq2.com 为发布页 go.html 指向的现役域名
const SEED_BASE = "https://www.iysdq2.com";
const MIRROR_BASES = ["https://www.iysdq2.com"];
// 发布页（go.html，里面 location.replace 到真实域名）
const PUBLISH_PAGES = ["https://www.ysdqcn.com/go.html"];
const LIST_BASE = "/vodshow/";          // + 频道ID + PAGE_TAIL
const PAGE_TAIL = "-----------.html";   // 站内分页页脚同形
const DETAIL_BASE = "/voddetail/";
const DETAIL_TAIL = ".html";
const PLAY_BASE = "/vodplay/";
const PLAY_TAIL = ".html";
const SEARCH_BASE = "/vodsearch/";
const SEARCH_TAIL = "-------------.html";
const CARD_RE = /\/voddetail\/(\d+)\.html/;
const EPISODE_RE = /\/vodplay\/(\d+)-(\d+)-(\d+)\.html/;
// =====================================================================

// ===================== 分类：站内筛选栏全量 =====================
// 频道来自站点头部导航（/vodtype/1..5.html），类型/地区/年份来自
// /vodshow/{频道}---{类型}--------.html 页内“筛选”栏，均为站点真实枚举值。
const CHANNELS = [
  ["1", "电影"],
  ["2", "电视剧"],
  ["3", "综艺"],
  ["4", "动漫"],
  ["5", "短剧"]
];

const CLASSES = {
  "1": "动作片 喜剧片 科幻片 恐怖片 爱情片 剧情片 战争片 记录片 动画片 惊悚 犯罪 悬疑 冒险 奇幻 家庭 " +
       "历史 传记 古装 音乐 同性 运动 武侠 短片 歌舞 西部 儿童 灾难 戏曲 真人秀 青春",
  "2": "国产剧 欧美剧 香港剧 韩国剧 台湾剧 日本剧 海外剧 泰国剧 剧情 爱情 喜剧 悬疑 犯罪 古装 动作 奇幻 " +
       "惊悚 家庭 历史 科幻 战争 同性 武侠 冒险 恐怖 纪录 传记 短片 运动 音乐 儿童 歌舞 西部 灾难",
  "3": "大陆综艺 港台综艺 日韩综艺 欧美综艺 真人秀 纪录片 脱口秀 音乐 歌舞 相声 喜剧 爱情 历史 运动 " +
       "冒险 剧情 访谈 旅游 悬疑 家庭 短片 同性 动作 儿童 惊悚 美食",
  "4": "国产动漫 日韩动漫 欧美动漫 港台动漫 海外动漫 动画 喜剧 剧情 奇幻 冒险 动作 科幻 爱情 儿童 家庭 " +
       "短片 悬疑 运动 古装 武侠 音乐 犯罪 惊悚 战争 恐怖 历史 搞笑 歌舞 热血",
  "5": "女频恋爱 反转爽剧 古装仙侠 年代穿越 脑洞悬疑 现代都市"
};

// 地区/年份筛选只在电影、剧集两个频道做成分类：站点这两个频道的筛选栏最全
const AREAS = {
  "1": "大陆 香港 台湾 美国 日本 韩国 英国 法国",
  "2": "大陆 香港 台湾 美国 日本 韩国 英国 泰国"
};

const YEARS = ["2026", "2025", "2024", "2023", "2022", "2021", "2020", "2019"];

// ===================== 公共工具 =====================
function message(error) {
  return error && error.message ? String(error.message) : String(error || "");
}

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
  try {
    const parsed = JSON.parse(raw);
    return parsed && typeof parsed === "object" ? parsed : {};
  } catch (error) { return {}; }
}

function writeState(name, value) {
  try { host.saveState(name, JSON.stringify(value)); } catch (error) {
    host.log(siteName + "状态写入失败：" + message(error));
  }
}

function originOf(base) {
  const matched = /^(https?:\/\/[^/]+)/i.exec(String(base || ""));
  return matched ? matched[1] : String(base || "").replace(/\/+$/, "");
}

function absolute(base, address) {
  const value = String(address === null || address === undefined ? "" : address).trim();
  if (value === "") return "";
  if (value.indexOf("//") === 0) return "https:" + value;
  if (/^https?:\/\//i.test(value)) return value;
  if (value.charAt(0) === "/") return originOf(base) + value;
  return String(base || "").replace(/[?#].*$/, "").replace(/\/[^/]*$/, "/") + value;
}

function attr(node, name) {
  return (node && node.attrs && node.attrs[String(name).toLowerCase()]) || "";
}

function classTokens(node) {
  const value = attr(node, "class");
  return value === "" ? [] : value.split(/\s+/);
}

function hasClass(node, name) {
  return classTokens(node).indexOf(name) >= 0;
}

function classHas(node, fragment) {
  for (const token of classTokens(node)) {
    if (token.indexOf(fragment) >= 0) return true;
  }
  return false;
}

function nodeText(node) {
  if (!node) return "";
  if (!node.tag) return node.text || "";
  let text = "";
  for (const child of node.children || []) text += nodeText(child);
  return text;
}

function collect(node, predicate, out) {
  const result = out || [];
  if (node && node.tag && predicate(node)) result.push(node);
  for (const child of (node && node.children) || []) collect(child, predicate, result);
  return result;
}

function first(node, predicate) {
  return collect(node, predicate)[0] || null;
}

function fetchText(url, referer, timeoutMs) {
  const request = {
    url: url,
    headers: {
      "User-Agent": desktopUA,
      Accept: "text/html,application/xhtml+xml,*/*;q=0.8",
      "Accept-Language": "zh-CN,zh;q=0.9",
      Referer: referer || url
    },
    timeoutMs: timeoutMs || 18000,
    limit: 8 * 1024 * 1024,
    followRedirects: true,
    anyStatus: true
  };
  let response = null;
  try { response = host.fetch(request); } catch (error) {
    try { response = host.fetch(request); } catch (again) { return ""; }
  }
  const status = response && response.status ? Number(response.status) : 0;
  const body = String((response && response.body) || "");
  if (status === 200 || status === 500) return body;
  return "";
}

// ===================== 站点地址 =====================
function candidateLines() {
  const lines = [];
  const seen = {};
  const push = function (url) {
    const matched = /^(https?:\/\/[^/]+)/i.exec(String(url || ""));
    if (!matched) return;
    const actual = matched[1];
    if (seen[actual]) return;
    seen[actual] = true;
    lines.push(actual);
  };
  const granted = clean(host.preferredSite());
  push(granted);
  const stored = readState("site");
  if (stored.line) push(stored.line);
  push(SEED_BASE);
  for (const mirror of MIRROR_BASES) push(mirror);
  return lines;
}

function currentLine() {
  const granted = clean(host.preferredSite());
  if (granted !== "") return granted;
  const stored = readState("site");
  if (stored.line) return String(stored.line);
  return SEED_BASE;
}

function setLine(url) {
  const actual = originOf(url);
  host.exclusive(function () {
    const state = readState("site");
    state.line = actual;
    state.lineAt = Date.now();
    writeState("site", state);
  });
}

function probeLine(line) {
  const started = Date.now();
  try {
    const response = host.fetch({
      url: line + "/",
      headers: { "User-Agent": desktopUA, Accept: "*/*" },
      timeoutMs: 5000,
      limit: 64 * 1024,
      followRedirects: true,
      anyStatus: true,
      direct: true
    });
    if (response.status === 200 || response.status === 301 || response.status === 302) {
      return Date.now() - started;
    }
    return -1;
  } catch (error) { return -1; }
}

// ===================== 分类表 =====================
function pad2(value) {
  return value < 10 ? "0" + value : String(value);
}

function buildCategories() {
  const items = [];
  for (const channel of CHANNELS) {
    const id = channel[0];
    const name = channel[1];
    // 保留旧分类 id（1..5），老用户的已选分类与记录继续有效
    items.push({ id: id, name: name, group: name });
    const classes = String(CLASSES[id] || "").split(/\s+/);
    for (let index = 0; index < classes.length; index++) {
      if (classes[index] === "") continue;
      items.push({
        id: "c" + id + "-cl" + pad2(index + 1),
        name: classes[index],
        group: name,
        parent: id,
      });
    }
    const areas = String(AREAS[id] || "").split(/\s+/);
    for (let index = 0; index < areas.length; index++) {
      if (areas[index] === "") continue;
      items.push({
        id: "c" + id + "-ar" + pad2(index + 1),
        name: areas[index],
        group: name + "地区",
        parent: id,
      });
    }
    if (AREAS[id]) {
      for (let index = 0; index < YEARS.length; index++) {
        items.push({
          id: "c" + id + "-yr" + YEARS[index],
          name: YEARS[index],
          group: name + "年代",
          parent: id,
        });
      }
    }
  }
  return items;
}

const CATEGORIES = buildCategories();

function categoryOf(id) {
  const value = String(id === null || id === undefined ? "" : id).trim();
  for (const item of CATEGORIES) if (item.id === value) return item;
  return null;
}

// 分类 id -> 站点筛选参数
function filterOf(id) {
  const value = String(id === null || id === undefined ? "" : id).trim();
  const key = value === "" ? "1" : value;
  for (const channel of CHANNELS) {
    if (channel[0] === key) return { channel: key, name: channel[1], query: "" };
  }
  const matched = /^c(\d)-(cl|ar|yr)(\d{2,4})$/.exec(key);
  if (!matched) return { channel: "1", name: "电影", query: "" };
  const channel = matched[1];
  const kind = matched[2];
  const token = matched[3];
  let found = "";
  if (kind === "cl") {
    const list = String(CLASSES[channel] || "").split(/\s+/);
    found = list[Number(token) - 1] || "";
    if (found) return { channel: channel, name: found, query: "class=" + encodeURIComponent(found) };
  } else if (kind === "ar") {
    const list = String(AREAS[channel] || "").split(/\s+/);
    found = list[Number(token) - 1] || "";
    if (found) return { channel: channel, name: found, query: "area=" + encodeURIComponent(found) };
  } else {
    found = token;
    return { channel: channel, name: found, query: "year=" + encodeURIComponent(found) };
  }
  return { channel: channel, name: "全部", query: "" };
}

function pageUrl(filter, page) {
  const origin = originOf(currentLine());
  const head = origin + LIST_BASE + filter.channel + PAGE_TAIL;
  const tail = "page=" + page;
  return filter.query === "" ? head + "?" + tail : head + "?" + filter.query + "&" + tail;
}

// ===================== 列表页解析 =====================
function scoreDigits(text) {
  const matched = /(\d+(?:\.\d+)?)/.exec(String(text || ""));
  if (!matched) return "";
  const value = Number(matched[1]);
  if (!(value > 0 && value <= 10)) return "";
  return matched[1];
}

function parseCards(html) {
  const tree = host.parseHtml(html);
  const wrap = first(tree, function (node) { return hasClass(node, "public-r"); }) || tree;
  const cards = collect(wrap, function (node) { return hasClass(node, "public-list-box"); });
  const items = [];
  const seen = {};
  for (const card of cards) {
    const link = first(card, function (node) {
      return node.tag === "a" && hasClass(node, "public-list-exp");
    }) || first(card, function (node) { return node.tag === "a"; });
    if (!link) continue;
    const href = attr(link, "href");
    const matched = CARD_RE.exec(href);
    if (!matched) continue;
    const nativeId = matched[1];
    if (seen[nativeId]) continue;
    seen[nativeId] = true;

    const image = first(card, function (node) { return node.tag === "img"; });
    const titleNode = first(card, function (node) { return hasClass(node, "time-title"); });
    let title = clean(attr(link, "title")) || clean(attr(titleNode, "title")) || clean(nodeText(titleNode));
    if (title === "") title = clean(attr(image, "alt")).replace(/封面图$/, "");
    if (title === "") continue;

    const item = {
      nativeId: nativeId,
      title: title,
      cover: absolute(currentLine(), attr(image, "data-src") || attr(image, "src"))
    };
    if (item.cover.indexOf("img-bj-k") >= 0) item.cover = "";

    const badgeNode = first(card, function (node) { return hasClass(node, "public-list-prb"); });
    if (badgeNode) item.badge = clean(nodeText(badgeNode));
    const channelNode = first(card, function (node) { return hasClass(node, "public-prt"); });
    if (channelNode) item.channelName = clean(nodeText(channelNode));

    // 评分：该模板列表卡片不带评分，此处按“有就解析”兼容其它变体卡片
    for (const node of collect(card, function (n) { return classHas(n, "score"); })) {
      const digits = scoreDigits(clean(nodeText(node)));
      if (digits !== "") { item.score = digits; break; }
    }
    for (const node of collect(card, function (n) {
      return classHas(n, "desc") || classHas(n, "intro");
    })) {
      const text = truncate(clean(nodeText(node)), 200);
      if (text.length >= 12) { item.intro = text; break; }
    }
    items.push(item);
  }
  return items;
}

function pageInfoOf(html) {
  const matched = /class="rg10">\s*(\d+)\s*&nbsp;\/\s*&nbsp;\s*(\d+)\s*页/.exec(String(html || ""));
  if (!matched) return null;
  return { current: Number(matched[1]), pages: Number(matched[2]) };
}

// 单页分类不渲染 “1 / N 页” 指示器，只剩脚本里的总条数
function totalOf(html) {
  const matched = /hl-total'\)\.html\('(\d+)'\)/.exec(String(html || ""));
  return matched ? Number(matched[1]) : 0;
}

function signatureOf(items) {
  const ids = [];
  for (const item of items) ids.push(item.nativeId);
  return ids.join("|").slice(0, 2000);
}

function rowOf(item, filter) {
  const row = {
    id: host.dramaId(item.nativeId),
    source: host.source,
    sourceId: item.nativeId,
    title: item.title,
    cover: item.cover || "",
    categoryName: filter.name,
    category: filter.name
  };
  if (item.badge) row.badge = item.badge;
  if (item.score) row.score = item.score;
  if (item.intro) row.intro = item.intro;
  return row;
}

// ===================== 四个必选函数 =====================
function categories() {
  return CATEGORIES;
}

function validCategory(category) {
  const value = String(category === null || category === undefined ? "" : category).trim();
  if (value === "") return true;
  return categoryOf(value) !== null;
}

function catalogPage(page, category) {
  const current = Math.max(1, Math.floor(Number(page) || 1));
  const filter = filterOf(category);
  const url = pageUrl(filter, current);
  const html = fetchText(url, originOf(currentLine()) + "/", 20000);
  if (html === "") throw new Error(siteName + "列表加载失败，换一条线路试试");

  const parsed = parseCards(html);
  if (parsed.length === 0) {
    return { items: [], hasMore: false };
  }

  const items = [];
  for (const item of parsed) items.push(rowOf(item, filter));

  let hasMore = false;
  const info = pageInfoOf(html);
  if (info) {
    hasMore = info.current < info.pages;
  } else {
    // 没有页码指示器：拿脚本里的总条数兜底，单页分类直接收尾
    const total = totalOf(html);
    hasMore = total > 0 ? current * items.length < total : items.length >= 20;
  }
  // 页码失效兜底：第 2 页与上一页内容一致时收尾，避免无限滚动
  const stateKey = "page-" + (filter.channel + "-" + filter.query.replace(/[=&]/g, "_"));
  const previous = readState(stateKey);
  const signature = signatureOf(parsed);
  if (current > 1 && previous.signature && previous.signature === signature && previous.page === current - 1) {
    hasMore = false;
  }
  writeState(stateKey, { page: current, signature: signature });
  return { items: items, hasMore: hasMore };
}

// ===================== 详情页解析 =====================
// 同一套模板有两个详情页版式，站群里两种都在用，解析按顺序兼容：
//   版式 A：this-desc-title / this-desc-info / this-pic-bj
//   版式 B：h3.slide-info-title / slide-info-remarks / detail-pic / .fraction
function coverOf(tree) {
  const hero = first(tree, function (node) { return hasClass(node, "this-pic-bj"); });
  if (hero) {
    const style = attr(hero, "style");
    const matched = /background-image:\s*url\(\s*['"]?([^'")]+)/i.exec(style);
    if (matched) return absolute(currentLine(), matched[1]);
    const image = first(hero, function (node) { return node.tag === "img"; });
    if (image) return absolute(currentLine(), attr(image, "data-src") || attr(image, "src"));
  }
  const poster = first(tree, function (node) { return hasClass(node, "detail-pic"); });
  if (poster) {
    const image = first(poster, function (node) { return node.tag === "img"; });
    if (image) return absolute(currentLine(), attr(image, "data-src") || attr(image, "src"));
  }
  const fallback = first(tree, function (node) {
    return node.tag === "img" && hasClass(node, "gen-movie-img");
  });
  return fallback ? absolute(currentLine(), attr(fallback, "data-src") || attr(fallback, "src")) : "";
}

function titleOf(tree, html, fallback) {
  const head = first(tree, function (node) { return hasClass(node, "this-desc-title"); });
  if (head) {
    const text = clean(nodeText(head));
    if (text !== "") return text;
  }
  const slide = first(tree, function (node) {
    return node.tag === "h3" && hasClass(node, "slide-info-title");
  });
  if (slide) {
    const text = clean(nodeText(slide));
    if (text !== "") return text;
  }
  const named = first(tree, function (node) {
    return hasClass(node, "play-score") && attr(node, "data-name") !== "";
  });
  if (named) {
    const text = clean(attr(named, "data-name"));
    if (text !== "") return text;
  }
  const matched = /<title>[^<]*《([^》]+)》/.exec(String(html || ""));
  if (matched) return clean(matched[1]);
  return fallback;
}

function scoreOf(tree, html) {
  const badge = first(tree, function (node) { return hasClass(node, "this-desc-score"); });
  if (badge) {
    const text = scoreDigits(clean(nodeText(badge)));
    if (text !== "") return text;
  }
  const fraction = first(tree, function (node) { return hasClass(node, "fraction"); });
  if (fraction) {
    const text = scoreDigits(clean(nodeText(fraction)));
    if (text !== "") return text;
  }
  const matched = /class="fraction">\s*([0-9.]+)/.exec(String(html || ""));
  return matched ? scoreDigits(matched[1]) : "";
}

function infoOf(tree) {
  const out = {};
  const box = first(tree, function (node) { return hasClass(node, "this-desc-info"); });
  if (box) {
    const texts = [];
    for (const span of collect(box, function (node) { return node.tag === "span"; })) {
      texts.push(clean(nodeText(span)));
    }
    if (texts[1] && /^\d{4}$/.test(texts[1])) out.year = Number(texts[1]);
    if (texts[2]) out.area = texts[2];
    if (texts[3]) out.badge = texts[3];
    return out;
  }
  // 版式 B：状态 / 年份 / 地区 / 类型 混排在 slide-info-remarks 里，
  // 且不同站点顺序不同（46/47 版互换了前两项），所以按链接形态判类型：
  // 地区链接固定走 /vodsearch/…/未知/{地区}.html，类型链接走 /vodshow/…
  for (const node of collect(tree, function (n) { return hasClass(n, "slide-info-remarks"); })) {
    const text = clean(nodeText(node));
    if (text === "") continue;
    if (/^\d{4}$/.test(text)) {
      if (!out.year) out.year = Number(text);
      continue;
    }
    const link = first(node, function (n) { return n.tag === "a"; });
    const href = link ? attr(link, "href") : "";
    if (href.indexOf("/未知/") >= 0) {
      if (!out.area) out.area = text;
      continue;
    }
    if (href.indexOf("/vodshow/") >= 0 || href.indexOf("/vs/") >= 0) continue;
    if (!out.badge) out.badge = text;
  }
  if (!out.badge) {
    for (const block of collect(tree, function (n) { return hasClass(n, "slide-info"); })) {
      const text = clean(nodeText(block));
      if (text.indexOf("备注") !== 0) continue;
      const value = text.replace(/^备注\s*[:：]\s*/, "");
      if (value !== "") out.badge = value;
      break;
    }
  }
  return out;
}

function tagsOf(tree) {
  const tags = [];
  const push = function (text) {
    const value = clean(text);
    if (value !== "" && tags.indexOf(value) < 0) tags.push(value);
  };
  const tagBox = first(tree, function (node) { return hasClass(node, "this-desc-tags"); });
  if (tagBox) {
    for (const span of collect(tagBox, function (node) { return node.tag === "span"; })) push(nodeText(span));
  }
  const inline = first(tree, function (node) { return hasClass(node, "hl-ma0"); });
  if (inline) {
    for (const part of clean(nodeText(inline)).split(/\s+/)) push(part);
  }
  if (tags.length > 0) return tags;
  for (const block of collect(tree, function (node) { return hasClass(node, "slide-info"); })) {
    if (clean(nodeText(block)).indexOf("类型") !== 0) continue;
    for (const link of collect(block, function (node) { return node.tag === "a"; })) push(nodeText(link));
  }
  return tags;
}

function introOf(tree, html) {
  const block = first(tree, function (node) { return node.tag === "li" && hasClass(node, "top26"); });
  let intro = "";
  if (block) intro = clean(nodeText(block)).replace(/^简介[:：]\s*/, "");
  if (intro.length < 8) {
    const matched = /<meta[^>]+name="description"[^>]+content="([^"]*)"/i.exec(String(html || ""));
    if (matched) intro = clean(matched[1]);
  }
  return truncate(intro, 600);
}

function lineNamesOf(tree) {
  const names = [];
  const tabBox = first(tree, function (node) { return hasClass(node, "anthology-tab"); });
  if (!tabBox) return names;
  for (const node of collect(tabBox, function (n) { return n.tag === "a"; })) {
    // 线路名后面紧跟集数（“A线16”），去掉尾部数字只留名字
    const text = clean(nodeText(node)).replace(/[0-9]+$/, "");
    if (text !== "") names.push(text);
  }
  return names;
}

function chaptersOf(tree, origin) {
  const names = lineNamesOf(tree);
  const boxes = collect(tree, function (node) { return hasClass(node, "anthology-list-box"); });
  const multi = boxes.length > 1;
  const chapters = [];
  for (let boxIndex = 0; boxIndex < boxes.length; boxIndex++) {
    const links = collect(boxes[boxIndex], function (node) {
      return node.tag === "a" && EPISODE_RE.test(attr(node, "href"));
    });
    if (links.length === 0) continue;
    const lineName = names[boxIndex] || names[0] || ("线路" + (boxIndex + 1));
    for (const link of links) {
      const href = attr(link, "href");
      const matched = EPISODE_RE.exec(href);
      const label = clean(nodeText(link)) || ("第" + (chapters.length + 1) + "集");
      chapters.push({
        key: matched[2] + "-" + matched[3],
        title: multi ? lineName + " \u00b7 " + label : label,
        episode: Number(matched[3]) || 1,
        videoUrl: absolute(origin, href)
      });
    }
  }
  return chapters;
}

function detail(sourceId) {
  const nativeId = String(sourceId === null || sourceId === undefined ? "" : sourceId).trim();
  if (nativeId === "") throw new Error(siteName + "剧集标识无效，请刷新后重试");

  const base = currentLine();
  const origin = originOf(base);
  const url = origin + DETAIL_BASE + nativeId + DETAIL_TAIL;
  const html = fetchText(url, origin + "/", 20000);
  if (html === "") throw new Error(siteName + "详情加载失败，换一条线路试试");

  const tree = host.parseHtml(html);
  const title = titleOf(tree, html, nativeId);

  const drama = {
    id: host.dramaId(nativeId),
    source: host.source,
    sourceId: nativeId,
    title: title
  };

  const cover = coverOf(tree);
  if (cover !== "") drama.cover = cover;

  const intro = introOf(tree, html);
  if (intro !== "") drama.intro = intro;

  const score = scoreOf(tree, html);
  if (score !== "") drama.score = score;

  const info = infoOf(tree);
  if (info.year) drama.year = info.year;
  if (info.area) drama.area = info.area;
  if (info.badge) drama.badge = info.badge;

  const tags = tagsOf(tree);
  if (tags.length > 0) drama.tags = tags;

  const chapters = chaptersOf(tree, origin);
  if (chapters.length === 0) throw new Error(siteName + "该剧暂时没有可播放的分集");

  const rows = [];
  for (const chapter of chapters) {
    rows.push({
      id: host.chapterId(nativeId, chapter.key),
      source: host.source,
      sourceId: nativeId,
      title: chapter.title,
      currentEpisode: chapter.episode,
      videoUrl: chapter.videoUrl,
      referer: origin + "/"
    });
  }
  drama.totalEpisode = rows.length;
  return { drama: drama, chapters: rows };
}

// ===================== 播放 =====================
function directoryOf(address) {
  const text = String(address || "").split("?")[0];
  const cut = text.lastIndexOf("/");
  return cut < 0 ? "" : text.slice(0, cut + 1);
}

function absolutizePlaylist(playlist, base) {
  const out = [];
  for (const raw of String(playlist || "").split(/\r?\n/)) {
    const line = raw.trim();
    if (line === "") continue;
    if (line.charAt(0) === "#") {
      out.push(line.replace(/URI="([^"]+)"/g, function (whole, uri) {
        return 'URI="' + absolute(base, uri) + '"';
      }));
      continue;
    }
    out.push(absolute(base, line));
  }
  return out.join("\n");
}

const MAIN_RATIO = 0.5;

// 去广告：按目录累计时长分组，取主目录，其余目录整组丢弃
function stripAdSegments(playlist) {
  const text = String(playlist || "");
  if (text.indexOf("#EXTM3U") < 0) return text;
  const lines = text.split(/\r?\n/);
  const header = [];
  const blocks = [];
  let current = null;
  for (const raw of lines) {
    const line = raw.trim();
    if (line === "") continue;
    if (line.indexOf("#EXTM3U") === 0 || line.indexOf("#EXT-X-VERSION") === 0 ||
        line.indexOf("#EXT-X-TARGETDURATION") === 0 ||
        line.indexOf("#EXT-X-MEDIA-SEQUENCE") === 0 ||
        line.indexOf("#EXT-X-PLAYLIST-TYPE") === 0) {
      if (blocks.length === 0) header.push(line);
      continue;
    }
    if (line.indexOf("#EXT-X-DISCONTINUITY") === 0) {
      if (current && current.segments.length > 0) blocks.push(current);
      current = null;
      continue;
    }
    if (line.indexOf("#EXTINF") === 0) {
      if (current === null) current = { segments: [], lines: [], duration: 0 };
      const matched = /#EXTINF:([\d.]+)/.exec(line);
      current.duration += matched ? Number(matched[1]) : 0;
      current.lines.push(line);
      continue;
    }
    if (line.charAt(0) === "#") {
      if (current !== null) current.lines.push(line);
      continue;
    }
    if (current === null) current = { segments: [], lines: [], duration: 0 };
    current.lines.push(line);
    current.segments.push(line);
  }
  if (current && current.segments.length > 0) blocks.push(current);
  if (blocks.length <= 1) return text;

  const weights = {};
  let total = 0;
  for (const block of blocks) {
    const share = block.duration > 0 ? block.duration : block.segments.length;
    for (const segment of block.segments) {
      const dir = directoryOf(segment);
      weights[dir] = (weights[dir] || 0) + share / block.segments.length;
      total += share / block.segments.length;
    }
  }
  if (total <= 0) return text;
  let mainDir = "";
  let mainWeight = 0;
  for (const dir of Object.keys(weights)) {
    if (weights[dir] > mainWeight) { mainWeight = weights[dir]; mainDir = dir; }
  }
  if (mainDir === "" || mainWeight / total < MAIN_RATIO) return text;

  let cut = false;
  const kept = [];
  for (const block of blocks) {
    let hasMain = false;
    for (const segment of block.segments) if (directoryOf(segment) === mainDir) hasMain = true;
    if (!hasMain) { cut = true; continue; }
    const lines2 = [];
    for (const line of block.lines) {
      if (line.indexOf("#EXT-X-ENDLIST") === 0) continue;
      if (line.charAt(0) !== "#" && directoryOf(line) !== mainDir) { cut = true; continue; }
      lines2.push(line);
    }
    if (lines2.length > 0) kept.push(lines2.join("\n"));
  }
  if (!cut || kept.length === 0) return text;
  return header.concat(kept.join("\n#EXT-X-DISCONTINUITY\n"), ["#EXT-X-ENDLIST"]).join("\n");
}

// 只按标准档位命名，其它高度照实写（1424x804 这类宽银幕不硬套 720P）
function labelOf(quality) {
  const value = Number(quality) || 0;
  if (value >= 2160) return "4K";
  if (value === 1080) return "1080P";
  if (value === 720) return "720P";
  if (value === 480) return "480P";
  if (value === 360) return "360P";
  if (value > 0) return value + "P";
  return "";
}

function qualityFromAddress(address) {
  const matched = /(?:^|[\/_])(\d{3,4})(?:k|p|\/)/i.exec(String(address || ""));
  if (matched) {
    const height = Number(matched[1]);
    if (height >= 240 && height <= 4320) return height;
  }
  return 0;
}

function parseTracks(playlist, base) {
  const tracks = [];
  let pending = "";
  for (const raw of String(playlist || "").split(/\r?\n/)) {
    const line = raw.trim();
    if (line === "") continue;
    if (line.indexOf("#EXT-X-STREAM-INF") === 0) { pending = line; continue; }
    if (line.charAt(0) === "#") continue;
    if (pending === "") continue;
    const matched = /RESOLUTION=(\d+)x(\d+)/i.exec(pending);
    const bandwidth = /BANDWIDTH=(\d+)/i.exec(pending);
    let quality = matched ? Number(matched[2]) : 0;
    if (quality === 0 && bandwidth) quality = 0;
    tracks.push({ url: absolute(base, line), quality: quality });
    pending = "";
  }
  tracks.sort(function (left, right) { return right.quality - left.quality; });
  return tracks;
}

function mediaOf(address, referer) {
  const fallback = { url: address, referer: referer, quality: qualityFromAddress(address) };
  let master = null;
  try { master = host.fetchPlaylist({ url: address, referer: referer }); } catch (error) {
    host.log(siteName + "清单抓取跳过：" + message(error));
    return fallback;
  }
  if (!master || String(master.playlist || "").indexOf("#EXTM3U") < 0) return fallback;
  const text = String(master.playlist);
  const base = String(master.url || address);

  const tracks = parseTracks(text, base);
  if (tracks.length === 0) {
    // 普通清单：一条就够，不带 variants
    const cleaned = stripAdSegments(absolutizePlaylist(text, base));
    if (cleaned !== text && cleaned.indexOf("#EXTM3U") === 0) {
      return { url: base, referer: referer, quality: 0, playlist: cleaned };
    }
    return fallback;
  }

  const top = tracks[0];
  const media = { url: top.url, referer: referer, quality: top.quality };
  const label = labelOf(top.quality);
  if (label !== "") media.qualityLabel = label;

  // 同码率的备选线路并排（换源由应用自动完成）
  if (tracks.length > 1) {
    const variants = [];
    for (const track of tracks) {
      const variant = { url: track.url, quality: track.quality, referer: referer };
      const variantLabel = labelOf(track.quality);
      if (variantLabel !== "") variant.qualityLabel = variantLabel;
      variants.push(variant);
    }
    media.variants = variants;
  }

  try {
    const nested = host.fetchPlaylist({ url: top.url, referer: referer });
    const nestedText = String((nested && nested.playlist) || "");
    const nestedBase = String((nested && nested.url) || top.url);
    if (nestedText.indexOf("#EXTM3U") === 0) {
      const cleaned = stripAdSegments(absolutizePlaylist(nestedText, nestedBase));
      if (cleaned !== "" && cleaned.indexOf("#EXTM3U") === 0) media.playlist = cleaned;
      if (nested.durationMs > 0) media.durationMs = nested.durationMs;
    }
  } catch (error) {
    host.log(siteName + "子清单抓取跳过：" + message(error));
  }
  return media;
}

// 播放页 player_aaaa，encrypt=0 才是明文
function playerConfigOf(html) {
  const text = String(html || "");
  const index = text.indexOf("player_aaaa");
  if (index < 0) return null;
  const start = text.indexOf("{", index);
  if (start < 0) return null;
  let depth = 0;
  let inString = false;
  let escaped = false;
  let end = -1;
  for (let index2 = start; index2 < text.length; index2++) {
    const ch = text.charAt(index2);
    if (inString) {
      if (escaped) escaped = false;
      else if (ch === "\\") escaped = true;
      else if (ch === '"') inString = false;
      continue;
    }
    if (ch === '"') { inString = true; continue; }
    if (ch === "{") depth++;
    else if (ch === "}") { depth--; if (depth === 0) { end = index2; break; } }
  }
  if (end < 0) return null;
  try { return JSON.parse(text.slice(start, end + 1)); } catch (error) { return null; }
}

function resolveMedia(task) {
  const chapter = (task && task.chapter) || {};
  const pageUrl = String(chapter.videoUrl || "").trim();
  if (pageUrl === "") throw new Error(siteName + "该集暂无可播放地址，换一集试试");

  const base = currentLine();
  const referer = originOf(base) + "/";
  const html = fetchText(pageUrl, referer, 20000);
  if (html === "") throw new Error(siteName + "播放页加载失败，换一条线路试试");

  const config = playerConfigOf(html);
  if (!config) throw new Error(siteName + "该集没有解析到播放数据，换一条线路试试");
  if (Number(config.encrypt) !== 0) throw new Error(siteName + "该线路加密方式不支持，换一条线路试试");

  let address = String(config.url || "").replace(/\\\//g, "/").trim();
  if (address === "") throw new Error(siteName + "该集没有播放地址，换一条线路试试");
  if (!/^https?:\/\//i.test(address)) address = absolute(referer, address);

  return mediaOf(address, referer);
}

// ===================== 搜索 =====================
function search(page, query) {
  const keyword = String(query === null || query === undefined ? "" : query).trim();
  if (keyword === "") return { items: [], hasMore: false };
  const current = Math.max(1, Math.floor(Number(page) || 1));
  const origin = originOf(currentLine());
  const url = origin + SEARCH_BASE + encodeURIComponent(keyword) + SEARCH_TAIL + "?page=" + current;
  const html = fetchText(url, origin + "/", 20000);
  if (html === "") return { items: [], hasMore: false };

  const parsed = parseCards(html);
  const filter = { channel: "", name: "搜索：" + keyword, query: "wd=" + keyword };
  const items = [];
  for (const item of parsed) items.push(rowOf(item, filter));

  let hasMore = false;
  const info = pageInfoOf(html);
  if (info) hasMore = info.current < info.pages && items.length > 0;
  return { items: items, hasMore: hasMore };
}

// ===================== 定制功能：线路 =====================
function parsePublish(html) {
  const matched = /location\.replace\(\s*["']([^"']+)["']\s*\)/.exec(String(html || ""));
  if (!matched) return "";
  const url = matched[1].trim();
  return /^https?:\/\//i.test(url) ? url : "";
}

function loadLines(force) {
  if (force !== true) {
    const cached = host.cacheGet("lines");
    if (cached) {
      try {
        const parsed = JSON.parse(String(cached));
        if (parsed && parsed.length > 0) return parsed;
      } catch (error) { host.log(siteName + "线路缓存损坏"); }
    }
  }
  const lines = [];
  const seen = {};
  for (const line of candidateLines()) {
    if (seen[line]) continue;
    seen[line] = true;
    lines.push(line);
  }
  for (const publish of PUBLISH_PAGES) {
    const html = fetchText(publish, publish, 15000);
    if (html === "") continue;
    const url = parsePublish(html);
    if (url === "") continue;
    const actual = originOf(url);
    if (actual === "" || seen[actual]) continue;
    seen[actual] = true;
    lines.push(actual);
  }
  if (lines.length > 0) host.cacheSet("lines", JSON.stringify(lines), 6 * 3600 * 1000);
  return lines;
}

function customActionUi(state) {
  const current = currentLine();
  const lines = loadLines(false);
  const rows = [{ type: "label", name: "当前线路：" + current }];
  rows.push({ type: "button", name: "自动测速并选择最快线路", action: "auto" });
  for (const line of lines) {
    if (line === current) continue;
    rows.push({ type: "button", name: "使用 " + line, action: "use:" + line });
  }
  if (lines.length <= 1) rows.push({ type: "label", name: "未取到更多线路，点下面按钮重抓" });
  rows.push({ type: "button", name: "重新抓取线路", action: "refresh" });
  return { rows: rows };
}

function customAction(action, state) {
  const current = state && typeof state === "object" ? state : {};
  if (action === "refresh") {
    loadLines(true);
    return { state: current, ui: customActionUi(current) };
  }
  if (action === "auto") {
    const lines = loadLines(false);
    if (lines.length === 0) return { error: { message: "没有可测速的线路" } };
    const ranked = [];
    for (const line of lines) ranked.push({ line: line, cost: probeLine(line) });
    ranked.sort(function (left, right) {
      if (left.cost < 0 && right.cost < 0) return 0;
      if (left.cost < 0) return 1;
      if (right.cost < 0) return -1;
      return left.cost - right.cost;
    });
    const best = ranked[0];
    if (!best || best.cost < 0) return { error: { message: "所有线路都超时，稍后重试" } };
    setLine(best.line);
    const rows = [{ type: "label", name: "已切到最快：" + best.line + " (" + best.cost + "ms)" }];
    for (const item of ranked) {
      rows.push({
        type: "button",
        name: "[" + (item.cost >= 0 ? item.cost + "ms" : "超时") + "] " + item.line,
        action: "use:" + item.line
      });
    }
    rows.push({ type: "button", name: "重新抓取线路", action: "refresh" });
    return { state: current, ui: { rows: rows } };
  }
  if (String(action).indexOf("use:") === 0) {
    setLine(String(action).slice(4));
    return { state: current, ui: customActionUi(current) };
  }
  return { state: current };
}

// ===================== 换源授权（宿主驱动） =====================
// 纯解析：发布页 go.html 用 location.replace 指向真实域名，宿主负责抓取与测速。
function siteCandidates(publish, html) {
  const url = parsePublish(html);
  if (url === "") return [];
  const origin = originOf(url);
  return origin === "" ? [] : [origin];
}

// 纯校验：候选首页必须带该站详情/列表路由特征，避免把任意站点当目标源。
function siteVerify(url, html) {
  const body = String(html || "");
  if (body.length < 5000) return false;
  return CARD_RE.test(body);
}

// 默认发布页：宿主换源面板预填用。
function sitePublishPage() {
  return PUBLISH_PAGES[0];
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
  siteCandidates: siteCandidates,
  siteVerify: siteVerify,
  sitePublishPage: sitePublishPage
};
