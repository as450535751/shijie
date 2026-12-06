// 量子资源网 站源模块
// 形态：苹果CMS V10 标准 JSON 接口（/api.php/provide/vod/），无 HTML 解析
// 要点：
//   1. vod_play_url 用 $$$ 分线路、# 分集，线路名在 vod_play_from 里
//   2. 第一条线路是 /share/ 网页播放页（不是媒体直链），第二条才是 m3u8；两条同序号同文件
//   3. 简介字段被 CMS 反复转义，解码后要清掉残留的实体碎片
const siteSeeds = ["http://23.224.101.30"];
const siteName = "量子资源";
const stateName = "site";
const baseCacheAge = 6 * 3600 * 1000;
const baseFailCooldown = 20 * 60 * 1000;
const pageSize = 20;
const maxPages = 5000;

const mobileUA =
  "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36";

// 分类直接对应接口的 t 参数。group 取自 ac=list 的 type_pid 父子关系：
// 1=电影片 2=连续剧 3=综艺片 4=动漫片 36=体育。综艺(4 项) 与体育(4 项) 不足五项，
// 前者与动漫并组、后者与短剧并组，避免发现页出现两三个短分组。
const categories = [
  { id: "t6", name: "动作片", typeId: 6, group: "电影" },
  { id: "t7", name: "喜剧片", typeId: 7, group: "电影" },
  { id: "t8", name: "爱情片", typeId: 8, group: "电影" },
  { id: "t9", name: "科幻片", typeId: 9, group: "电影" },
  { id: "t10", name: "恐怖片", typeId: 10, group: "电影" },
  { id: "t11", name: "剧情片", typeId: 11, group: "电影" },
  { id: "t12", name: "战争片", typeId: 12, group: "电影" },
  { id: "t20", name: "记录片", typeId: 20, group: "电影" },
  { id: "t34", name: "伦理片", typeId: 34, group: "电影" },
  { id: "t45", name: "预告片", typeId: 45, group: "电影" },
  { id: "t49", name: "动画片", typeId: 49, group: "电影" },
  { id: "t35", name: "电影解说", typeId: 35, group: "电影" },
  { id: "t13", name: "国产剧", typeId: 13, group: "电视剧" },
  { id: "t14", name: "香港剧", typeId: 14, group: "电视剧" },
  { id: "t15", name: "韩国剧", typeId: 15, group: "电视剧" },
  { id: "t16", name: "欧美剧", typeId: 16, group: "电视剧" },
  { id: "t21", name: "台湾剧", typeId: 21, group: "电视剧" },
  { id: "t22", name: "日本剧", typeId: 22, group: "电视剧" },
  { id: "t23", name: "海外剧", typeId: 23, group: "电视剧" },
  { id: "t24", name: "泰国剧", typeId: 24, group: "电视剧" },
  { id: "t25", name: "大陆综艺", typeId: 25, group: "综艺动漫" },
  { id: "t26", name: "港台综艺", typeId: 26, group: "综艺动漫" },
  { id: "t27", name: "日韩综艺", typeId: 27, group: "综艺动漫" },
  { id: "t28", name: "欧美综艺", typeId: 28, group: "综艺动漫" },
  { id: "t29", name: "国产动漫", typeId: 29, group: "综艺动漫" },
  { id: "t30", name: "日韩动漫", typeId: 30, group: "综艺动漫" },
  { id: "t31", name: "欧美动漫", typeId: 31, group: "综艺动漫" },
  { id: "t32", name: "港台动漫", typeId: 32, group: "综艺动漫" },
  { id: "t33", name: "海外动漫", typeId: 33, group: "综艺动漫" },
  { id: "t37", name: "足球", typeId: 37, group: "体育短剧" },
  { id: "t38", name: "篮球", typeId: 38, group: "体育短剧" },
  { id: "t39", name: "网球", typeId: 39, group: "体育短剧" },
  { id: "t40", name: "斯诺克", typeId: 40, group: "体育短剧" },
  { id: "t46", name: "短剧", typeId: 46, group: "体育短剧" },
  { id: "t52", name: "AI漫剧", typeId: 52, group: "体育短剧" },
];

// 线路代号 → 展示名（代号来自 vod_play_from）
const lineNames = {
  lzm3u8: "量子M3U8",
  liangzi: "量子分享",
  lzvod: "量子点播",
  lzshare: "量子分享",
};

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

