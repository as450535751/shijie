// 电影先生 站源模块
// 形态：传统 HTML 站（苹果CMS 模板改造），路径 /show /video /play
// 取流：播放页的 player_aaaa 变量里有 m3u8
// 要点：线路里混着网盘分享（夸克），只能取 /play/ 的集，不取 data-url 网盘链接
const siteSeeds = ["https://silidm.com"];
const siteName = "电影先生";
const stateName = "site";
const baseCacheAge = 6 * 3600 * 1000;
const baseFailCooldown = 20 * 60 * 1000;
const pageSize = 72;
const maxPages = 600;

const mobileUA =
  "Mozilla/5.0 (Linux; Android 12; Pixel 6) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/101.0.4951.61 Mobile Safari/537.36";

// 分类：/show/<类型>---<分类>-----<页>---.html
// 类型代号：dy 电影、juji 剧集、dongman 动漫、zongyi 综艺
// 题材取自 /show/<kind>-----------.html 的「按类型」筛选块（实测：dy 7、juji 7、dongman 3、zongyi 1）
// 动漫 3 + 综艺 1 不足五项，并与「全部」条目合成一组；「全部」翻页形如 /show/dy--------2---.html
const categories = [
  { id: "dy-all", name: "全部电影", kind: "dy", genre: "", group: "电影" },
  { id: "dy-story", name: "剧情", kind: "dy", genre: "剧情", group: "电影" },
  { id: "dy-comedy", name: "喜剧", kind: "dy", genre: "喜剧", group: "电影" },
  { id: "dy-action", name: "动作", kind: "dy", genre: "动作", group: "电影" },
  { id: "dy-love", name: "爱情", kind: "dy", genre: "爱情", group: "电影" },
  { id: "dy-scifi", name: "科幻", kind: "dy", genre: "科幻", group: "电影" },
  { id: "dy-horror", name: "恐怖", kind: "dy", genre: "恐怖", group: "电影" },
  { id: "dy-war", name: "战争", kind: "dy", genre: "战争", group: "电影" },

  { id: "tv-all", name: "全部剧集", kind: "juji", genre: "", group: "剧集" },
  { id: "tv-cn", name: "国产剧", kind: "juji", genre: "国产剧", group: "剧集" },
  { id: "tv-us", name: "美剧", kind: "juji", genre: "美剧", group: "剧集" },
  { id: "tv-kr", name: "韩国剧", kind: "juji", genre: "韩国剧", group: "剧集" },
  { id: "tv-hk", name: "港剧", kind: "juji", genre: "港剧", group: "剧集" },
  { id: "tv-tw", name: "台湾剧", kind: "juji", genre: "台湾剧", group: "剧集" },
  { id: "tv-jp", name: "日本剧", kind: "juji", genre: "日本剧", group: "剧集" },
  { id: "tv-th", name: "泰国剧", kind: "juji", genre: "泰国剧", group: "剧集" },

  { id: "an-all", name: "全部动漫", kind: "dongman", genre: "", group: "动漫综艺" },
  { id: "an-cn", name: "国产动漫", kind: "dongman", genre: "国产动漫", group: "动漫综艺" },
  { id: "an-jp", name: "日韩动漫", kind: "dongman", genre: "日韩动漫", group: "动漫综艺" },
  { id: "an-us", name: "欧美动漫", kind: "dongman", genre: "欧美动漫", group: "动漫综艺" },
  { id: "zy-all", name: "全部综艺", kind: "zongyi", genre: "", group: "动漫综艺" },
  { id: "zy-cn", name: "大陆综艺", kind: "zongyi", genre: "大陆综艺", group: "动漫综艺" },
];

// ---------- 工具 ----------
function clean(text) {
  return String(text === undefined || text === null ? "" : text)
    .replace(/\s+/g, " ")
    .trim();
}

