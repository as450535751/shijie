// 看剧AI 站源模块
// 形态：私有 JSON 接口（/v1/*），每个请求都要 HMAC-SHA256 签名
// 取流：详情按 token 换线路列表，直链优先（多数线路免登录），换票线路兜底
const siteSeeds = [
  "https://kanju3.com",
  "https://kanju9.com",
  "https://kanju99.com",
  "https://kanju1.com",
  "https://kanju44.com",
  "https://kanju33.com",
  "https://kanju.ai",
  "https://kanju11.com",
];
const siteName = "看剧AI";
const stateName = "site";
const baseCacheAge = 3 * 3600 * 1000;
const baseFailCooldown = 10 * 60 * 1000;
const pageSize = 20;
const maxPages = 500;

// 签名密钥与客户端标识（站点校验这几个头，缺一个就 401）
const KJ_SECRET = "557d0e4ae929f438da6bd84412374e6086b8af09b3fed54bf22601d5bf8c54a0";
const CLIENT_NAME = "dianyingtiantang-frontend";
const CLIENT_VERSION = "1.0.0";
const BUILD_VERSION = "dianyingtiantang-v2026.11.06.2-search-header-f6f73501a448-web";
const PROTOCOL_VERSION = "2026-07-05.library-v2.playback-v1";

const mobileUA =
  "Mozilla/5.0 (Linux; Android 16; 23113RKC6C) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.8103.38 Mobile Safari/537.36";

// 分类直接对应接口的 kind 参数
const categories = [
  { id: "movie", name: "电影", kind: "movie" },
  { id: "series", name: "电视剧", kind: "series" },
  { id: "anime", name: "动漫", kind: "anime" },
  { id: "variety", name: "综艺", kind: "variety" },
  { id: "documentary", name: "纪录片", kind: "documentary" },
  { id: "short_drama", name: "短剧", kind: "short_drama" },
  { id: "sports", name: "体育", kind: "sports" },
];

// ---------- 工具 ----------
function clean(text) {
  return String(text === undefined || text === null ? "" : text)
    .replace(/\s+/g, " ")
    .trim();
}