// 简介截断上限 600 字（宿主详情页上限），超出部分按字切断，不留半个词
function truncate(text, limit) {
  const value = String(text === undefined || text === null ? "" : text);
  if (value.length <= limit) return value;
  const cut = value.slice(0, limit);
  const stop = Math.max(cut.lastIndexOf("\n"), cut.lastIndexOf("。"));
  return (stop > limit * 0.6 ? cut.slice(0, stop + 1) : cut) + "…";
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

// ---------- 文本净化 ----------
// 站点会把 nbsp 转义成 &amp; + 空格 + ; 这种残渣，逐轮解码后统一清掉
const entityMap = {
  nbsp: " ", ensp: " ", emsp: " ", thinsp: " ", shy: "", zwj: "", zwnj: "",
  amp: "&", lt: "<", gt: ">", quot: '"', apos: "'",
  ldquo: "\u201c", rdquo: "\u201d", lsquo: "\u2018", rsquo: "\u2019",
  laquo: "\u00ab", raquo: "\u00bb", hellip: "\u2026", mdash: "\u2014",
  ndash: "\u2013", middot: "\u00b7", bull: "\u2022", permil: "\u2030",
  prime: "\u2032", times: "\u00d7", divide: "\u00f7", plusmn: "\u00b1",
  frac12: "\u00bd", frac14: "\u00bc", frac34: "\u00be", deg: "\u00b0",
  copy: "\u00a9", reg: "\u00ae", yen: "\u00a5", sect: "\u00a7", para: "\u00b6",
  dagger: "\u2020", brvbar: "\u00a6", iexcl: "\u00a1", iquest: "\u00bf",
  larr: "\u2190", rarr: "\u2192", uarr: "\u2191", darr: "\u2193", harr: "\u2194",
  hearts: "\u2665", star: "\u2606", starf: "\u2605", check: "\u2713",
  szlig: "\u00df", eacute: "\u00e9", uuml: "\u00fc", ouml: "\u00f6",
  auml: "\u00e4", ntilde: "\u00f1", ccedil: "\u00e7",
};

function fromCode(code) {
  if (!(code > 0) || code > 0x10ffff) return "";
  if (code === 0x0a || code === 0x0d) return "\n";
  if (code === 0x09) return " ";
  if (code > 0xffff) {
    const value = code - 0x10000;
    return String.fromCharCode(0xd800 + (value >> 10), 0xdc00 + (value & 0x3ff));
  }
  return String.fromCharCode(code);
}

function decodeOnce(text) {
  return text.replace(/&(#[xX][0-9a-fA-F]{1,6}|#\d{1,7}|[a-zA-Z][a-zA-Z0-9]{1,9});/g,
    function (whole, body) {
      if (body.charAt(0) === "#") {
        const hex = body.charAt(1) === "x" || body.charAt(1) === "X";
        const code = parseInt(hex ? body.slice(2) : body.slice(1), hex ? 16 : 10);
        const resolved = fromCode(code);
        return resolved === "" ? whole : resolved;
      }
      const hit = entityMap[body.toLowerCase()];
      return hit === undefined ? whole : hit;
    });
}

function decodeEntities(text) {
  let out = text;
  for (let round = 0; round < 4; round++) {
    const next = decodeOnce(out);
    if (next === out) break;
    out = next;
  }
  return out;
}

function stripTags(text) {
  let out = text.replace(/<script[\s\S]*?<\/script>/gi, " ");
  out = out.replace(/<style[\s\S]*?<\/style>/gi, " ");
  out = out.replace(/<br\s*\/?>/gi, "\n");
  out = out.replace(/<\/(p|div|li|tr|dd|dt|h[1-6]|section|article|blockquote)>/gi, "\n");
  out = out.replace(/<[^>]*>/g, "");
  return out;
}

function scrubJunk(text) {
  let out = text;
  out = out.replace(/&nbsp;?/gi, " ");
  out = out.replace(/&(?:#\d{1,7}|#[xX][0-9a-fA-F]{1,6}|[a-zA-Z][a-zA-Z0-9]{1,9})?;/g, "");
  out = out.replace(/&[ \t\u3000]{0,12};/g, "");
  return out;
}

function normalizeText(text) {
  let out = text.replace(/\r\n?/g, "\n");
  out = out.replace(/[\u00a0\u1680\u2000-\u200b\u2028\u2029\u202f\u205f\u3000\ufeff]/g, " ");
  out = out.replace(/[ \t\f\v]+/g, " ");
  out = out.replace(/ *\n */g, "\n");
  out = out.replace(/\n{3,}/g, "\n\n");
  return out.trim();
}

// 富文本：去标签 → 解码实体 → 清残渣，跑两轮吃掉「先解码再出现标签」的情况
function richText(value) {
  let text = String(value === undefined || value === null ? "" : value);
  if (text === "") return "";
  for (let round = 0; round < 2; round++) {
    text = scrubJunk(decodeEntities(stripTags(text)));
  }
  return normalizeText(text);
}

function plainText(value) {
  return richText(value).replace(/\s*\n+\s*/g, " ");
}

// 标题 / 标签 / 集名：净化后压成一行
function label(value) {
  return clean(plainText(value));
}

function introFull(vod) {
  const content = richText(vod && vod.vod_content);
  if (content.replace(/\s/g, "").length >= 8) return truncate(content, 600);
  return truncate(richText(vod && vod.vod_blurb), 600);
}

function introShort(vod) {
  const blurb = plainText(vod && vod.vod_blurb);
  if (blurb.replace(/\s/g, "").length >= 8) return truncate(blurb, 160);
  return truncate(plainText(vod && vod.vod_content), 160);
}

// 站点评分（vod_score，十分制，0.0 表示未评分）
function scoreOf(vod) {
  const value = Number(vod && vod.vod_score);
  if (!(value > 0)) return undefined;
  return value.toFixed(1);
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
function classTags(vod) {
  const tags = [];
  for (const name of String((vod && vod.vod_class) || "").split(/[,，]/)) {
    const value = label(name);
    if (value !== "" && tags.indexOf(value) < 0) tags.push(value);
  }
  return tags;
}

function itemsOf(data) {
  const list = Array.isArray(data && data.list) ? data.list : [];
  const items = [];
  const seen = {};
  for (const row of list) {
    if (!row || typeof row !== "object") continue;
    const sourceId = String(row.vod_id || "");
    if (sourceId === "" || seen[sourceId]) continue;
    seen[sourceId] = true;

    const title = label(row.vod_name) || siteName + " " + sourceId;
    const cover = absolute(row.vod_pic);
    const badge = label(row.vod_remarks);
    const tags = classTags(row);

    items.push({
      id: host.dramaId(sourceId),
      source: host.source,
      sourceId: sourceId,
      title: title,
      name: title,
      cover: cover,
      intro: introShort(row) || undefined,
      tags: tags.length > 0 ? tags.slice(0, 6) : undefined,
      badge: badge !== "" ? badge : undefined,
      score: scoreOf(row),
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

// ---------- 播放线路 ----------
// vod_play_url 形如：第01集$https://.../share/xxx#第02集$https://.../share/yyy$$$第01集$https://.../index.m3u8#...
// $$$ 分线路、# 分集、$ 分「集名 / 地址」，线路名在与之一一对应的 vod_play_from 里。
const mediaRe = /\.(m3u8|mp4|flv|webm|mkv|mov|ts)(\?|#|$)/i;
const shareRe = /\/share\/[0-9a-zA-Z]{12,}/;

function parsePlayLines(vod) {
  const raw = String((vod && vod.vod_play_url) || "");
  if (raw === "") return [];
  const froms = String((vod && vod.vod_play_from) || "").split("$$$");
  const groups = raw.split("$$$");
  const lines = [];

  for (let groupIndex = 0; groupIndex < groups.length; groupIndex++) {
    const episodes = [];
    for (const piece of String(groups[groupIndex] || "").split("#")) {
      const text = String(piece || "");
      if (text === "") continue;
      const cut = text.indexOf("$");
      const name = cut < 0 ? "" : label(text.slice(0, cut));
      const address = cut < 0 ? text.trim() : text.slice(cut + 1).trim();
      if (!/^https?:\/\//i.test(address)) continue;
      episodes.push({ name: name || "第" + (episodes.length + 1) + "集", url: address });
    }
    if (episodes.length === 0) continue;
    lines.push({
      index: groupIndex,
      token: label(froms[groupIndex] || ""),
      episodes: episodes,
      kind: "other",
    });
  }
  return lines;
}

// 线路类型：直接可播 / 分享页（需二次解析）/ 其它
function lineKind(episodes) {
  let media = 0;
  let share = 0;
  for (const episode of episodes) {
    if (mediaRe.test(episode.url)) media++;
    else if (shareRe.test(episode.url)) share++;
  }
  if (media * 2 >= episodes.length) return "direct";
  if (share * 2 >= episodes.length) return "share";
  return "other";
}

function lineLabel(line) {
  const key = String(line.token || "").toLowerCase();
  if (lineNames[key]) return lineNames[key];
  const base = line.kind === "direct" ? "M3U8" : line.kind === "share" ? "分享" : "线路" + (line.index + 1);
  if (key === "" || key === "no" || key === "http" || key === "m3u8") return base;
  return base + " " + key.toUpperCase();
}

// 组装可播线路表：分享线路按序号对到直链线路（站点两条线路同序号同文件）
function playableLines(vod) {
  const lines = parsePlayLines(vod);
  for (const line of lines) line.kind = lineKind(line.episodes);

  const direct = [];
  for (const line of lines) if (line.kind === "direct") direct.push(line);

  const live = [];
  for (const line of lines) {
    if (line.kind === "direct") {
      live.push(line);
      continue;
    }
    if (line.kind !== "share") continue;
    let twin = null;
    for (const candidate of direct) {
      if (candidate.episodes.length === line.episodes.length) {
        twin = candidate;
        break;
      }
    }
    if (!twin) continue;
    line.twin = twin;
    live.push(line);
  }

  // 一个都认不出来时退回原顺序，至少保证有分集可播
  if (live.length === 0) {
    for (const line of lines) {
      line.kind = "direct";
      live.push(line);
    }
  }

  live.sort((left, right) => {
    const rankLeft = left.kind === "direct" ? 0 : 1;
    const rankRight = right.kind === "direct" ? 0 : 1;
    if (rankLeft !== rankRight) return rankLeft - rankRight;
    return left.index - right.index;
  });

  const used = {};
  for (const line of live) {
    let name = lineLabel(line);
    if (used[name]) name = name + " " + (line.index + 1);
    used[name] = true;
    line.name = name;
  }

  if (live.length > 0) return { lines: live, primary: live[0], grouped: live.length >= 2 };
  return { lines: [], primary: null, grouped: false };
}

function poolOf(line) {
  if (!line) return [];
  if (line.kind === "direct") return line.episodes;
  return line.twin && line.twin.episodes.length > 0 ? line.twin.episodes : line.episodes;
}

// ---------- 清晰度 ----------
// 站点的 index.m3u8 是 master（#EXT-X-STREAM-INF + RESOLUTION）。
// 多个码率 = 同一集的清晰度，走 variants；只有一个码率时只标 quality，不造 variants。
function heightOfAttributes(attributes) {
  const resolution = /RESOLUTION=(\d+)x(\d+)/i.exec(String(attributes || ""));
  if (resolution) {
    const height = Number(resolution[2]);
    if (height >= 144 && height <= 4320) return height;
  }
  return 0;
}

function qualityLabelOf(height) {
  if (height >= 2160) return "4K";
  if (height >= 1440) return "1440P";
  if (height >= 1080) return "1080P";
  if (height >= 720) return "720P";
  if (height >= 480) return "480P";
  return height > 0 ? height + "P" : "";
}

function playlistOf(address, referer, credentials) {
  try {
    const got = host.fetchPlaylist({ url: address, referer: referer, credentials: credentials });
    return got && typeof got.playlist === "string" ? got.playlist : "";
  } catch (error) {
    return "";
  }
}

// master → [{ url, quality, qualityLabel }]；普通清单或抓不到时返回 []
function variantsOf(masterAddress, referer, credentials) {
  const text = playlistOf(masterAddress, referer, credentials);
  if (text === "" || text.indexOf("#EXT-X-STREAM-INF") < 0) return [];

  const lines = text.split(/\r?\n/);
  const base = String(masterAddress).replace(/[?#].*$/, "").replace(/\/[^/]*$/, "/");
  const variants = [];
  let attributes = "";
  for (const raw of lines) {
    const line = raw.trim();
    if (line === "") continue;
    if (line.indexOf("#EXT-X-STREAM-INF") === 0) {
      attributes = line;
      continue;
    }
    if (line.charAt(0) === "#" || attributes === "") continue;
    const target = /^https?:\/\//i.test(line) ? line : base + line;
    const height = heightOfAttributes(attributes);
    variants.push({ url: target, quality: height, qualityLabel: qualityLabelOf(height) });
    attributes = "";
  }
  return variants;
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
    return {
      items: items,
      hasMore: items.length > 0 && (pageCount > 0 ? current < pageCount : items.length >= pageSize),
    };
  },

  detail(sourceId) {
    const id = clean(sourceId);
    if (id === "") throw new Error(siteName + "作品 ID 为空");

    const data = apiGet("ac=detail&ids=" + encodeURIComponent(id));
    const list = Array.isArray(data.list) ? data.list : [];
    if (list.length === 0) throw new Error(siteName + "找不到该作品");
    const vod = list[0];

    const title = label(vod.vod_name) || siteName + " " + id;
    const tags = classTags(vod);
    const intro = introFull(vod);
    const site = currentSite();

    const drama = {
      id: host.dramaId(id),
      source: host.source,
      sourceId: id,
      title: title,
      name: title,
      intro: intro || undefined,
      desc: intro || undefined,
      cover: absolute(vod.vod_pic),
      tags: tags.length > 0 ? tags.slice(0, 8) : undefined,
      badge: label(vod.vod_remarks) || undefined,
      score: scoreOf(vod),
      totalEpisode: parseTotal(vod.vod_remarks),
    };

    const built = playableLines(vod);
    if (built.lines.length === 0) throw new Error(siteName + "该作品暂时没有可播放的分集");

    // 分集线路：线路名放进 title 开头，用「 · 」分隔（宿主按这个分隔符分组选集面板）
    const chapters = [];
    for (const line of built.lines) {
      const pool = poolOf(line);
      for (let episodeIndex = 0; episodeIndex < line.episodes.length; episodeIndex++) {
        const episode = line.episodes[episodeIndex];
        const twin = pool[episodeIndex];
        const address = twin && /^https?:\/\//i.test(twin.url) ? twin.url : episode.url;
        chapters.push({
          id: host.chapterId(id, line.index + "-" + episodeIndex),
          source: host.source,
          title: built.grouped ? line.name + " · " + episode.name : episode.name,
          currentEpisode: episodeIndex + 1,
          pageUrl: address,
          referer: site + "/",
          videoUrl: address,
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

    const site = currentSite();
    let address = clean(chapter.videoUrl);

    // 分享页地址：抓播放页里的 var main 拿到直链
    if (shareRe.test(address)) {
      try {
        const page = host.fetch({
          url: address,
          headers: { "User-Agent": mobileUA },
          timeoutMs: 12000,
          limit: 256 * 1024,
          followRedirects: true,
          anyStatus: true,
        });
        const hit = /var\s+main\s*=\s*["']([^"']+)["']/.exec(String(page.body || ""));
        if (hit) {
          const target = /^https?:\/\//i.test(hit[1]) ? hit[1] : host.resolveUrl(address, hit[1]);
          if (/^https?:\/\//i.test(target)) address = target;
        }
      } catch (error) {
        host.log(siteName + "分享页解析失败：" + message(error));
      }
    }

    if (!/^https?:\/\//i.test(address) || shareRe.test(address)) {
      const data = apiGet("ac=detail&ids=" + encodeURIComponent(sourceId));
      const list = Array.isArray(data.list) ? data.list : [];
      if (list.length === 0) throw new Error(siteName + "找不到该作品");

      const built = playableLines(list[0]);
      if (built.lines.length === 0) throw new Error(siteName + "该作品暂时没有可播放的分集");

      const key = parts.length >= 3 ? clean(parts.slice(2).join(":")) : "";
      const matched = /^(\d+)-(\d+)$/.exec(key);
      let target = built.primary;
      let index = Number(chapter.currentEpisode) - 1;

      if (matched) {
        for (const line of built.lines) {
          if (line.index === Number(matched[1])) {
            target = line;
            break;
          }
        }
        index = Number(matched[2]);
      }

      const pool = poolOf(target);
      if (!(index >= 0) || index >= pool.length) index = 0;
      address = pool.length > 0 ? pool[index].url : "";
    }

    if (!/^https?:\/\//i.test(address)) throw new Error(siteName + "该集暂无可播放地址");

    const referer = site + "/";
    const credentials = {
      referer: referer,
      origin: site,
      userAgent: mobileUA,
    };
    const media = { url: address, referer: referer, credentials: credentials };

    // 只有 m3u8 才可能有 master；抓不到清单时原样交出地址，别让播放失败
    if (/\.m3u8(\?|$)/i.test(address)) {
      const variants = variantsOf(address, referer, credentials);
      if (variants.length > 1) {
        variants.sort((left, right) => right.quality - left.quality);
        media.url = variants[0].url;
        media.quality = variants[0].quality;
        media.variants = variants;
      } else if (variants.length === 1) {
        media.url = variants[0].url;
        media.quality = variants[0].quality;
      }
    }

    return media;
  },
};