function attr(node, name) {
  return (node && node.attrs && node.attrs[String(name).toLowerCase()]) || "";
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

function hasClass(node, name) {
  return String(attr(node, "class")).split(/\s+/).indexOf(name) >= 0;
}

function truncateText(text, max) {
  const value = clean(text);
  if (max <= 0 || value.length <= max) return value;
  return value.slice(0, max).replace(/[\s，、]+$/, "") + "…";
}

function message(error) {
  const text = error && error.message ? String(error.message) : String(error);
  return text.length > 165 ? text.slice(0, 165) : text;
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

function decodeEntities(text) {
  return String(text || "")
    .replace(/&amp;/g, "&")
    .replace(/&quot;/g, '"')
    .replace(/&#0?39;/g, "'")
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">");
}

function absolute(address) {
  const value = clean(address);
  if (value === "") return "";
  if (value.indexOf("//") === 0) return "https:" + value;
  if (/^https?:\/\//i.test(value)) return value;
  return host.resolveUrl(currentSite() + "/", value);
}

// ---------- 域名 ----------
function usableBase(base) {
  return typeof base === "string" && /^https:\/\/[a-z0-9][a-z0-9.-]{2,80}$/i.test(base);
}

function probeBase(base) {
  if (!usableBase(base)) return false;
  try {
    const response = host.fetch({
      url: base + "/",
      headers: { "User-Agent": mobileUA, Referer: base + "/" },
      timeoutMs: 12000,
      limit: 700 * 1024,
      followRedirects: true,
      anyStatus: true,
    });
    if (response.status < 200 || response.status >= 400) return false;
    const body = String(response.body || "");
    if (body.length < 20000) return false;
    return body.indexOf("module-item") >= 0;
  } catch (error) {
    return false;
  }
}

function candidateBases() {
  const state = readState(stateName);
  const failedUntil = state.failedUntil && typeof state.failedUntil === "object" ? state.failedUntil : {};
  const now = Date.now();
  const order = [];
  const push = (base) => {
    if (!usableBase(base) || order.indexOf(base) >= 0) return;
    if ((Number(failedUntil[base]) || 0) > now) return;
    order.push(base);
  };
  if (typeof state.base === "string") push(state.base);
  for (const base of state.bases || []) push(base);
  for (const base of siteSeeds) push(base);
  if (order.length === 0) {
    if (typeof state.base === "string") order.push(state.base);
    for (const base of siteSeeds) if (order.indexOf(base) < 0) order.push(base);
  }
  return order;
}

function currentSite() {
  const state = readState(stateName);
  const cached = typeof state.base === "string" ? state.base : "";
  const cachedAt = Number(state.baseAt) || 0;
  const failedUntil = state.failedUntil && typeof state.failedUntil === "object" ? state.failedUntil : {};
  const cooling = (Number(failedUntil[cached]) || 0) > Date.now();
  if (usableBase(cached) && Date.now() - cachedAt < baseCacheAge && !cooling) return cached;

  for (const base of candidateBases()) {
    if (!probeBase(base)) continue;
    rememberBase(base, candidateBases());
    return base;
  }
  const order = candidateBases();
  return order.length > 0 ? order[0] : siteSeeds[0];
}

function rememberBase(base, candidates) {
  host.exclusive(() => {
    const state = readState(stateName);
    if (base !== "") {
      state.base = base;
      state.baseAt = Date.now();
    }
    const merged = [];
    if (usableBase(base)) merged.push(base);
    for (const item of candidates || []) {
      if (usableBase(item) && merged.indexOf(item) < 0) merged.push(item);
    }
    state.bases = merged.slice(0, 6);
    writeState(stateName, state);
  });
}

function markFailed(base) {
  if (!usableBase(base)) return;
  host.exclusive(() => {
    const state = readState(stateName);
    const failedUntil = state.failedUntil && typeof state.failedUntil === "object" ? state.failedUntil : {};
    failedUntil[base] = Date.now() + baseFailCooldown;
    state.failedUntil = failedUntil;
    if (state.base === base) {
      state.base = "";
      state.baseAt = 0;
    }
    writeState(stateName, state);
  });
}

// ---------- 取页面 ----------
function fetchPage(path) {
  const tried = [];
  let lastError = null;
  for (const base of candidateBases()) {
    if (tried.indexOf(base) >= 0) continue;
    tried.push(base);
    try {
      const response = host.fetch({
        url: base + path,
        headers: { "User-Agent": mobileUA, Referer: base + "/" },
        timeoutMs: 18000,
        limit: 3 * 1024 * 1024,
        followRedirects: true,
        anyStatus: true,
      });
      if (response.status < 200 || response.status >= 400) throw new Error("HTTP " + response.status);
      const body = String(response.body || "");
      if (body === "") throw new Error("空响应");
      // 该站列表/详情/播放页都带 module-item 或 player_ 特征
      if (body.indexOf("module-item") < 0 && body.indexOf("player_") < 0 &&
          body.indexOf("video-info") < 0 && body.indexOf("play-source") < 0) {
        throw new Error("不是站点页面");
      }
      if (base !== readState(stateName).base) rememberBase(base, candidateBases().concat([base]));
      return body;
    } catch (error) {
      lastError = error;
      markFailed(base);
    }
  }
  throw new Error(siteName + "所有线路都打不开：" + message(lastError || ""));
}

// ---------- 列表解析 ----------
function parseCards(html, isSearch) {
  const tree = host.parseHtml(html);

  // 搜索页用 module-search-item，列表页用 module-item
  let cards = collect(tree, (node) => hasClass(node, "module-search-item"));
  if (cards.length === 0 || !isSearch) {
    const normal = collect(tree, (node) => hasClass(node, "module-item") && !hasClass(node, "module-search-item"));
    if (normal.length > 0) cards = normal;
  }

  const items = [];
  const seen = {};
  for (const card of cards) {
    const link = first(card, (node) => node.tag === "a" && /\/video\/\d+\.html/.test(attr(node, "href")));
    if (link === null) continue;
    const found = /\/video\/(\d+)\.html/.exec(attr(link, "href"));
    if (!found) continue;
    const sourceId = found[1];
    if (seen[sourceId]) continue;

    // 标题：a 的 title 属性最完整
    let title = clean(decodeEntities(attr(link, "title")));
    if (title === "") {
      const nameNode = first(card, (node) => hasClass(node, "video-name"));
      if (nameNode) {
        const inner = first(nameNode, (node) => node.tag === "a");
        title = clean(inner ? attr(inner, "title") : "") || clean(nodeText(nameNode));
      }
    }
    if (title === "") {
      const image = first(card, (node) => node.tag === "img");
      if (image) title = clean(attr(image, "alt"));
    }
    if (title === "") title = siteName + " " + sourceId;

    // 封面：data-src（懒加载）
    const image = first(card, (node) => node.tag === "img");
    const cover = image ? (attr(image, "data-src") || attr(image, "src")) : "";

    // 角标：module-item-caption 里的年份/类型/地区
    const caption = first(card, (node) => hasClass(node, "module-item-caption"));
    let badge = "";
    if (caption) {
      const spans = collect(caption, (node) => node.tag === "span");
      const parts = [];
      for (const span of spans) {
        const text = clean(nodeText(span));
        if (text !== "" && parts.indexOf(text) < 0) parts.push(text);
      }
      badge = parts.join(" / ");
    }

    // 简介
    const introNode = first(card, (node) => hasClass(node, "video-text") || hasClass(node, "video-info-main"));
    const intro = introNode ? clean(nodeText(introNode)) : "";

    // 备注（更新至第N集之类）
    const remark = first(card, (node) => hasClass(node, "module-item-note") || hasClass(node, "note"));
    const total = remark ? (/全\s*(\d+)\s*集/.exec(clean(nodeText(remark))) || [])[1] : null;

    seen[sourceId] = true;
    items.push({
      id: host.dramaId(sourceId),
      source: host.source,
      sourceId: sourceId,
      title: title,
      name: title,
      cover: absolute(cover),
      intro: intro !== "" ? truncateText(intro, 200) : undefined,
      badge: badge !== "" ? badge : (remark ? clean(nodeText(remark)) : undefined),
      totalEpisode: total ? Number(total) : undefined,
    });
  }
  return items;
}

// ---------- 详情与分集 ----------
function detailOf(sourceId) {
  const html = fetchPage("/video/" + encodeURIComponent(sourceId) + ".html");
  const tree = host.parseHtml(html);

  // 标题
  let title = "";
  const titleNode = first(tree, (node) => hasClass(node, "page-title"));
  if (titleNode) title = clean(nodeText(titleNode));
  if (title === "") {
    const titleTag = /<title>([\s\S]*?)<\/title>/.exec(html);
    if (titleTag) title = clean(titleTag[1].replace(/^《|》.*$/g, ""));
  }
  if (title === "") title = siteName + " " + sourceId;

  // 封面
  const image = first(tree, (node) => node.tag === "img" && attr(node, "data-src") !== "");
  const cover = image ? absolute(attr(image, "data-src")) : "";

  // 简介
  const introNode = first(tree, (node) => hasClass(node, "vod_content"));
  const intro = truncateText(introNode ? nodeText(introNode) : "", 600);

  // 分类标签：video-info-aux 里的链接
  const tags = [];
  const aux = first(tree, (node) => hasClass(node, "video-info-aux"));
  if (aux) {
    for (const link of collect(aux, (node) => node.tag === "a")) {
      const text = clean(nodeText(link));
      if (text !== "" && text.length < 16 && tags.indexOf(text) < 0) tags.push(text);
    }
  }

  // 分集：只取 /play/<id>-<线路>-<集>.html
  // 线路区块 id 形如 source-bfzym3u8；网盘线路（kua）里是 data-url，不是 /play/，自然被排除
  const playLinks = collect(tree, (node) => node.tag === "a" &&
    /\/play\/\d+-\d+-\d+\.html/.test(attr(node, "href")));

  // 线路名：tab 的 data-source → 显示名（BF线路 / LZ线路 / FF线路 / 夸克网盘）
  const lineNames = {};
  for (const tab of collect(tree, (node) => attr(node, "data-source") !== "")) {
    const key = clean(attr(tab, "data-source"));
    const label = clean(nodeText(tab));
    if (key !== "" && label !== "" && lineNames[key] === undefined) lineNames[key] = label;
  }
  // 线路号 → 线路名：按线路区块里的播放链接反查（区块 id="source-<key>"）
  const lineNameOfNo = {};
  for (const pane of collect(tree, (node) => clean(attr(node, "id")).indexOf("source-") === 0)) {
    const key = clean(attr(pane, "id")).slice(7);
    const label = lineNames[key] || "";
    if (label === "") continue;
    for (const link of collect(pane, (node) => node.tag === "a" &&
      /\/play\/\d+-\d+-\d+\.html/.test(attr(node, "href")))) {
      const mm = /\/play\/\d+-(\d+)-\d+\.html/.exec(attr(link, "href"));
      if (mm) lineNameOfNo[Number(mm[1])] = label;
    }
  }

  // 先统计有几种线路号，决定是否需要在 title 里加线路分组前缀
  const lineSet = {};
  for (const lk of playLinks) {
    const mm = /\/play\/\d+-(\d+)-\d+\.html/.exec(attr(lk, "href"));
    if (mm) lineSet[mm[1]] = true;
  }
  const multiLine = Object.keys(lineSet).length > 1;

  const chapters = [];
  const seen = {};
  for (const link of playLinks) {
    const found = /\/play\/(\d+)-(\d+)-(\d+)\.html/.exec(attr(link, "href"));
    if (!found) continue;
    const lineNo = Number(found[2]) || 1;
    const episode = Number(found[3]) || 1;
    const key = lineNo + "-" + episode;
    if (seen[key]) continue;
    seen[key] = true;

    // 同名集来自不同线路（如两条线路都叫「1」），加线路前缀区分，
    // 否则选集面板会出现多个同名项，用户无法分辨
    const rawName = clean(nodeText(link));
    const name = rawName !== "" ? rawName : ("第" + episode + "集");
    const lineName = lineNameOfNo[lineNo] || ("线路" + lineNo);
    chapters.push({
      id: host.chapterId(sourceId, key),
      source: host.source,
      title: multiLine ? (lineName + " \u00b7 " + name) : name,
      currentEpisode: episode,
      pageUrl: absolute(attr(link, "href")),
      referer: currentSite() + "/",
    });
  }

  if (chapters.length === 0) throw new Error(siteName + "该作品暂时没有可播放的分集");

  const drama = {
    id: host.dramaId(sourceId),
    source: host.source,
    sourceId: sourceId,
    title: title,
    name: title,
    intro: intro,
    desc: intro,
    cover: cover,
    tags: tags.length > 0 ? tags.slice(0, 8) : undefined,
    totalEpisode: chapters.length,
  };

  return { drama: drama, chapters: chapters };
}

// ---------- 播放源 ----------
function playUrl(html) {
  const marker = "player_aaaa";
  const start = html.indexOf(marker);
  if (start < 0) return "";

  const begin = html.indexOf("{", start);
  if (begin < 0) return "";

  let depth = 0;
  let inString = false;
  let escaped = false;
  let end = -1;
  for (let index = begin; index < html.length; index++) {
    const ch = html[index];
    if (inString) {
      if (escaped) escaped = false;
      else if (ch === "\\") escaped = true;
      else if (ch === '"') inString = false;
      continue;
    }
    if (ch === '"') {
      inString = true;
      continue;
    }
    if (ch === "{") depth++;
    else if (ch === "}") {
      depth--;
      if (depth === 0) {
        end = index;
        break;
      }
    }
  }
  if (end < 0) return "";

  try {
    const data = JSON.parse(html.slice(begin, end + 1));
    const address = String(data.url || "").replace(/\\\//g, "/");
    return /^https?:\/\//i.test(address) ? address : "";
  } catch (error) {
    return "";
  }
}

// 站点分页有边界重叠，累积记住已出现的 ID 剔除重复（回到首页时重置）
const overlapPrefix = "seen-";
const overlapKeep = 1200;

function dropOverlap(scope, page, items) {
  const key = overlapPrefix + scope;
  let seen = [];
  try {
    const raw = host.cacheGet(key);
    if (raw !== null) {
      const parsed = JSON.parse(raw);
      if (parsed && parsed.ids && parsed.ids.length >= 0) seen = parsed.ids;
    }
  } catch (error) {
    seen = [];
  }
  if (page <= 1) seen = [];

  let result = items;
  if (seen.length > 0) {
    result = items.filter((item) => seen.indexOf(item.sourceId) < 0);
  }

  const merged = seen.slice(0);
  for (const item of items) {
    if (merged.indexOf(item.sourceId) < 0) merged.push(item.sourceId);
  }
  if (merged.length > overlapKeep) merged = merged.slice(merged.length - overlapKeep);

  try {
    host.cacheSet(key, JSON.stringify({ ids: merged }), 30 * 60 * 1000);
  } catch (error) {
    // 缓存失败不影响主流程
  }
  return result;
}

// ---------- 导出 ----------
module.exports = {
  validCategory(category) {
    const value = clean(category);
    if (value === "") return true;
    return categories.some((entry) => entry.id === value);
  },

  categories() {
    return categories.map((entry) => ({ id: entry.id, name: entry.name, group: entry.group }));
  },

  catalogPage(page, category) {
    const current = Math.max(1, Math.floor(Number(page) || 1));
    if (current > maxPages) return { items: [], hasMore: false };

    const selected = clean(category) || categories[0].id;
    let entry = null;
    for (const candidate of categories) if (candidate.id === selected) entry = candidate;
    if (entry === null) throw new Error(siteName + "没有分类 " + selected);

    // /show/<类型>---<分类>-----<页>---.html（无分类时是 /show/<类型>--------<页>---.html）
    const path = "/show/" + entry.kind + "---" + encodeURIComponent(entry.genre) +
      "-----" + current + "---.html";
    const html = fetchPage(path);
    const items = dropOverlap(entry.id, current, parseCards(html, false));
    if (items.length === 0) return { items: [], hasMore: false };

    return { items: items, hasMore: items.length >= pageSize };
  },

  search(page, query) {
    const keyword = clean(query);
    const current = Math.max(1, Math.floor(Number(page) || 1));
    if (keyword === "" || current > 100) return { items: [], hasMore: false };

    // /search/<词>----------<页>---.html（10 个短横线 + 页号 + 3 个短横线）
    const path = "/search/" + encodeURIComponent(keyword) + "----------" + current + "---.html";
    const html = fetchPage(path);
    const items = dropOverlap("kw:" + keyword, current, parseCards(html, true));
    if (items.length === 0) return { items: [], hasMore: false };

    return { items: items, hasMore: items.length >= 10 };
  },

  detail(sourceId) {
    const id = clean(sourceId);
    if (id === "") throw new Error(siteName + "作品 ID 为空");
    return detailOf(id);
  },

  resolveMedia(task) {
    const chapter = (task && task.chapter) || {};
    const parts = String(chapter.id || "").split(":");
    const sourceId = parts.length >= 2 ? clean(parts[1]) : "";
    const key = parts.length >= 3 ? clean(parts.slice(2).join(":")) : "";
    if (sourceId === "") throw new Error(siteName + "播放信息无效，请刷新详情");

    // key 形如「线路号-集号」
    let lineNo = 1;
    let episode = Number(chapter.currentEpisode) || 1;
    const matched = /^(\d+)-(\d+)$/.exec(key);
    if (matched) {
      lineNo = Number(matched[1]) || 1;
      episode = Number(matched[2]) || 1;
    }

    const path = "/play/" + encodeURIComponent(sourceId) + "-" + lineNo + "-" + episode + ".html";
    const html = fetchPage(path);
    const address = playUrl(html);
    if (address === "") throw new Error(siteName + "该集暂无可播放地址");

    // 站点给的是普通 m3u8（无 #EXT-X-STREAM-INF，实测），没有码率分层：单条，quality 0
    // 多线路已经按「BF线路 · 第N集」分进章节 title，这里只回单地址
    return {
      url: address,
      referer: currentSite() + "/",
      quality: 0,
      credentials: {
        referer: currentSite() + "/",
        origin: currentSite(),
        userAgent: mobileUA,
      },
    };
  },
};