function message(error) {
  const text = error && error.message ? String(error.message) : String(error);
  return text.length > 170 ? text.slice(0, 170) : text;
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

function absolute(address) {
  const value = clean(address);
  if (value === "") return "";
  if (value.indexOf("//") === 0) return "https:" + value;
  if (/^https?:\/\//i.test(value)) return value;
  return host.resolveUrl(currentSite() + "/", value);
}

// ---------- SHA-256 / HMAC（宿主没有 HMAC，用 sha256 手搓） ----------
function bytesOf(text) {
  return host.utf8Encode(String(text));
}

function hexOf(bytes) {
  return host.hexEncode(bytes);
}

// HMAC-SHA256(key, msg)
function hmacHex(keyText, msgText) {
  const blockSize = 64;
  let keyBytes = bytesOf(keyText);
  if (keyBytes.length > blockSize) keyBytes = host.sha256(keyBytes);

  const padded = new Uint8Array(blockSize);
  padded.set(keyBytes);

  const inner = new Uint8Array(blockSize + bytesOf(msgText).length);
  const outer = new Uint8Array(blockSize + 32);
  for (let index = 0; index < blockSize; index++) {
    inner[index] = padded[index] ^ 0x36;
    outer[index] = padded[index] ^ 0x5c;
  }
  inner.set(bytesOf(msgText), blockSize);

  const innerHash = host.sha256(inner);
  outer.set(innerHash, blockSize);
  return hexOf(host.sha256(outer));
}

function randomHex(length) {
  const chars = "0123456789abcdef";
  let out = "";
  for (let index = 0; index < length; index++) {
    out += chars.charAt(Math.floor(Math.random() * 16));
  }
  return out;
}

// 签名头：HMAC(方法\n路径\n时间戳\n随机数)
function signedHeaders(method, path) {
  const stamp = String(Date.now());
  const nonce = randomHex(32);
  const signature = hmacHex(KJ_SECRET, String(method).toUpperCase() + "\n" + path + "\n" + stamp + "\n" + nonce);
  return {
    "User-Agent": mobileUA,
    Accept: "application/json, text/plain, */*",
    "Accept-Language": "zh-CN,zh;q=0.9",
    "x-ai-movie-client-name": CLIENT_NAME,
    "x-ai-movie-client-version": CLIENT_VERSION,
    "x-ai-movie-build-version": BUILD_VERSION,
    "x-ai-movie-protocol-version": PROTOCOL_VERSION,
    "x-ai-movie-timestamp": stamp,
    "x-ai-movie-nonce": nonce,
    "x-ai-movie-signature": signature,
  };
}

// ---------- 域名 ----------
function usableBase(base) {
  return typeof base === "string" && /^https:\/\/[a-z0-9][a-z0-9.-]{2,60}$/i.test(base);
}

function probeBase(base) {
  if (!usableBase(base)) return false;
  try {
    const path = "/v1/browse/catalog?page=1&limit=1";
    const response = host.fetch({
      url: base + path,
      headers: signedHeaders("GET", path),
      timeoutMs: 10000,
      limit: 256 * 1024,
      followRedirects: true,
      anyStatus: true,
    });
    if (response.status < 200 || response.status >= 400) return false;
    const text = String(response.body || "");
    if (text.charAt(0) !== "{") return false;
    return text.indexOf('"cards"') >= 0;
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

// ---------- 取 JSON ----------
function apiGet(path) {
  const tried = [];
  let lastError = null;
  for (const base of candidateBases()) {
    if (tried.indexOf(base) >= 0) continue;
    tried.push(base);
    try {
      const response = host.fetch({
        url: base + path,
        headers: signedHeaders("GET", path),
        timeoutMs: 20000,
        limit: 4 * 1024 * 1024,
        followRedirects: true,
        anyStatus: true,
      });
      if (response.status < 200 || response.status >= 400) throw new Error("HTTP " + response.status);
      const text = String(response.body || "");
      if (text.charAt(0) !== "{") throw new Error("返回的不是 JSON");
      const data = JSON.parse(text);
      if (data === null || typeof data !== "object") throw new Error("JSON 结构异常");
      if (base !== readState(stateName).base) rememberBase(base, candidateBases().concat([base]));
      return data;
    } catch (error) {
      lastError = error;
      markFailed(base);
    }
  }
  throw new Error(siteName + "接口不可用：" + message(lastError || ""));
}

// ---------- 列表 ----------
function kindName(kind) {
  const map = {
    movie: "电影", series: "剧集", anime: "动漫", variety: "综艺",
    documentary: "纪录片", short_drama: "短剧", sports: "体育", adult: "18+",
  };
  return map[kind] || "影视";
}

function joinList(value) {
  if (value && typeof value === "object" && value.length >= 0) {
    const out = [];
    for (const item of value) {
      const text = clean(item);
      if (text !== "") out.push(text);
    }
    return out;
  }
  return [];
}

function cardsOf(data) {
  const list = data && typeof data === "object" && data.cards && data.cards.length >= 0
    ? data.cards : [];
  const items = [];
  const seen = {};
  for (const card of list) {
    if (!card || typeof card !== "object") continue;
    const sourceId = clean(card.id);
    if (sourceId === "" || seen[sourceId]) continue;
    seen[sourceId] = true;

    const title = clean(card.title) || siteName + " " + sourceId;
    const genres = joinList(card.genres);
    const directors = joinList(card.directors);

    // 标签：类型 + 地区 + 年份
    const tags = [];
    const kind = clean(card.content_kind);
    if (kind !== "") tags.push(kindName(kind));
    for (const genre of genres) if (tags.indexOf(genre) < 0) tags.push(genre);
    const area = clean(card.area);
    if (area !== "" && tags.indexOf(area) < 0) tags.push(area);

    const availability = card.availability && typeof card.availability === "object" ? card.availability : {};
    const remarks = clean(card.remarks);

    items.push({
      id: host.dramaId(sourceId),
      source: host.source,
      sourceId: sourceId,
      title: title,
      name: title,
      cover: absolute(card.poster_url || card.carousel_url || ""),
      intro: clean(card.description) || undefined,
      tags: tags.length > 0 ? tags.slice(0, 6) : undefined,
      badge: remarks !== "" ? remarks : (clean(availability.label) || undefined),
      heat: Number(card.playback_count) > 0 ? String(card.playback_count) : undefined,
      onlineDate: clean(card.year) !== "" ? clean(card.year) : undefined,
      totalEpisode: undefined,
    });
    void directors;
  }
  return items;
}

function hasMoreOf(data, current) {
  const page = data && typeof data === "object" && data.pagination && typeof data.pagination === "object"
    ? data.pagination : {};
  if (page.has_more !== undefined) return !!page.has_more;
  const total = Number(page.total) || 0;
  const limit = Number(page.limit) || pageSize;
  if (total > 0) return current * limit < total;
  const next = Number(page.next_page) || 0;
  if (next > 0) return next > current;
  return false;
}

// ---------- 播放线路 ----------
// 详情里的 episodes[].token 交给 resolve 接口，返回 line_options：
//   url 以 http 开头   → 直链，直接能播（多数线路，免登录）
//   url 以 resolve:// → 换票，需要匿名会话再 POST 一次
function lineAddress(base, line) {
  const address = clean(line && line.url);
  if (/^https?:\/\//i.test(address)) return address;
  if (address.indexOf("resolve://") !== 0) return "";

  const ticket = address.slice(10);
  if (ticket === "") return "";

  // 换票：先拿匿名会话，再 POST resolve-line
  let cookie = "";
  try {
    const anonymous = host.fetch({
      method: "POST",
      url: base + "/v1/users/anonymous",
      headers: Object.assign({}, signedHeaders("POST", "/v1/users/anonymous"), {
        "Content-Type": "application/json",
      }),
      body: "{}",
      timeoutMs: 15000,
      limit: 256 * 1024,
      followRedirects: true,
      anyStatus: true,
    });
    cookie = cookieOf(anonymous);
  } catch (error) {
    return "";
  }
  if (cookie === "") return "";

  try {
    const path = "/v1/playback/resolve-line";
    const headers = Object.assign({}, signedHeaders("POST", path), {
      "Content-Type": "application/json",
      Cookie: cookie,
    });
    const response = host.fetch({
      method: "POST",
      url: base + path,
      headers: headers,
      body: JSON.stringify({ ticket: ticket }),
      timeoutMs: 15000,
      limit: 512 * 1024,
      followRedirects: true,
      anyStatus: true,
    });
    const text = String(response.body || "");
    if (text.charAt(0) !== "{") return "";
    const data = JSON.parse(text);
    const resolved = data && data.line && typeof data.line === "object" ? clean(data.line.url) : "";
    return /^https?:\/\//i.test(resolved) ? resolved : "";
  } catch (error) {
    return "";
  }
}

// 从响应头取会话 cookie（头值可能是数组）
function cookieOf(response) {
  const headers = (response && (response.headers || response.header)) || null;
  if (headers === null) return "";
  let raw = "";
  if (typeof headers.get === "function") {
    const value = headers.get("Set-Cookie");
    raw = value === null || value === undefined ? "" : String(value);
  } else {
    for (const name of Object.keys(headers)) {
      if (String(name).toLowerCase() === "set-cookie") raw = String(headers[name]);
    }
  }
  if (Object.prototype.toString.call(raw) === "[object Array]") raw = raw.join("; ");
  const matched = /ai_movie_session=([^;,\s]+)/.exec(String(raw));
  return matched ? "ai_movie_session=" + matched[1] : "";
}

// 拉某集的线路列表，返回按优先级排好的地址
function lineAddresses(base, token) {
  const path = "/v1/playback/resolve/" + encodeURIComponent(token);
  const data = apiGet(path);
  const list = data && data.line_options && data.line_options.length >= 0 ? data.line_options : [];

  const direct = [];
  const tickets = [];
  for (const line of list) {
    if (!line || typeof line !== "object") continue;
    const address = clean(line.url);
    const weight = Number(line.preference_weight) || 0;
    if (/^https?:\/\//i.test(address)) {
      direct.push({ url: address, weight: weight, label: clean(line.display_label || line.label) });
    } else if (address.indexOf("resolve://") === 0) {
      tickets.push({ line: line, weight: weight, label: clean(line.display_label || line.label) });
    }
  }
  direct.sort((left, right) => right.weight - left.weight);
  tickets.sort((left, right) => right.weight - left.weight);

  // 返回 {url,label}，label 用于章节 title 的线路分组
  const out = [];
  for (const item of direct) out.push({ url: item.url, label: item.label });
  for (const item of tickets) out.push({ ticket: item.line, label: item.label });

  return out;
}

// 站点分页有边界重叠，且每次请求的排序有微小浮动，
// 所以不能只比「上一页」，要累积记住已出现过的 ID
const overlapPrefix = "seen-";
const overlapKeep = 800;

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

  // 翻回第 1 页时重置，避免旧记录把新内容误删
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
    return categories.map((entry) => ({ id: entry.id, name: entry.name }));
  },

  catalogPage(page, category) {
    const current = Math.max(1, Math.floor(Number(page) || 1));
    if (current > maxPages) return { items: [], hasMore: false };

    const selected = clean(category) || categories[0].id;
    let entry = null;
    for (const candidate of categories) if (candidate.id === selected) entry = candidate;
    if (entry === null) throw new Error(siteName + "没有分类 " + selected);

    const path = "/v1/browse/catalog?kind=" + encodeURIComponent(entry.kind) +
      "&page=" + current + "&limit=" + pageSize;
    const data = apiGet(path);
    const items = dropOverlap(entry.kind, current, cardsOf(data));
    if (items.length === 0) return { items: [], hasMore: false };

    return { items: items, hasMore: hasMoreOf(data, current) };
  },

  search(page, query) {
    const keyword = clean(query);
    const current = Math.max(1, Math.floor(Number(page) || 1));
    if (keyword === "" || current > 200) return { items: [], hasMore: false };

    const path = "/v1/browse/catalog?q=" + encodeURIComponent(keyword) +
      "&page=" + current + "&limit=" + pageSize;
    const data = apiGet(path);
    const items = dropOverlap("kw:" + keyword, current, cardsOf(data));
    if (items.length === 0) return { items: [], hasMore: false };

    return { items: items, hasMore: hasMoreOf(data, current) };
  },

  detail(sourceId) {
    const id = clean(sourceId);
    if (id === "") throw new Error(siteName + "作品 ID 为空");

    const data = apiGet("/v1/catalog/" + encodeURIComponent(id) + "?limit=200");
    const vod = data && typeof data === "object" ? data : {};
    const title = clean(vod.title) || siteName + " " + id;

    const genres = joinList(vod.genres);
    const tags = [];
    const kind = clean(vod.content_kind);
    if (kind !== "") tags.push(kindName(kind));
    for (const genre of genres) if (tags.indexOf(genre) < 0) tags.push(genre);
    const area = clean(vod.area);
    if (area !== "" && tags.indexOf(area) < 0) tags.push(area);

    const episodes = vod.episodes && vod.episodes.length >= 0 ? vod.episodes : [];
    if (episodes.length === 0) throw new Error(siteName + "该作品暂时没有可播放的分集");

    const chapters = [];
    const base = currentSite();
    // 每拉一集线路要一次请求（约 0.5s）。集数多时必须设上限，否则超 60s 超时。
    const MAX_LINE_EXPAND = 6;
    const MAX_LINES = 3;
    let lineCalls = 0;
    for (let index = 0; index < episodes.length; index++) {
      const episode = episodes[index] || {};
      const token = clean(episode.token);
      if (token === "") continue;
      const order = index + 1;
      const name = clean(episode.title) || ("第" + order + "集");

      // 拉这集的线路列表，按「线路名 · 集名」分组。
      // 站点是 9 条不同 CDN 的线路，不是清晰度，所以走章节分组而非 variants。
      let lines = [];
      if (lineCalls < MAX_LINE_EXPAND) {
        lineCalls++;
        try { lines = lineAddresses(base, token); } catch (error) { lines = []; }
        if (lines.length > MAX_LINES) lines = lines.slice(0, MAX_LINES);
      }

      if (lines.length === 0) {
        chapters.push({
          id: host.chapterId(id, String(order)),
          source: host.source,
          title: name,
          currentEpisode: order,
          pageUrl: base + "/v1/playback/resolve/" + encodeURIComponent(token),
          referer: base + "/",
          videoUrl: token,
        });
        continue;
      }

      const multiLine = lines.length > 1;
      for (let li = 0; li < lines.length; li++) {
        const line = lines[li];
        const lineName = clean(line.label) || ("线路" + (li + 1));
        chapters.push({
          id: host.chapterId(id, order + "-" + (li + 1)),
          source: host.source,
          title: multiLine ? (lineName + " \u00b7 " + name) : name,
          currentEpisode: order,
          pageUrl: base + "/v1/playback/resolve/" + encodeURIComponent(token),
          referer: base + "/",
          // 直链直接用；换票线路先存 token，resolveMedia 再换
          videoUrl: line.url ? line.url : token,
        });
      }
    }
    if (chapters.length === 0) throw new Error(siteName + "该作品暂时没有可播放的分集");

    const total = Number(vod.total_episode_count) || chapters.length;
    const progress = clean(vod.episode_progress_text);

    const drama = {
      id: host.dramaId(id),
      source: host.source,
      sourceId: id,
      title: title,
      name: title,
      intro: clean(vod.description) || undefined,
      desc: clean(vod.description) || undefined,
      cover: absolute(vod.poster_url || vod.carousel_url || ""),
      tags: tags.length > 0 ? tags.slice(0, 8) : undefined,
      badge: progress !== "" ? progress : "全" + total + "集",
      totalEpisode: total,
    };

    return { drama: drama, chapters: chapters };
  },

  resolveMedia(task) {
    const chapter = (task && task.chapter) || {};
    const parts = String(chapter.id || "").split(":");
    const sourceId = parts.length >= 2 ? clean(parts[1]) : "";
    if (sourceId === "") throw new Error(siteName + "播放信息无效，请刷新详情");

    const base = currentSite();
    let token = clean(chapter.videoUrl);

    // detail 里已把线路展开进章节，videoUrl 可能直接就是该线路的直链
    if (/^https?:\/\//i.test(token)) {
      return {
        url: token,
        referer: base + "/",
        credentials: { referer: base + "/", origin: base, userAgent: mobileUA },
      };
    }

    // 章节对象里没带 token 时，回详情里按集号找
    if (token === "") {
      const order = Number(chapter.currentEpisode) || 1;
      const data = apiGet("/v1/catalog/" + encodeURIComponent(sourceId) + "?limit=200");
      const episodes = data && data.episodes && data.episodes.length >= 0 ? data.episodes : [];
      const episode = episodes[order - 1];
      if (episode) token = clean(episode.token);
    }
    if (token === "") throw new Error(siteName + "该集暂无可播放地址");

    const addresses = lineAddresses(base, token);
    if (addresses.length === 0) throw new Error(siteName + "该集暂无可用线路");

    // 首选直链；换票线路再换一次
    let picked = "";
    for (const item of addresses) {
      if (item.url) { picked = item.url; break; }
    }
    if (picked === "") {
      for (const item of addresses) {
        if (item.ticket) { picked = lineAddress(base, item.ticket); if (picked !== "") break; }
      }
    }
    if (picked === "") throw new Error(siteName + "该集暂无可用线路");

    // 线路已经在章节 title 里分好组，这里只返回单地址，不再用 variants 承载线路
    return {
      url: picked,
      referer: base + "/",
      credentials: { referer: base + "/", origin: base, userAgent: mobileUA },
    };
  },
};
