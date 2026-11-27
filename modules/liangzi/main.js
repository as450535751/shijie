// 量子资源网 站源模块
// 形态：苹果CMS V10 标准 JSON 接口（/api.php/provide/vod/），无 HTML 解析
// 要点：vod_play_url 用 $$$ 分线路、# 分集；第一条线路常是网盘分享页，必须按 m3u8 特征挑线路
const siteSeeds = ["http://23.224.101.30"];
const siteName = "量子资源";
const stateName = "site";
const baseCacheAge = 6 * 3600 * 1000;
const baseFailCooldown = 20 * 60 * 1000;
const pageSize = 20;
const maxPages = 5000;

const mobileUA =
  "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36";

// 分类直接对应接口的 t 参数
const categories = [
  { id: "t6", name: "动作片", typeId: 6 },
  { id: "t7", name: "喜剧片", typeId: 7 },
  { id: "t8", name: "爱情片", typeId: 8 },
  { id: "t9", name: "科幻片", typeId: 9 },
  { id: "t10", name: "恐怖片", typeId: 10 },
  { id: "t11", name: "剧情片", typeId: 11 },
  { id: "t12", name: "战争片", typeId: 12 },
  { id: "t20", name: "记录片", typeId: 20 },
  { id: "t34", name: "伦理片", typeId: 34 },
  { id: "t45", name: "预告片", typeId: 45 },
  { id: "t13", name: "国产剧", typeId: 13 },
  { id: "t16", name: "欧美剧", typeId: 16 },
  { id: "t15", name: "韩国剧", typeId: 15 },
  { id: "t22", name: "日本剧", typeId: 22 },
  { id: "t14", name: "香港剧", typeId: 14 },
  { id: "t21", name: "台湾剧", typeId: 21 },
  { id: "t23", name: "海外剧", typeId: 23 },
  { id: "t24", name: "泰国剧", typeId: 24 },
  { id: "t25", name: "大陆综艺", typeId: 25 },
  { id: "t26", name: "港台综艺", typeId: 26 },
  { id: "t27", name: "日韩综艺", typeId: 27 },
  { id: "t28", name: "欧美综艺", typeId: 28 },
  { id: "t29", name: "国产动漫", typeId: 29 },
  { id: "t30", name: "日韩动漫", typeId: 30 },
  { id: "t31", name: "欧美动漫", typeId: 31 },
  { id: "t32", name: "港台动漫", typeId: 32 },
  { id: "t33", name: "海外动漫", typeId: 33 },
  { id: "t35", name: "电影解说", typeId: 35 },
  { id: "t46", name: "短剧", typeId: 46 },
  { id: "t52", name: "AI漫剧", typeId: 52 },
  { id: "t37", name: "足球", typeId: 37 },
  { id: "t38", name: "篮球", typeId: 38 },
];

// ---------- 工具 ----------
function clean(text) {
  return String(text === undefined || text === null ? "" : text)
    .replace(/\s+/g, " ")
    .trim();
}

