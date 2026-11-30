// 饭团动漫 站源模块
// 形态：传统 HTML 站，详情页有 6 条线路、每条线路多个分集
// 取流：播放页的 player_aaaa 变量 -> url（m3u8 直链，无需 Referer）
const siteSeeds = ["https://acgfta.com"];
const siteName = "饭团动漫";
const stateName = "site";
// 发布页：换源时从这里抓候选线路
const publishPage = "https://fantuantv.com/";
const baseCacheAge = 6 * 3600 * 1000;
const baseFailCooldown = 20 * 60 * 1000;
const pageSize = 24;
const maxPages = 400;

const desktopUA =
  "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36";

// 分类：最新更新 / 剧场版 / 榜单 / 季度归档 / 新番时间表
const categories = [
  { id: "recent", name: "最新更新", path: "/ft/recent/file/recent/page/", mode: "pagePath" },
  { id: "movie", name: "剧场版", path: "/ft/top-movie.html", mode: "single" },
  { id: "rank-day", name: "日榜", path: "/ft/leaderboard.html?l=day", mode: "single" },
  { id: "rank-week", name: "周榜", path: "/ft/leaderboard.html?l=week", mode: "single" },
  { id: "rank-month", name: "月榜", path: "/ft/leaderboard.html?l=month", mode: "single" },
  { id: "season-2025w", name: "2025冬", path: "/ft/anime-season.html?p=2025-winter", mode: "single" },
  { id: "season-2025sp", name: "2025春", path: "/ft/anime-season.html?p=2025-spring", mode: "single" },
  { id: "season-2025su", name: "2025夏", path: "/ft/anime-season.html?p=2025-summer", mode: "single" },
  { id: "season-2025f", name: "2025秋", path: "/ft/anime-season.html?p=2025-fall", mode: "single" },
  { id: "season-2024w", name: "2024冬", path: "/ft/anime-season.html?p=2024-winter", mode: "single" },
  { id: "season-2024sp", name: "2024春", path: "/ft/anime-season.html?p=2024-spring", mode: "single" },
  { id: "season-2024su", name: "2024夏", path: "/ft/anime-season.html?p=2024-summer", mode: "single" },
  { id: "season-2024f", name: "2024秋", path: "/ft/anime-season.html?p=2024-fall", mode: "single" },
  { id: "week-1", name: "星期一", path: "/?weekday=1", mode: "single" },
  { id: "week-2", name: "星期二", path: "/?weekday=2", mode: "single" },
  { id: "week-3", name: "星期三", path: "/?weekday=3", mode: "single" },
  { id: "week-4", name: "星期四", path: "/?weekday=4", mode: "single" },
  { id: "week-5", name: "星期五", path: "/?weekday=5", mode: "single" },
  { id: "week-6", name: "星期六", path: "/?weekday=6", mode: "single" },
  { id: "week-7", name: "星期日", path: "/?weekday=7", mode: "single" },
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

function hasAnyClass(node, names) {
  const tokens = String(attr(node, "class")).split(/\s+/);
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
function hostOf(address) {
  const match = /^https?:\/\/([a-z0-9][a-z0-9.-]*)/i.exec(String(address || "").trim());
  return match ? match[1] : "";
}

function usableBase(base) {
  return typeof base === "string" && /^https:\/\/[a-z0-9][a-z0-9.-]{2,80}$/i.test(base);
}

function probeBase(base) {
  if (!usableBase(base)) return "";
  try {
    const response = host.fetch({
      url: base + "/",
      headers: { "User-Agent": desktopUA, Referer: base + "/" },
      timeoutMs: 12000,
      limit: 700 * 1024,
      followRedirects: true,
      anyStatus: true,
    });
    if (response.status < 200 || response.status >= 400) return "";
    const body = String(response.body || "");
    // 站点被 Cloudflare 拦时会返回极短的 "error code: xxxx"
    if (body.length < 5000) return "";
    if (body.indexOf("anime-card") < 0 && body.indexOf("anime-cover") < 0) return "";
    return base;
  } catch (error) {
    return "";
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
    if (probeBase(base) === "") continue;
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
    state.bases = merged.slice(0, 8);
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

// ---------- 发布页 ----------
// 发布页是静态导航页，线路写在 a[href] 里。
function probePublish(url) {
  const address = clean(url);
  if (!/^https?:\/\//i.test(address)) return [];
  let html = "";
  try {
    const response = host.fetch({
      url: address,
      headers: { "User-Agent": desktopUA, Referer: address },
      timeoutMs: 15000,
      limit: 512 * 1024,
      followRedirects: true,
      anyStatus: true,
    });
    if (response.status < 200 || response.status >= 400) return [];
    html = String(response.body || "");
  } catch (error) {
    return [];
  }
  const tree = host.parseHtml(html);
  const out = [];
  for (const node of collect(tree, (item) => item.tag === "a" && attr(item, "href") !== "")) {
    const href = attr(node, "href");
    if (!/^https:\/\//i.test(href)) continue;
    const base = href.replace(/\/+$/, "");
    if (!usableBase(base) || out.indexOf(base) >= 0) continue;
    out.push(base);
  }
  const selfBase = address.replace(/\/+$/, "");
  if (usableBase(selfBase) && out.indexOf(selfBase) < 0) out.unshift(selfBase);
  return out.slice(0, 8);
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
        headers: { "User-Agent": desktopUA, Referer: base + "/" },
        timeoutMs: 15000,
        limit: 3 * 1024 * 1024,
        followRedirects: true,
        anyStatus: true,
      });
      if (response.status < 200 || response.status >= 400) throw new Error("HTTP " + response.status);
      const body = String(response.body || "");
      if (body === "") throw new Error("空响应");
      // 拦截页识别
      if (body.length < 3000 && body.indexOf("error code") >= 0) throw new Error("被站点拦截");
      if (body.indexOf("anime-card") < 0 && body.indexOf("anime-episode") < 0 &&
          body.indexOf("player_aaaa") < 0 && body.indexOf("anime-cover") < 0 &&
          body.indexOf("detail-anime") < 0) {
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
// 三种卡片形态：常规 anime-card、榜单 leaderboard、季度归档 anime-archive
function parseCards(html) {
  const tree = host.parseHtml(html);

  let cards = collect(tree, (node) => hasClass(node, "anime-card"));
  if (cards.length === 0) {
    cards = collect(tree, (node) => hasAnyClass(node, ["anime-archive"]));
  }
  if (cards.length === 0) {
    cards = collect(tree, (node) => hasClass(node, "col") &&
      first(node, (child) => hasClass(child, "leaderboard-content")) !== null);
  }

  const items = [];
  const seen = {};
  for (const card of cards) {
    const link = first(card, (node) => node.tag === "a" && /\/anime\/\d+\.html/.test(attr(node, "href")));
    if (link === null) continue;
    const found = /\/anime\/(\d+)\.html/.exec(attr(link, "href"));
    if (!found) continue;
    const sourceId = found[1];
    if (seen[sourceId]) continue;

    const image = first(card, (node) => node.tag === "img" && hasClass(node, "anime-cover")) ||
                  first(card, (node) => node.tag === "img");

    // 标题：链接文本 > 图片 alt > 季度/榜单标题节点
    let title = clean(decodeEntities(nodeText(link)));
    if (title === "") title = clean(attr(image, "alt"));
    if (title === "") {
      const heading = first(card, (node) => hasAnyClass(node, ["anime-archive-season", "anime-archive-month", "semibold"]));
      if (heading) title = clean(nodeText(heading));
    }
    if (title === "") title = siteName + " " + sourceId;

    // 集数信息：anime-update-info 或榜单描述
    const info = first(card, (node) => hasAnyClass(node, ["anime-update-info", "leaderboard-content"]));
    const infoText = info ? clean(nodeText(info)) : "";

    // 剩余集数
    const total = /全\s*(\d+)\s*集|共\s*(\d+)\s*集/.exec(infoText);

    const cover = image ? (attr(image, "data-src") || attr(image, "src")) : "";

    seen[sourceId] = true;
    items.push({
      id: host.dramaId(sourceId),
      source: host.source,
      sourceId: sourceId,
      title: title,
      name: title,
      cover: absolute(cover),
      badge: infoText !== "" ? infoText : undefined,
      totalEpisode: total ? Number(total[1] || total[2]) : undefined,
    });
  }
  return items;
}

// ---------- 详情与分集 ----------
function detailOf(sourceId) {
  const html = fetchPage("/anime/" + encodeURIComponent(sourceId) + ".html");
  const tree = host.parseHtml(html);

  // 标题
  let title = "";
  const heading = first(tree, (node) => hasClass(node, "detail-anime-title"));
  if (heading) {
    const h6 = first(heading, (node) => node.tag === "h6");
    title = clean(nodeText(h6 || heading));
  }
  if (title === "") {
    const titleTag = /<title>([\s\S]*?)<\/title>/.exec(html);
    if (titleTag) title = clean(titleTag[1].split("-")[0].split("|")[0]);
  }
  if (title === "") title = siteName + " " + sourceId;

  // 封面
  const image = first(tree, (node) => node.tag === "img" && hasClass(node, "anime-cover"));
  const cover = image ? absolute(attr(image, "data-src") || attr(image, "src")) : "";

  // 简介
  const introNode = first(tree, (node) => hasClass(node, "detail-anime-intro"));
  const intro = introNode ? clean(nodeText(introNode)) : "";

  // 信息（年份/地区/类型等）
  const tags = [];
  const infoBlock = first(tree, (node) => hasClass(node, "detail-anime-info"));
  if (infoBlock) {
    for (const para of collect(infoBlock, (node) => node.tag === "p")) {
      const text = clean(nodeText(para));
      if (text === "" || text.length > 40) continue;
      if (tags.indexOf(text) >= 0) continue;
      tags.push(text);
    }
  }

  // 分集：6 条线路，每条线路是一个 div.anime-episode，id 为线路名
  const lineBlocks = collect(tree, (node) => hasClass(node, "anime-episode"));
  // 是否多线路要看「线路块数量」，不能看单块里的链接数：
  // 剧场版每条线路只有 1 集时，links.length === 1 会导致丢失线路名
  const multiLine = lineBlocks.length > 1;
  const chapters = [];
  let lineIndex = 0;
  for (const block of lineBlocks) {
    lineIndex++;
    const lineName = clean(attr(block, "id")) || ("线路" + lineIndex);
    const links = collect(block, (node) => node.tag === "a" && /\/play\/\d+-\d+-\d+\.html/.test(attr(node, "href")));
    if (links.length === 0) continue;

    for (const link of links) {
      const href = attr(link, "href");
      const found = /\/play\/(\d+)-(\d+)-(\d+)\.html/.exec(href);
      if (!found) continue;
      const ep = Number(found[3]) || 1;
      const lineNo = Number(found[2]) || lineIndex;
      const name = clean(nodeText(link)) || ("第" + ep + "集");
      chapters.push({
        // key 里同时放线路与集数，播放时直接拼路径
        id: host.chapterId(sourceId, lineNo + "-" + ep),
        source: host.source,
        // 分隔符必须是「空格 + U+00B7 + 空格」，App 靠它把分集拆成线路分组
        title: multiLine ? lineName + " \u00b7 " + name : name,
        currentEpisode: ep,
        pageUrl: absolute(href),
        referer: currentSite() + "/",
      });
    }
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
    tags: tags.length > 0 ? tags.slice(0, 6) : undefined,
    totalEpisode: chapters.length,
  };

  return { drama: drama, chapters: chapters };
}

// ---------- 播放源：player_aaaa ----------
// 播放页里 var player_aaaa={...}，url 字段就是 m3u8 直链。
// 用括号配平截取，JSON.parse 后再还原 \/ 转义。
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
    const address = String(data.url || "").replace(/\\\//g, "/").replace(/\\u002F/gi, "/");
    return /^https?:\/\//i.test(address) ? address : "";
  } catch (error) {
    return "";
  }
}

// ---------- 导出 ----------
module.exports = {
  validCategory(category) {
    const value = clean(category);
    if (value === "") return true;
    return categories.some((entry) => entry.id === value);
  },

  categories() {
    return categories.map((entry) => ({ id: entry.id, name: entry.name }));
  },

  catalogPage(page, category) {
    const current = Math.max(1, Math.floor(Number(page) || 1));
    if (current > maxPages) return { items: [], hasMore: false };

    const selected = clean(category) || categories[0].id;
    let entry = null;
    for (const candidate of categories) if (candidate.id === selected) entry = candidate;
    if (entry === null) throw new Error(siteName + "没有分类 " + selected);

    // 最新更新是路径式分页；其余分类单页（榜单/归档/周表实际都不分页）
    let path = entry.path;
    let paged = false;
    if (entry.mode === "pagePath") {
      path = entry.path + current + ".html";
      paged = true;
    } else if (current > 1) {
      return { items: [], hasMore: false };
    }

    const html = fetchPage(path);
    const items = parseCards(html);
    if (items.length === 0) return { items: [], hasMore: false };

    return { items: items, hasMore: paged && items.length >= pageSize };
  },

  search(page, query) {
    const keyword = clean(query);
    const current = Math.max(1, Math.floor(Number(page) || 1));
    if (keyword === "" || current > 100) return { items: [], hasMore: false };

    // 搜索路径：/search/page/N/wd/<编码关键词>.html
    const path = "/search/page/" + current + "/wd/" + encodeURIComponent(keyword) + ".html";
    const html = fetchPage(path);
    const items = parseCards(html);
    if (items.length === 0) return { items: [], hasMore: false };

    return { items: items, hasMore: items.length >= pageSize };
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

    // key 形如 "线路号-集数"
    let lineNo = 1;
    let episode = Number(chapter.currentEpisode) || 1;
    const matched = /^(\d+)-(\d+)$/.exec(key);
    if (matched) {
      lineNo = Number(matched[1]);
      episode = Number(matched[2]);
    }

    const pagePath = "/play/" + encodeURIComponent(sourceId) + "-" + lineNo + "-" + episode + ".html";
    const html = fetchPage(pagePath);
    const address = playUrl(html);
    if (address === "") throw new Error(siteName + "该集暂无可播放地址");

    // 该站 m3u8 不需要 Referer，但带上站点来源更稳
    return {
      url: address,
      referer: currentSite() + "/",
      credentials: {
        referer: currentSite() + "/",
        origin: currentSite(),
        userAgent: desktopUA,
      },
    };
  },

  // ---------- 定制功能：换源 ----------
  // 契约同 Legado 登录界面 v2：
  //   customActionUi(state)            -> { rows: [...] }
  //   customAction(action, state, form) -> { state, ui } | { error } | { close }
  customActionUi(state) {
    return renderExchange(state);
  },

  customAction(action, state, form) {
    return runExchange(action, state, form);
  },
};

// ---------- 定制功能实现 ----------
function renderExchange(state) {
  const current = currentSite();
  const rows = [
    { type: "label", name: "当前地址：" + current },
    {
      type: "text",
      key: "publish",
      name: "发布页地址",
      hint: "填发布页，点「获取最新线路」自动抓候选域名",
      value: String((state && state.publish) || publishPage),
    },
    { type: "button", name: "获取最新线路", action: "discover" },
  ];
  const bases = candidateBases();
  for (let i = 0; i < bases.length; i++) {
    rows.push({
      type: "button",
      name: bases[i] === current ? "✓ " + bases[i] : bases[i],
      action: "use:" + bases[i],
    });
  }
  rows.push({ type: "text", key: "manual", name: "手动输入域名", hint: "例如 https://example.com" });
  rows.push({ type: "button", name: "使用这个域名", action: "manual" });
  rows.push({ type: "button", name: "检查当前线路", action: "check" });
  rows.push({ type: "button", name: "恢复默认线路", action: "reset" });
  return { rows: rows };
}

function runExchange(action, state, form) {
  const next = { publish: String((form && form.publish) || publishPage) };
  const name = String(action || "");

  if (name === "discover") {
    const found = probePublish(next.publish);
    if (found.length === 0) {
      return { state: next, error: { message: "没从发布页抓到可用域名，检查地址或该页结构" } };
    }
    rememberBase(found[0], candidateBases().concat(found));
    return { state: next, ui: renderExchange(next) };
  }

  if (name.indexOf("use:") === 0) {
    const base = name.slice(4);
    if (probeBase(base) === "") {
      markFailed(base);
      return { state: next, error: { message: base + " 打不开" } };
    }
    rememberBase(base, candidateBases().concat([base]));
    return { state: next, ui: renderExchange(next) };
  }

  if (name === "manual") {
    let base = String((form && form.manual) || "").trim();
    if (base === "") return { state: next, error: { message: "先填域名" } };
    if (base.indexOf("//") < 0) base = "https://" + base;
    base = base.replace(/\/+$/, "");
    if (!usableBase(base)) return { state: next, error: { message: "域名格式不对" } };
    if (probeBase(base) === "") {
      return { state: next, error: { message: base + " 打不开或不是该站点" } };
    }
    rememberBase(base, candidateBases().concat([base]));
    return { state: next, ui: renderExchange(next) };
  }

  if (name === "check") {
    const base = currentSite();
    if (probeBase(base) === "") {
      markFailed(base);
      return { state: next, error: { message: base + " 当前打不开" } };
    }
    return { state: next, ui: renderExchange(next) };
  }

  if (name === "reset") {
    host.exclusive(() => writeState(stateName, {}));
    return { state: next, ui: renderExchange(next) };
  }

  return { state: next };
}