function message(error) {
  const text = error && error.message ? String(error.message) : String(error);
  return text.length > 160 ? text.slice(0, 160) : text;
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

// ---------- 域名 ----------
function usableBase(base) {
  return typeof base === "string" && /^https?:\/\/[a-z0-9][a-z0-9.:-]{2,90}$/i.test(base);
}

function probeBase(base) {
  if (!usableBase(base)) return "";
  try {
    const response = host.fetch({
      url: base + "/api.php/provide/vod/?ac=detail&t=6&pg=1",
      headers: { "User-Agent": mobileUA },
      timeoutMs: 12000,
      limit: 512 * 1024,
      followRedirects: true,
      anyStatus: true,
    });
    if (response.status < 200 || response.status >= 400) return "";
    const text = String(response.body || "");
    if (text.charAt(0) !== "{") return "";
    const data = JSON.parse(text);
    if (!data || !Array.isArray(data.list) || data.list.length === 0) return "";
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

// ---------- 取 JSON ----------
function apiGet(query) {
  const tried = [];
  let lastError = null;
  for (const base of candidateBases()) {
    if (tried.indexOf(base) >= 0) continue;
    tried.push(base);
    try {
      const response = host.fetch({
        url: base + "/api.php/provide/vod/?" + query,
        headers: { "User-Agent": mobileUA, Accept: "application/json" },
        timeoutMs: 20000,
        limit: 4 * 1024 * 1024,
        followRedirects: true,
        anyStatus: true,
      });
      if (response.status < 200 || response.status >= 400) throw new Error("HTTP " + response.status);
      const text = String(response.body || "");
      if (text.charAt(0) !== "{") throw new Error("返回的不是 JSON");
      const data = JSON.parse(text);
      if (!data || typeof data !== "object") throw new Error("JSON 结构异常");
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
function itemsOf(data) {
  const list = Array.isArray(data && data.list) ? data.list : [];
  const items = [];
  const seen = {};
  for (const row of list) {
    if (!row || typeof row !== "object") continue;
    const sourceId = String(row.vod_id || "");
    if (sourceId === "" || seen[sourceId]) continue;
    seen[sourceId] = true;

    const title = clean(row.vod_name) || siteName + " " + sourceId;
    const cover = absolute(row.vod_pic);

    // 备注做角标：HD / 更新至第02集 / 全40集
    const badge = clean(row.vod_remarks);

    // 分类做标签
    const tags = [];
    for (const name of String(row.vod_class || "").split(/[,，]/)) {
      const value = clean(name);
      if (value !== "" && tags.indexOf(value) < 0) tags.push(value);
    }

    items.push({
      id: host.dramaId(sourceId),
      source: host.source,
      sourceId: sourceId,
      title: title,
      name: title,
      cover: cover,
      intro: clean(row.vod_blurb) || undefined,
      tags: tags.length > 0 ? tags.slice(0, 6) : undefined,
      badge: badge !== "" ? badge : undefined,
      totalEpisode: parseTotal(badge),
    });
  }
  return items;
}

// 从备注里解出总集数：全40集 / 更新至第02集 / HD
function parseTotal(badge) {
  const text = clean(badge);
  if (text === "") return undefined;
  const total = /全\s*(\d+)\s*集|共\s*(\d+)\s*集/.exec(text);
  if (total) return Number(total[1] || total[2]);
  const update = /第\s*(\d+)\s*集/.exec(text);
  if (update) return Number(update[1]);
  return undefined;
}

// ---------- 播放地址解析 ----------
// vod_play_url 形如：
//   第01集$https://cdn/share/xxx#第02集$https://cdn/share/yyy$$$第01集$https://cdn/2024/xx/index.m3u8#...
// $$$ 分线路、# 分集、$ 分「集名 / 地址」。
// 注意：第一条线路经常是网盘分享页（HTML，不能直接播），必须按扩展名挑出真正的 m3u8/mp4 线路。
function parsePlayLines(vod) {
  const raw = String((vod && vod.vod_play_url) || "");
  if (raw === "") return [];

  const lines = [];
  const groups = raw.split("$$$");
  for (const group of groups) {
    const episodes = [];
    for (const piece of group.split("#")) {
      const text = String(piece || "");
      if (text === "") continue;
      const cut = text.indexOf("$");
      if (cut < 0) {
        // 没有集名，整段当地址
        const address = clean(text);
        if (/^https?:\/\//i.test(address)) {
          episodes.push({ name: "第" + (episodes.length + 1) + "集", url: address });
        }
        continue;
      }
      const name = clean(text.slice(0, cut));
      const address = clean(text.slice(cut + 1));
      if (!/^https?:\/\//i.test(address)) continue;
      episodes.push({ name: name || ("第" + (episodes.length + 1) + "集"), url: address });
    }
    if (episodes.length === 0) continue;
    lines.push(episodes);
  }
  return lines;
}

// 判断一条线路是不是可直接播放的媒体地址
function playableLine(episodes) {
  if (!episodes || episodes.length === 0) return false;
  let hit = 0;
  for (const episode of episodes) {
    if (/\.(m3u8|mp4|flv|webm)(\?|$)/i.test(episode.url)) hit++;
  }
  // 过半集数是媒体直链才算可用线路
  return hit * 2 >= episodes.length;
}

// 按「可直接播放优先、集数多优先」给线路排序
function rankLines(lines) {
  const ranked = [];
  for (let index = 0; index < lines.length; index++) {
    const episodes = lines[index];
    ranked.push({
      index: index,
      episodes: episodes,
      playable: playableLine(episodes),
      count: episodes.length,
    });
  }
  ranked.sort((left, right) => {
    if (left.playable !== right.playable) return left.playable ? -1 : 1;
    return right.count - left.count;
  });
  return ranked;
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

    const data = apiGet("ac=detail&t=" + entry.typeId + "&pg=" + current);
    const items = itemsOf(data);

    const total = Number(data.total) || 0;
    const limit = Number(data.limit) || pageSize;
    const pageCount = Number(data.pagecount) || 0;

    let hasMore = false;
    if (items.length > 0) {
      if (pageCount > 0) hasMore = current < pageCount;
      else if (total > 0) hasMore = current * limit < total;
      else hasMore = items.length >= limit;
    }

    return { items: items, hasMore: hasMore };
  },

  search(page, query) {
    const keyword = clean(query);
    const current = Math.max(1, Math.floor(Number(page) || 1));
    if (keyword === "" || current > 200) return { items: [], hasMore: false };

    const data = apiGet("ac=detail&wd=" + encodeURIComponent(keyword) + "&pg=" + current);
    const items = itemsOf(data);

    const pageCount = Number(data.pagecount) || 0;
    return { items: items, hasMore: items.length > 0 && (pageCount > 0 ? current < pageCount : items.length >= pageSize) };
  },

  detail(sourceId) {
    const id = clean(sourceId);
    if (id === "") throw new Error(siteName + "作品 ID 为空");

    const data = apiGet("ac=detail&ids=" + encodeURIComponent(id));
    const list = Array.isArray(data.list) ? data.list : [];
    if (list.length === 0) throw new Error(siteName + "找不到该作品");
    const vod = list[0];

    const title = clean(vod.vod_name) || siteName + " " + id;

    const tags = [];
    for (const name of String(vod.vod_class || "").split(/[,，]/)) {
      const value = clean(name);
      if (value !== "" && tags.indexOf(value) < 0) tags.push(value);
    }

    const drama = {
      id: host.dramaId(id),
      source: host.source,
      sourceId: id,
      title: title,
      name: title,
      intro: clean(vod.vod_blurb) || undefined,
      desc: clean(vod.vod_blurb) || undefined,
      cover: absolute(vod.vod_pic),
      tags: tags.length > 0 ? tags.slice(0, 8) : undefined,
      badge: clean(vod.vod_remarks) || undefined,
      totalEpisode: parseTotal(vod.vod_remarks),
    };

    // 分集：把所有线路摊平，chapter key 记录「线路下标 + 集下标」
    const lines = parsePlayLines(vod);
    if (lines.length === 0) throw new Error(siteName + "该作品暂时没有可播放的分集");

    const ranked = rankLines(lines);
    const chapters = [];
    for (const line of ranked) {
      const lineNo = line.index + 1;
      for (let index = 0; index < line.episodes.length; index++) {
        const episode = line.episodes[index];
        chapters.push({
          id: host.chapterId(id, line.index + "-" + index),
          source: host.source,
          title: line.playable && ranked.length === 1
            ? episode.name
            : "线路" + lineNo + " " + episode.name,
          currentEpisode: index + 1,
          pageUrl: episode.url,
          referer: currentSite() + "/",
          videoUrl: episode.url,
        });
      }
    }

    return { drama: drama, chapters: chapters };
  },

  resolveMedia(task) {
    const chapter = (task && task.chapter) || {};
    const parts = String(chapter.id || "").split(":");
    const sourceId = parts.length >= 2 ? clean(parts[1]) : "";
    if (sourceId === "") throw new Error(siteName + "播放信息无效，请刷新详情");

    // 详情里已经把直链放在 chapter.videoUrl，直接用
    let address = clean(chapter.videoUrl);

    if (!/^https?:\/\//i.test(address)) {
      const data = apiGet("ac=detail&ids=" + encodeURIComponent(sourceId));
      const list = Array.isArray(data.list) ? data.list : [];
      if (list.length === 0) throw new Error(siteName + "找不到该作品");

      const lines = parsePlayLines(list[0]);
      const ranked = rankLines(lines);
      if (ranked.length === 0) throw new Error(siteName + "该作品暂时没有可播放的分集");

      const key = parts.length >= 3 ? clean(parts.slice(2).join(":")) : "";
      const matched = /^(\d+)-(\d+)$/.exec(key);
      let episodes = ranked[0].episodes;
      let index = Number(chapter.currentEpisode) - 1;

      if (matched) {
        const lineIndex = Number(matched[1]);
        const epIndex = Number(matched[2]);
        for (const line of ranked) {
          if (line.index === lineIndex) {
            episodes = line.episodes;
            break;
          }
        }
        index = epIndex;
      }

      if (!(index >= 0) || index >= episodes.length) index = 0;
      address = episodes[index].url;
    }

    if (!/^https?:\/\//i.test(address)) throw new Error(siteName + "该集暂无可播放地址");

    // 该站 CDN 不校验 Referer，但带上更稳
    return {
      url: address,
      referer: currentSite() + "/",
      credentials: {
        referer: currentSite() + "/",
        origin: currentSite(),
        userAgent: mobileUA,
      },
    };
  },
};
