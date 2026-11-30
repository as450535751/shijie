// 哔哩哔哩 站源模块
"use strict";

const siteName = "哔哩哔哩";

const desktopUA =
  "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
  "(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36";

const REFERER = "https://www.bilibili.com/";
const PUBLISH_REFERER = "https://www.bilibili.com/";

// qn（清晰度代码）→ 画面高度
const QN_HEIGHT = {
  127: 4320, 126: 2160, 125: 2160, 120: 2160, 116: 1080, 112: 1080,
  80: 1080, 74: 720, 64: 720, 32: 480, 16: 360, 6: 240,
};

const QN_LABEL = {
  127: "8K", 126: "杜比视界", 125: "HDR", 120: "4K", 116: "1080P60",
  112: "1080P+", 80: "1080P", 74: "720P60", 64: "720P", 32: "480P",
  16: "360P", 6: "240P",
};

// 纯 JS raw-deflate 解压（puff 算法精简版），goja 里没有 zlib
// 只处理 B站弹幕这种 raw deflate：无 zlib header、无 gzip 封装

const LEN_BASE = [3,4,5,6,7,8,9,10,11,13,15,17,19,23,27,31,35,43,51,59,67,83,99,115,131,163,195,227,258];
const LEN_EXTRA = [0,0,0,0,0,0,0,0,1,1,1,1,2,2,2,2,3,3,3,3,4,4,4,4,5,5,5,5,0];
const DIST_BASE = [1,2,3,4,5,7,9,13,17,25,33,49,65,97,129,193,257,385,513,769,1025,1537,2049,3073,4097,6145,8193,12289,16385,24577];
const DIST_EXTRA = [0,0,0,0,1,1,2,2,3,3,4,4,5,5,6,6,7,7,8,8,9,9,10,10,11,11,12,12,13,13];
const CL_ORDER = [16,17,18,0,8,7,9,6,10,5,11,4,12,3,13,2,14,1,15];

function buildHuffman(lengths) {
  const counts = new Array(16).fill(0);
  for (const len of lengths) counts[len]++;
  counts[0] = 0;
  const offs = new Array(16).fill(0);
  let sum = 0;
  for (let i = 1; i < 16; i++) {
    offs[i] = sum;
    sum += counts[i];
  }
  const symbols = new Array(lengths.length).fill(0);
  for (let sym = 0; sym < lengths.length; sym++) {
    const len = lengths[sym];
    if (len !== 0) symbols[offs[len]++] = sym;
  }
  return { counts: counts, symbols: symbols };
}

function inflateRaw(input) {
  const data = input instanceof Uint8Array ? input : new Uint8Array(input);
  let pos = 0;
  let bitbuf = 0;
  let bitcnt = 0;
  const out = [];
  let outLen = 0;

  function need(n) {
    while (bitcnt < n) {
      if (pos >= data.length) return;
      bitbuf |= data[pos++] << bitcnt;
      bitcnt += 8;
    }
  }
  function bits(n) {
    if (n === 0) return 0;
    need(n);
    const val = bitbuf & ((1 << n) - 1);
    bitbuf >>>= n;
    bitcnt -= n;
    return val;
  }

  function decode(huff) {
    let code = 0;
    let first = 0;
    let index = 0;
    for (let len = 1; len < 16; len++) {
      code |= bits(1);
      const count = huff.counts[len];
      if (code - count < first) {
        return huff.symbols[index + (code - first)];
      }
      index += count;
      first += count;
      first <<= 1;
      code <<= 1;
    }
    return -1;
  }

  const fixedLit = (function () {
    const lengths = new Array(288);
    for (let i = 0; i < 144; i++) lengths[i] = 8;
    for (let i = 144; i < 256; i++) lengths[i] = 9;
    for (let i = 256; i < 280; i++) lengths[i] = 7;
    for (let i = 280; i < 288; i++) lengths[i] = 8;
    return buildHuffman(lengths);
  })();
  const fixedDist = (function () {
    const lengths = new Array(30).fill(5);
    return buildHuffman(lengths);
  })();

  let last = 0;
  while (last === 0) {
    last = bits(1);
    const type = bits(2);

    if (type === 0) {
      // 未压缩块
      bitbuf >>>= bitcnt & 7;
      bitcnt -= bitcnt & 7;
      const len = bits(16);
      bits(16);
      for (let i = 0; i < len; i++) {
        if (bitcnt >= 8) {
          out[outLen++] = bitbuf & 0xff;
          bitbuf >>>= 8;
          bitcnt -= 8;
        } else {
          bitcnt = 0;
          bitbuf = 0;
          out[outLen++] = data[pos++];
        }
      }
      continue;
    }

    let lit, dist;
    if (type === 1) {
      lit = fixedLit;
      dist = fixedDist;
    } else if (type === 2) {
      const hlit = bits(5) + 257;
      const hdist = bits(5) + 1;
      const hclen = bits(4) + 4;
      const clLens = new Array(19).fill(0);
      for (let i = 0; i < hclen; i++) clLens[CL_ORDER[i]] = bits(3);
      const clHuff = buildHuffman(clLens);

      const lengths = new Array(hlit + hdist).fill(0);
      let i = 0;
      while (i < hlit + hdist) {
        const sym = decode(clHuff);
        if (sym < 0) return out;
        if (sym < 16) {
          lengths[i++] = sym;
        } else if (sym === 16) {
          const prev = lengths[i - 1];
          let rep = 3 + bits(2);
          while (rep-- > 0) lengths[i++] = prev;
        } else if (sym === 17) {
          let rep = 3 + bits(3);
          while (rep-- > 0) lengths[i++] = 0;
        } else {
          let rep = 11 + bits(7);
          while (rep-- > 0) lengths[i++] = 0;
        }
      }
      lit = buildHuffman(lengths.slice(0, hlit));
      dist = buildHuffman(lengths.slice(hlit));
    } else {
      return out;
    }

    while (true) {
      const sym = decode(lit);
      if (sym < 0) return out;
      if (sym < 256) {
        out[outLen++] = sym;
      } else if (sym === 256) {
        break;
      } else {
        const li = sym - 257;
        if (li >= LEN_BASE.length) return out;
        const length = LEN_BASE[li] + bits(LEN_EXTRA[li]);
        const di = decode(dist);
        if (di < 0 || di >= DIST_BASE.length) return out;
        const distance = DIST_BASE[di] + bits(DIST_EXTRA[di]);
        const start = outLen - distance;
        for (let k = 0; k < length; k++) {
          out[outLen] = out[start + k];
          outLen++;
        }
      }
    }
  }
  return out;
}

function bytesToUtf8(bytes) {
  let out = "";
  for (let i = 0; i < bytes.length; i++) {
    const b = bytes[i];
    if (b < 0x80) {
      out += String.fromCharCode(b);
    } else if (b >= 0xc0 && b < 0xe0) {
      out += String.fromCharCode(((b & 0x1f) << 6) | (bytes[i + 1] & 0x3f));
      i += 1;
    } else if (b >= 0xe0 && b < 0xf0) {
      out += String.fromCharCode(((b & 0x0f) << 12) | ((bytes[i + 1] & 0x3f) << 6) | (bytes[i + 2] & 0x3f));
      i += 2;
    } else if (b >= 0xf0) {
      const cp = ((b & 0x07) << 18) | ((bytes[i + 1] & 0x3f) << 12) | ((bytes[i + 2] & 0x3f) << 6) | (bytes[i + 3] & 0x3f);
      const v = cp - 0x10000;
      out += String.fromCharCode(0xd800 + (v >> 10), 0xdc00 + (v & 0x3ff));
      i += 3;
    }
  }
  return out;
}

function inflateRawToText(input) {
  return bytesToUtf8(inflateRaw(input));
}



// ===================== 工具 =====================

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
  } catch (error) {
    return {};
  }
}

function writeState(name, value) {
  host.saveState(name, JSON.stringify(value));
}

// B站图片多为 http，Android 9+ 默认禁止明文，统一转 https
function toHttps(address) {
  const value = String(address === null || address === undefined ? "" : address).trim();
  if (value === "") return "";
  if (value.indexOf("//") === 0) return "https:" + value;
  return value.replace(/^http:\/\//i, "https://");
}

function formatDuration(seconds) {
  const total = Math.max(0, Math.round(Number(seconds) || 0));
  const h = Math.floor(total / 3600);
  const m = Math.floor((total % 3600) / 60);
  const s = total % 60;
  const pad = (n) => (n < 10 ? "0" + n : String(n));
  return h > 0 ? h + ":" + pad(m) + ":" + pad(s) : m + ":" + pad(s);
}

// 从响应头里取指定 cookie 值（headers 的值是数组）
function pickSetCookie(headers, name) {
  if (!headers) return "";
  let raw = headers["Set-Cookie"] || headers["set-cookie"] || [];
  if (!Array.isArray(raw)) raw = [raw];
  for (const item of raw) {
    const text = String(item || "");
    const match = new RegExp("(?:^|;\\s*)" + name + "=([^;]+)").exec(text);
    if (match) return match[1];
  }
  return "";
}

function cookieHeader() {
  const state = readState("session");
  const parts = [];
  if (state.buvid3) parts.push("buvid3=" + state.buvid3);
  if (state.buvid4) parts.push("buvid4=" + state.buvid4);
  if (state.sessdata) parts.push("SESSDATA=" + state.sessdata);
  if (state.bili_jct) parts.push("bili_jct=" + state.bili_jct);
  return parts.join("; ");
}

// 搜索接口要 buvid3，先从首页拿一次并缓存 7 天
function ensureBuvid3() {
  const state = readState("session");
  if (state.buvid3 && state.buvid3At && Date.now() - state.buvid3At < 7 * 86400000) {
    return state.buvid3;
  }
  let buvid3 = "";
  let buvid4 = "";
  try {
    const response = host.fetch({
      url: "https://www.bilibili.com/",
      headers: { "User-Agent": desktopUA, Accept: "text/html,*/*;q=0.8" },
      timeoutMs: 15000,
      limit: 2 * 1024 * 1024,
      followRedirects: true,
      anyStatus: true,
    });
    buvid3 = pickSetCookie(response.headers, "buvid3");
    buvid4 = pickSetCookie(response.headers, "buvid4");
  } catch (error) {
    return "";
  }
  if (buvid3 === "") return "";
  host.exclusive(() => {
    const current = readState("session");
    current.buvid3 = buvid3;
    if (buvid4 !== "") current.buvid4 = buvid4;
    current.buvid3At = Date.now();
    writeState("session", current);
  });
  return buvid3;
}

function apiGet(url, timeoutMs) {
  ensureBuvid3();
  const headers = {
    "User-Agent": desktopUA,
    Accept: "application/json, text/plain, */*",
    Referer: REFERER,
  };
  const cookie = cookieHeader();
  if (cookie !== "") headers.Cookie = cookie;

  const response = host.fetch({
    url: url,
    headers: headers,
    timeoutMs: timeoutMs || 18000,
    limit: 8 * 1024 * 1024,
    followRedirects: true,
    anyStatus: true,
  });
  const body = String(response.body || "").replace(/^\uFEFF/, "");
  if (body === "") throw new Error(siteName + "接口没有返回内容，稍后重试");
  let data;
  try {
    data = JSON.parse(body);
  } catch (error) {
    throw new Error(siteName + "接口返回的不是有效数据");
  }
  if (Number(data.code) !== 0) {
    const message = clean(data.message) || "接口返回错误";
    if (Number(data.code) === -352 || Number(data.code) === -412) {
      throw new Error(siteName + "请求被风控拦截，稍后再试或先登录");
    }
    throw new Error(siteName + message);
  }
  return data;
}

// ===================== 分类 =====================

// 分类表：[id, 显示名, rid]。rid=-1 表示走热门接口（可翻页），其余走排行榜分区。
// rid 已实测：13(番剧)/202(资讯)/71(综艺) 返回 -400，故不列。
const CATEGORY_DEFS = [
  ["hot", "热门", -1],
  ["rank", "综合排行", 0],
  ["rank-anime", "动画", 1],
  ["rank-guochuang", "国创", 168],
  ["rank-music", "音乐", 3],
  ["rank-dance", "舞蹈", 129],
  ["rank-game", "游戏", 4],
  ["rank-knowledge", "知识", 36],
  ["rank-tech", "科技", 188],
  ["rank-sports", "运动", 234],
  ["rank-car", "汽车", 223],
  ["rank-life", "生活", 160],
  ["rank-food", "美食", 211],
  ["rank-animal", "动物", 217],
  ["rank-kichiku", "鬼畜", 119],
  ["rank-fashion", "时尚", 155],
  ["rank-ent", "娱乐", 5],
  ["rank-cinecism", "影视", 181],
  ["rank-movie", "电影", 23],
  ["rank-tv", "电视剧", 11],
  ["rank-documentary", "纪录片", 177],
];

function categoryDef(id) {
  for (const def of CATEGORY_DEFS) {
    if (def[0] === id) return def;
  }
  return null;
}

const SEASON_CATEGORIES = [
  ["season-anime", "番剧更新", 1],
  ["season-china", "国创新番", 4],
];

function categories() {
  return [
    ...SEASON_CATEGORIES.map(def => ({ id: def[0], name: def[1], group: "番剧／动漫" })),
    ...CATEGORY_DEFS.map(def => ({
      id: def[0], name: def[1],
      group: def[0] === "hot" ? "推荐" :
        def[0] === "rank-anime" || def[0] === "rank-guochuang" ? "番剧／动漫" : "排行榜",
    })),
  ];
}

function seasonCatalog(page, def) {
  const key = "timeline:" + def[2];
  const cached = page > 1 ? host.cacheGet(key) : null;
  const result = cached ? JSON.parse(String(cached))
    : apiGet("https://api.bilibili.com/pgc/web/timeline?types=" + def[2] + "&before=6&after=6", 15000);
  if (!cached) host.cacheSet(key, JSON.stringify(result), 10 * 60 * 1000);
  const seen = new Set();
  const days = Array.isArray(result.result) ? result.result : [];
  const items = [];
  for (const day of days.slice().reverse()) {
    for (const entry of day.episodes || []) {
      const id = String(entry.season_id || "");
      if (!id || !entry.published || seen.has(id)) continue;
      seen.add(id);
      items.push({
        id: host.dramaId("ss:" + id), source: host.source, sourceId: "ss:" + id,
        title: clean(entry.title), cover: toHttps(entry.cover),
        badge: clean(entry.pub_index), category: def[1],
      });
    }
  }
  const end = page * 20;
  return { items: items.slice(end - 20, end), hasMore: end < items.length };
}

function seasonDetail(id) {
  const info = apiGet("https://api.bilibili.com/pgc/view/web/season?season_id=" + id, 18000).result || {};
  const sourceId = "ss:" + id;
  const chapters = [];
  for (const episode of info.episodes || []) {
    const episodeId = String(episode.id || "");
    if (!episodeId || !episode.cid) continue;
    chapters.push({
      id: host.chapterId(sourceId, "ep_" + episodeId),
      source: host.source, title: clean(episode.long_title || episode.title),
      currentEpisode: chapters.length + 1,
      videoUrl: String(episode.aid || 0) + "|" + episode.cid + "|" + episodeId,
      referer: REFERER,
    });
  }
  return {
    drama: { title: clean(info.title), description: clean(info.evaluate), cover: toHttps(info.cover),
      category: clean(info.season_type_name || "番剧"), totalEpisode: chapters.length, sourceId: sourceId },
    chapters: chapters,
  };
}

// ===================== 列表 =====================

function videoItemOf(entry) {
  const bvid = String(entry.bvid || entry.bv_id || "").trim();
  if (bvid === "") return null;
  const title = clean(entry.title);
  if (title === "") return null;

  const item = {
    nativeId: bvid,
    title: title,
    cover: toHttps(entry.pic),
    description: truncate(clean(entry.desc || entry.description || ""), 900),
  };
  const owner = entry.owner && entry.owner.name;
  if (owner) item.subtitle = clean(owner);
  if (entry.duration) item.badge = formatDuration(entry.duration);
  return item;
}

function catalogPage(page, category) {
  const current = Math.max(1, Number(page) || 1);
  const id = String(category === null || category === undefined ? "" : category).trim();

  const season = SEASON_CATEGORIES.find(def => def[0] === id);
  if (season) return seasonCatalog(current, season);
  const def = categoryDef(id) || CATEGORY_DEFS[0];
  const categoryName = def[1];
  const rid = def[2];
  const url = rid < 0
    ? "https://api.bilibili.com/x/web-interface/popular?ps=20&pn=" + current
    : "https://api.bilibili.com/x/web-interface/ranking/v2?rid=" + rid + "&type=all";

  let data;
  try {
    if (rid < 0) {
      data = apiGet(url, 20000);
    } else {
      const key = "ranking:" + rid;
      const cached = current > 1 ? host.cacheGet(key) : null;
      data = cached ? JSON.parse(String(cached)) : apiGet(url, 20000);
      if (!cached) host.cacheSet(key, JSON.stringify(data), 10 * 60 * 1000);
    }
  } catch (error) {
    // 单个分类失败（风控等）不要整页报错，给空列表 + 提示
    return { items: [], hasMore: false, warning: categoryName + "加载失败：" + error.message };
  }
  const payload = data.data || {};
  const list = payload.list || payload.archives || [];
  const start = (current - 1) * 20;
  const entries = rid < 0 ? list : list.slice(start, start + 20);

  const items = [];
  for (const entry of entries) {
    const item = videoItemOf(entry);
    if (item === null) continue;
    items.push({
      id: host.dramaId(item.nativeId),
      source: host.source,
      sourceId: item.nativeId,
      title: item.title,
      cover: item.cover || "",
      badge: item.badge || "",
      description: item.description,
      categoryName: categoryName,
      category: categoryName,
    });
  }

  const hasMore = rid < 0
    ? payload.no_more !== true && list.length >= 20
    : start + entries.length < list.length && entries.length > 0;
  return { items: items, hasMore: hasMore };
}

// ===================== 详情 =====================

function viewOf(bvid) {
  const data = apiGet("https://api.bilibili.com/x/web-interface/view?bvid=" + encodeURIComponent(bvid), 20000);
  return data.data || {};
}

function detail(sourceId) {
  const bvid = String(sourceId === null || sourceId === undefined ? "" : sourceId).trim();
  if (bvid === "") throw new Error(siteName + "视频标识无效，请刷新列表后重试");

  if (/^ss:\d+$/.test(bvid)) return seasonDetail(bvid.slice(3));
  const info = viewOf(bvid);
  if (!info.aid) throw new Error(siteName + "没有找到这个视频，可能已下架");

  const drama = {
    title: clean(info.title) || bvid,
    cover: toHttps(info.pic),
    description: truncate(clean(info.desc || (info.desc_v2 || []).map(part => part.raw_text || "").join("")), 900),
    score: "",
    categoryName: clean((info.tname || "")),
    tags: [],
    sourceId: bvid,
  };
  if (info.owner && info.owner.name) drama.tags.push(clean(info.owner.name));
  if (info.tname) drama.tags.push(clean(info.tname));
  if (info.pubdate) drama.onlineDate = new Date(Number(info.pubdate) * 1000).toISOString().slice(0, 10);

  const pages = Array.isArray(info.pages) && info.pages.length > 0
    ? info.pages
    : [{ cid: info.cid, part: info.title, duration: info.duration }];

  const chapters = [];
  for (let i = 0; i < pages.length; i++) {
    const pageInfo = pages[i];
    const cid = String(pageInfo.cid || "").trim();
    if (cid === "") continue;
    const label = pages.length > 1
      ? (clean(pageInfo.part) || "P" + (i + 1))
      : (clean(info.title) || "正片");
    chapters.push({
      // aid|cid：播放时用它俩调 playurl，弹幕用 cid
      videoUrl: String(info.aid) + "|" + cid,
      // key 里带 cid：chapter.videoUrl 在部分链路会丢，但 id 一定保留
      key: String(i) + "_" + cid,
      title: label,
      duration: pageInfo.duration,
    });
  }
  if (chapters.length === 0) throw new Error(siteName + "该视频没有可播放的分集");

  const out = [];
  for (const chapter of chapters) {
    out.push({
      id: host.chapterId(bvid, chapter.key),
      source: host.source,
      title: chapter.title,
      currentEpisode: (parseInt(chapter.key, 10) || 0) + 1,
      videoUrl: chapter.videoUrl,
      referer: REFERER,
    });
  }
  drama.totalEpisode = out.length;
  return { drama: drama, chapters: out };
}

// ===================== 播放 =====================

function playUrlOf(aid, cid, qn, episodeId) {
  if (episodeId) {
    const result = apiGet("https://api.bilibili.com/pgc/player/web/playurl?ep_id=" +
      encodeURIComponent(episodeId) + "&cid=" + encodeURIComponent(cid) + "&qn=" + qn + "&fnval=1", 18000);
    return { data: result.result || result.data || {} };
  }
  const url =
    "https://api.bilibili.com/x/player/playurl?avid=" + encodeURIComponent(aid) +
    "&cid=" + encodeURIComponent(cid) +
    "&qn=" + qn + "&fnver=0&fnval=1&fourk=1";
  return apiGet(url, 18000);
}

function resolveMedia(task) {
  const chapter = (task && task.chapter) || {};
  const payload = String(chapter.videoUrl || "");
  const parts = payload.split("|");
  const aid = String(parts[0] || "").trim();
  const cid = String(parts[1] || "").trim();
  if (aid === "" || cid === "") throw new Error(siteName + "该集播放信息缺失，换一集试试");

  // 先请求最高档，拿 accept_quality 列表
  const episodeId = parts[2] || "";
  const first = playUrlOf(aid, cid, 127, episodeId);
  const payload1 = first.data || {};
  const qualities = Array.isArray(payload1.accept_quality) ? payload1.accept_quality : [];

  const variants = [];
  const seen = {};
  const candidates = qualities.length > 0 ? qualities.slice(0, 6) : [Number(payload1.quality) || 64];

  for (const qn of candidates) {
    let data = null;
    if (Number(qn) === Number(payload1.quality)) {
      data = payload1;
    } else {
      try {
        data = playUrlOf(aid, cid, qn, episodeId).data || {};
      } catch (error) {
        continue;
      }
    }
    const durl = data.durl || [];
    if (durl.length === 0) continue;
    const address = String(durl[0].url || "").trim();
    if (address === "" || seen[address]) continue;
    seen[address] = true;

    const quality = QN_HEIGHT[Number(data.quality)] || QN_HEIGHT[Number(qn)] || 0;
    variants.push({ url: address, referer: REFERER, quality: quality });
  }

  if (variants.length === 0) {
    // durl 为空说明是 DASH 或需要登录，退回 dash 的视频流
    const dash = payload1.dash || {};
    const videos = Array.isArray(dash.video) ? dash.video : [];
    if (videos.length > 0) {
      for (const video of videos) {
        const address = String(video.baseUrl || (video.base_url || "")).trim();
        if (address === "") continue;
        variants.push({ url: address, referer: REFERER, quality: QN_HEIGHT[Number(video.id)] || 0 });
      }
    }
  }

  if (variants.length === 0) throw new Error(siteName + "该集没有取到播放地址，换一集试试");

  variants.sort((a, b) => b.quality - a.quality);
  return Object.assign({}, variants[0], { variants: variants });
}

// ===================== 搜索 =====================

function search(page, query) {
  const keyword = String(query === null || query === undefined ? "" : query).trim();
  if (keyword === "") return { items: [], hasMore: false };

  // 前缀覆盖用户在定制面板选择的默认搜索类型。
  const prefs = readState("preferences");
  let type = Object.values(SEARCH_TYPES).includes(prefs.searchType) ? prefs.searchType : "video";
  let word = keyword;
  const head = keyword.slice(0, 1);
  if (head === "@") { type = "bili_user"; word = keyword.slice(1); }
  else if (head === "#" || head === "＃") { type = "article"; word = keyword.slice(1); }
  else if (head === "%") { type = "video"; word = keyword.slice(1); }
  else if (head === "&") { type = "live"; word = keyword.slice(1); }
  else if (head === "*") { type = "media_bangumi"; word = keyword.slice(1); }
  else if (head === "?" || head === "？") { type = "media_ft"; word = keyword.slice(1); }
  if (word.trim() === "") return { items: [], hasMore: false };

  const current = Math.max(1, Number(page) || 1);
  const url =
    "https://api.bilibili.com/x/web-interface/search/type?search_type=" + type +
    "&keyword=" + encodeURIComponent(word) + "&page=" + current +
    "&order=" + encodeURIComponent(prefs.searchOrder || "totalrank");
  const data = apiGet(url, 20000);
  const payload = data.data || {};
  const list = payload.result || [];

  const items = [];
  for (const entry of list) {
    if (type === "bili_user") {
      const mid = String(entry.mid || "").trim();
      if (mid === "") continue;
      const item = {
        id: host.dramaId("user:" + mid),
        source: host.source,
        sourceId: "user:" + mid,
        title: clean(entry.uname),
        cover: toHttps(entry.upic),
        badge: "UP主",
      };
      items.push(item);
      continue;
    }
    if (type === "article") {
      const cv = String(entry.id || "").trim();
      if (cv === "") continue;
      items.push({
        id: host.dramaId("cv:" + cv),
        source: host.source,
        sourceId: "cv:" + cv,
        title: clean(entry.title),
        cover: toHttps(entry.image_urls && entry.image_urls[0]),
        badge: "专栏",
      });
      continue;
    }
    if (type === "media_bangumi" || type === "media_ft") {
      const id = String(entry.season_id || "");
      if (!id) continue;
      items.push({id:host.dramaId("ss:" + id),source:host.source,sourceId:"ss:" + id,
        title:clean(entry.title),cover:toHttps(entry.cover),description:clean(entry.desc),category:"番剧"});
      continue;
    }
    const bvid = String(entry.bvid || "").trim();
    if (bvid === "") continue;
    items.push({
      id: host.dramaId(bvid),
      source: host.source,
      sourceId: bvid,
      title: clean(entry.title).replace(/<[^>]*>/g, ""),
      cover: toHttps(entry.pic),
      badge: entry.duration ? formatDuration(entry.duration) : "",
      categoryName: "搜索",
    });
  }
  return { items: items, hasMore: items.length >= 20 };
}

// ===================== 弹幕 =====================

function cidOf(task) {
  const chapter = (task && task.chapter) || {};
  // 1. 先从 chapter.id 解析：格式 <module>:<sourceId>:<key>，key = "<index>_<cid>"
  const chapterId = String(chapter.id || "");
  const idSeg = chapterId.split(":");
  if (idSeg.length >= 3) {
    const key = idSeg.slice(2).join(":");
    const cut = key.lastIndexOf("_");
    if (cut > 0) {
      const cid = key.slice(cut + 1).trim();
      if (/^[0-9]+$/.test(cid)) return cid;
    }
  }
  // 2. 再从 videoUrl 解析（格式 aid|cid）
  const payload = String(chapter.videoUrl || "");
  const parts = payload.split("|");
  if (parts.length >= 2 && /^[0-9]+$/.test(parts[1].trim())) return parts[1].trim();
  return "";
}

function danmakuIds(task) {
  // 5 秒超时，只做本地推导。
  // 注意：宿主把返回的 video 当作 danmakuId，必须和 danmaku() 里的 episodeId 一致
  const cid = cidOf(task);
  if (cid === "") return { series: "", video: "" };
  return { series: cid, video: cid };
}

function danmaku(series, video, startMs, durationMs) {
  const cid = String(series || "").trim();
  const episodeId = String(video || cid);
  const start = Number(startMs) || 0;
  const duration = Number(durationMs) || 0;

  const empty = function () {
    // 空结果也要满足 nextMs 约束：next > start 且 <= duration
    let next = start + 30000;
    if (next > duration) next = duration;
    if (next <= start) next = start + 1;
    return { episodeId: episodeId, items: [], startMs: start, nextMs: next, total: 0 };
  };

  if (cid === "" || cid === "0" || duration <= start) return empty();

  const all = loadDanmakuAll(cid);
  if (all.length === 0) return empty();

  // 只取请求窗口内的，按时间升序
  const inWindow = [];
  for (const item of all) {
    if (item.timeMs >= start && item.timeMs < duration) inWindow.push(item);
  }
  inWindow.sort((a, b) => a.timeMs - b.timeMs);

  // 宿主硬限制 90 条：超了就截断，并让 nextMs 停在第 90 条之后
  let nextMs;
  let picked;
  if (inWindow.length <= 90) {
    picked = inWindow;
    nextMs = start + 30000;
    if (nextMs > duration) nextMs = duration;
  } else {
    picked = inWindow.slice(0, 90);
    nextMs = picked[picked.length - 1].timeMs + 1;
  }
  if (nextMs <= start) nextMs = start + 1;
  if (nextMs > duration) nextMs = duration;
  if (nextMs <= start) return empty();

  const items = [];
  for (let i = 0; i < picked.length; i++) {
    const entry = picked[i];
    const item = { id: entry.id, text: entry.text, timeMs: entry.timeMs };
    if (entry.color) item.color = entry.color;
    if (entry.size) item.size = entry.size;
    if (entry.mode) item.mode = entry.mode;
    items.push(item);
  }

  return { episodeId: episodeId, items: items, startMs: start, nextMs: nextMs, total: items.length };
}

// 拉取并解析整集弹幕，缓存 10 分钟（拖动进度条时不用反复解压）
function loadDanmakuAll(cid) {
  const cacheKey = "dm:" + cid;
  const cached = host.cacheGet(cacheKey);
  if (cached) {
    try {
      const parsed = JSON.parse(String(cached));
      if (Array.isArray(parsed)) return parsed;
    } catch (error) {
      // 缓存坏了就重拉
    }
  }

  // 优先用 comment.bilibili.com：和 api 域风控相互独立，实测更稳
  const endpoints = [
    "https://comment.bilibili.com/" + encodeURIComponent(cid) + ".xml",
    "https://api.bilibili.com/x/v1/dm/list.so?oid=" + encodeURIComponent(cid),
  ];

  let bytes = null;
  for (const target of endpoints) {
    try {
      const response = host.fetch({
        url: target,
        headers: (function () {
          const h = { "User-Agent": desktopUA, Accept: "text/xml,*/*;q=0.8", Referer: REFERER };
          const c = cookieHeader();
          if (c !== "") h.Cookie = c;
          return h;
        })(),
        timeoutMs: 15000,
        limit: 8 * 1024 * 1024,
        followRedirects: true,
        anyStatus: true,
        binary: true,
      });
      const body = response.body;
      if (body && body.length > 64 && response.status === 200) {
        // 风控页是 HTML（以 '<' 开头），正常是 deflate（首字节高位）
        const first = body[0];
        if (first !== 0x3c) {
          bytes = body;
          break;
        }
      }
    } catch (error) {
      // 换下一个端点
    }
  }
  if (!bytes) return [];

  let xml = "";
  try {
    xml = inflateRawToText(bytes);
  } catch (error) {
    xml = "";
  }
  if (xml === "") return [];

  const all = [];
  const re = /<d p="([^"]*)"[^>]*>([\s\S]*?)<\/d>/g;
  let match;
  let index = 0;
  while ((match = re.exec(xml)) !== null) {
    // p 属性：时间,模式,字号,颜色(十进制RGB),时间戳,池,用户hash,行号
    const attrs = match[1].split(",");
    const timeMs = Math.round((parseFloat(attrs[0]) || 0) * 1000);
    const text = clean(decodeXmlEntities(match[2]));
    if (text === "") continue;

    const entry = { id: String(index++), text: text, timeMs: timeMs };
    const mode = parseInt(attrs[1], 10) || 0;
    const size = parseInt(attrs[2], 10) || 0;
    const color = parseInt(attrs[3], 10) || 0;
    if (color > 0 && color <= 0xFFFFFF) entry.color = color;
    if (size >= 12 && size <= 64) entry.size = size;
    if (mode >= 1 && mode <= 8) entry.mode = mode;
    all.push(entry);
    if (all.length >= 8000) break;
  }

  if (all.length > 0) host.cacheSet(cacheKey, JSON.stringify(all), 10 * 60 * 1000);
  return all;
}

function decodeXmlEntities(text) {
  return String(text || "")
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">")
    .replace(/&quot;/g, '"')
    .replace(/&apos;/g, "'")
    .replace(/&#(\d+);/g, function (whole, code) { return String.fromCharCode(Number(code)); })
    .replace(/&amp;/g, "&");
}

// ===================== 登录（customAction）=====================

function accountStatus() {
  const state = readState("session");
  if (!state.sessdata) {
    return { loggedIn: false, name: "", account: "", points: 0 };
  }
  try {
    const data = apiGet("https://api.bilibili.com/x/web-interface/nav", 15000);
    const info = data.data || {};
    return {
      loggedIn: info.isLogin === true,
      name: clean(info.uname),
      account: clean(info.mid ? String(info.mid) : ""),
      points: Number(info.money || 0),
    };
  } catch (error) {
    return { loggedIn: false, name: "", account: "", points: 0, message: error.message };
  }
}

function accountUi(status) {
  const session = readState("session");
  status = status || accountStatus();
  const rows = [];

  rows.push({
    type: "label",
    name: status.loggedIn
      ? "已登录：" + (status.name || "B站用户") + "（高清已解锁）"
      : "未登录：只能拿到 720P，登录后可 1080P/4K",
  });

  rows.push({
    type: "password",
    key: "sessdata",
    name: "SESSDATA",
    value: "",
    hint: "浏览器登录 bilibili.com 后，从 Cookie 里复制 SESSDATA",
  });
  rows.push({
    type: "password",
    key: "bili_jct",
    name: "bili_jct（可选）",
    value: "",
    hint: "与 SESSDATA 一起复制，用于点赞等操作",
  });
  rows.push({ type: "button", name: "保存并校验登录", action: "saveCookie" });
  rows.push({ type: "button", name: "扫码登录（生成二维码）", action: "qrLogin" });
  if (session.sessdata) {
    rows.push({ type: "button", name: "退出登录", action: "logout" });
  }
  rows.push({ type: "label", name: "当前清晰度上限：" + (status.loggedIn ? "取决于账号" : "720P（未登录）") });
  return { rows: rows };
}

function account(action, form) {
  const current = {};
  const input = form && typeof form === "object" ? form : {};

  if (action === "saveCookie") {
    const sessdata = String(input.sessdata || "").trim();
    const biliJct = String(input.bili_jct || "").trim();
    if (sessdata === "") return { error: { message: "请粘贴 SESSDATA" } };

    if (/[^\x21-\x7E]/.test(sessdata) || /[;\r\n]/.test(sessdata) || /[^a-z0-9]/i.test(biliJct)) {
      return { error: { message: "登录凭据格式不正确" } };
    }
    const response = host.fetch({
      url: "https://api.bilibili.com/x/web-interface/nav",
      headers: { "User-Agent": desktopUA, Referer: REFERER, Cookie: "SESSDATA=" + sessdata },
      timeoutMs: 15000,
    });
    const check = JSON.parse(String(response.body || "{}"));
    if (Number(check.code) !== 0 || !check.data || check.data.isLogin !== true) {
      return { error: { message: "SESSDATA 校验未通过，请确认复制完整或已过期" } };
    }
    host.exclusive(() => {
      const session = readState("session");
      session.sessdata = sessdata;
      if (biliJct !== "") session.bili_jct = biliJct;
      else delete session.bili_jct;
      session.savedAt = Date.now();
      writeState("session", session);
    });

    return { loggedIn: true, ui: accountUi() };
  }

  if (action === "logout") {
    host.exclusive(() => {
      const session = readState("session");
      delete session.sessdata;
      delete session.bili_jct;
      writeState("session", session);
    });
    return { state: current, ui: accountUi() };
  }

  if (action === "qrLogin") {
    return startQrLogin(current);
  }

  if (action.indexOf("qrPoll:") === 0) {
    return pollQrLogin(action.slice(7), current);
  }

  if (action === "refresh" || action === "status") {
    const status = accountStatus();
    return Object.assign(status, { ui: accountUi(status) });
  }

  return { state: current };
}

function startQrLogin(state) {
  let data;
  try {
    const qrResp = host.fetch({
      url: "https://passport.bilibili.com/x/passport-login/web/qrcode/generate",
      headers: { "User-Agent": desktopUA, Referer: REFERER, Accept: "application/json" },
      timeoutMs: 15000,
      followRedirects: true,
      anyStatus: true,
    });
    data = JSON.parse(String(qrResp.body || "{}"));
  } catch (error) {
    return { error: { message: "生成二维码失败，稍后重试" } };
  }
  const payload = data && data.data;
  if (!payload || !payload.qrcode_key) return { error: { message: "二维码接口返回异常" } };

  const rows = [
    { type: "label", name: "用 B站 App 扫码登录：" },
    { type: "qr", value: String(payload.url || "") },
    { type: "label", name: "扫码后点下面的按钮确认" },
    { type: "button", name: "我已扫码，检查结果", action: "qrPoll:" + payload.qrcode_key },
    { type: "button", name: "返回", action: "refresh" },
  ];
  return { state: state || {}, ui: { rows: rows } };
}

function pollQrLogin(qrcodeKey, state) {
  let data;
  try {
    const resp = host.fetch({
      url: "https://passport.bilibili.com/x/passport-login/web/qrcode/poll?qrcode_key=" + encodeURIComponent(qrcodeKey),
      headers: { "User-Agent": desktopUA, Referer: REFERER, Accept: "application/json" },
      timeoutMs: 15000,
      followRedirects: true,
      anyStatus: true,
    });
    data = JSON.parse(String(resp.body || "{}"));
  } catch (error) {
    return { error: { message: "检查登录状态失败，稍后重试" } };
  }

  const payload = data && data.data;
  if (!payload) return { error: { message: "登录接口返回异常" } };
  const code = Number(payload.code);

  if (code === 86101) return { error: { message: "还未扫码，请用 B站 App 扫码" } };
  if (code === 86090) return { error: { message: "已扫码，请在手机上确认登录" } };
  if (code !== 0) return { error: { message: "登录失败：" + clean(payload.message || "二维码已失效，请重新生成") } };

  // 登录成功：从 Set-Cookie 里拿 SESSDATA 等
  const cookies = parseCookieFromUrl(payload.url || "");
  const sessdata = cookies.SESSDATA || "";
  if (sessdata === "") {
    return { error: { message: "登录成功但没拿到 SESSDATA，请改用粘贴方式" } };
  }
  host.exclusive(() => {
    const session = readState("session");
    session.sessdata = sessdata;
    if (cookies.bili_jct) session.bili_jct = cookies.bili_jct;
    session.savedAt = Date.now();
    writeState("session", session);
  });
  return { state: state || {}, ui: accountUi() };
}

const SEARCH_TYPES = {"视频": "video", "番剧": "media_bangumi", "影视": "media_ft"};
const SEARCH_ORDERS = {"综合": "totalrank", "最新发布": "pubdate", "最多播放": "click", "最多弹幕": "dm"};

function customActionUi() {
  const prefs = readState("preferences");
  const selected = Object.keys(SEARCH_ORDERS).find(label => SEARCH_ORDERS[label] === prefs.searchOrder) || "综合";
  const type = Object.keys(SEARCH_TYPES).find(label => SEARCH_TYPES[label] === prefs.searchType) || "视频";
  return {rows: [
    {type: "select", key: "type", name: "默认搜索类型", options: Object.keys(SEARCH_TYPES), value: type},
    {type: "select", key: "order", name: "搜索结果排序", options: Object.keys(SEARCH_ORDERS), value: selected},
    {type: "button", name: "保存搜索设置", action: "saveSearch"},
    {type: "button", name: "恢复搜索默认值", action: "resetSearch"},
  ]};
}

function customAction(action, state, form) {
  if (action !== "saveSearch" && action !== "resetSearch") return {error: {message: "未知设置操作"}};
  const key = form && form.order;
  const type = form && form.type;
  if (action === "saveSearch" && (!Object.prototype.hasOwnProperty.call(SEARCH_ORDERS, key) ||
      !Object.prototype.hasOwnProperty.call(SEARCH_TYPES, type))) {
    return {error: {message: "请选择有效的搜索类型和排序"}};
  }
  host.exclusive(() => {
    const options = readState("preferences");
    options.searchOrder = action === "resetSearch" ? "totalrank" : SEARCH_ORDERS[key];
    options.searchType = action === "resetSearch" ? "video" : SEARCH_TYPES[type];
    writeState("preferences", options);
  });
  return {state: state || {}, ui: customActionUi()};
}

function parseCookieFromUrl(url) {
  const out = {};
  const text = String(url || "");
  const queryIndex = text.indexOf("?");
  if (queryIndex < 0) return out;
  for (const pair of text.slice(queryIndex + 1).split("&")) {
    const cut = pair.indexOf("=");
    if (cut <= 0) continue;
    const key = pair.slice(0, cut);
    const value = pair.slice(cut + 1);
    if (key === "SESSDATA" || key === "bili_jct" || key === "DedeUserID") {
      out[key] = decodeURIComponent(value);
    }
  }
  return out;
}



// ===================== 评论（需 WBI 签名）=====================
// 匿名 x/v2/reply 只给 3 条；走 wbi/main + 签名能拿完整列表

const WBI_MIXIN_TAB = [
  46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35,
  27, 43, 5, 49, 33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13,
  37, 48, 7, 16, 24, 55, 40, 61, 26, 17, 0, 1, 60, 51, 30, 4,
  22, 25, 54, 21, 56, 59, 6, 63, 57, 62, 11, 36, 20, 34, 44, 52,
];

function wbiMixin() {
  const cached = host.cacheGet("wbi-mixin");
  if (cached) return String(cached);

  // nav 未登录会返回 code=-101，但 wbi_img 照样给，所以不能走 apiGet（它会因非 0 抛错）
  let nav;
  try {
    ensureBuvid3();
    const headers = { "User-Agent": desktopUA, Accept: "application/json", Referer: REFERER };
    const cookie = cookieHeader();
    if (cookie !== "") headers.Cookie = cookie;
    const response = host.fetch({
      url: "https://api.bilibili.com/x/web-interface/nav",
      headers: headers,
      timeoutMs: 15000,
      limit: 1024 * 1024,
      followRedirects: true,
      anyStatus: true,
    });
    nav = JSON.parse(String(response.body || "{}"));
  } catch (error) {
    return "";
  }
  const wbi = (nav && nav.data && nav.data.wbi_img) || {};
  const imgUrl = String(wbi.img_url || "");
  const subUrl = String(wbi.sub_url || "");
  const imgKey = imgUrl.split("/").pop().split(".")[0];
  const subKey = subUrl.split("/").pop().split(".")[0];
  if (imgKey === "" || subKey === "") return "";

  const raw = imgKey + subKey;
  let mixin = "";
  for (let i = 0; i < 32; i++) mixin += raw.charAt(WBI_MIXIN_TAB[i]);
  host.cacheSet("wbi-mixin", mixin, 6 * 3600 * 1000);
  return mixin;
}

// 标准 WBI 签名：参数按 key 排序、wts 时间戳、md5(query + mixinKey)
function wbiSigned(params) {
  const mixin = wbiMixin();
  if (mixin === "") throw new Error(siteName + "签名初始化失败，稍后重试");

  const withTs = {};
  for (const key in params) {
    if (Object.prototype.hasOwnProperty.call(params, key)) withTs[key] = params[key];
  }
  withTs.wts = String(Math.floor(Date.now() / 1000));

  const keys = Object.keys(withTs).sort();
  const parts = [];
  for (const key of keys) {
    const value = String(withTs[key]).replace(/[!'()*]/g, "");
    parts.push(
      encodeURIComponent(key) + "=" + encodeURIComponent(value).replace(/[!'()*]/g, "")
    );
  }
  const query = parts.join("&");
  const signature = host.hexEncode(host.md5(host.utf8Encode(query + mixin)));
  return query + "&w_rid=" + signature;
}

// bvid → aid，评论接口只认 aid
function aidOf(bvid) {
  const key = "aid:" + bvid;
  const cached = host.cacheGet(key);
  if (cached) return String(cached);

  let aid = "";
  if (/^ss:\d+$/.test(bvid)) {
    const data = apiGet("https://api.bilibili.com/pgc/view/web/season?season_id=" + bvid.slice(3), 15000);
    const episode = (data.result && data.result.episodes || []).find(item => item.aid);
    aid = String(episode && episode.aid || "");
  } else {
    const data = apiGet("https://api.bilibili.com/x/web-interface/view?bvid=" + encodeURIComponent(bvid), 20000);
    aid = String((data.data && data.data.aid) || "");
  }
  if (aid !== "") host.cacheSet(key, aid, 24 * 3600 * 1000);
  return aid;
}

function comments(drama, cursor) {
  const bvid = String((drama && drama.sourceId) || "").trim();
  if (bvid === "") return { items: [], hasMore: false, nextCursor: "", total: 0 };

  const aid = aidOf(bvid);
  if (aid === "") throw new Error(siteName + "未返回视频编号，无法加载评论");

  // cursor 就是 B站的分页 offset，首屏为空串
  const offset = String(cursor || "");
  const query = wbiSigned({
    oid: aid,
    type: "1",
    mode: "3",
    pagination_str: JSON.stringify({ offset: offset }),
    plat: "1",
    web_location: "1315875",
  });

  // 关键：评论接口不能带 Cookie。实测带 buvid3 会被降级成 3 条热门评论，
  // 不带任何 cookie 才走完整列表通道
  let data;
  try {
    const response = host.fetch({
      url: "https://api.bilibili.com/x/v2/reply/wbi/main?" + query,
      headers: {
        "User-Agent": desktopUA,
        Accept: "application/json, text/plain, */*",
        Referer: REFERER,
      },
      timeoutMs: 25000,
      limit: 8 * 1024 * 1024,
      followRedirects: true,
      anyStatus: true,
    });
    data = JSON.parse(String(response.body || "{}"));
  } catch (error) {
    throw new Error(siteName + "评论请求失败：" + error.message);
  }
  if (!data || Number(data.code) !== 0) {
    throw new Error(siteName + "评论加载失败：" + ((data && data.message) || "接口未返回有效数据"));
  }

  const payload = data.data || {};
  const replies = offset === ""
    ? (payload.replies || []).concat(payload.top_replies || [])
    : payload.replies || [];
  const cur = payload.cursor || {};
  const nextOffset = String((cur.pagination_reply && cur.pagination_reply.next_offset) || "");
  const isEnd = cur.is_end === true;

  const items = [];
  const seen = {};
  for (const reply of replies) {
    const id = String(reply.rpid_str || reply.rpid || "");
    if (id === "" || seen[id]) continue;
    seen[id] = true;
    const member = reply.member || {};
    const content = reply.content || {};
    let text = clean(content.message);
    // 图片评论：宿主 Comment 只有 text 字段，图片本身渲染不了
    // 纯图片评论（无正文）要补占位，否则会被下面这行当空评论丢掉
    const pictures = content.pictures || [];
    if (text === "" && pictures.length > 0) {
      text = pictures.length > 1 ? "[图片×" + pictures.length + "]" : "[图片]";
    }
    if (text === "") continue;
    items.push({
      id: id,
      user: clean(member.uname),
      timeMs: Math.round((Number(reply.ctime) || 0) * 1000),
      text: text,
    });
  }

  // 规范要求按时间倒序（最新在前）；宿主也会兜底排，这里先排好
  items.sort((a, b) => b.timeMs - a.timeMs);

  return {
    items: items,
    hasMore: isEnd !== true && nextOffset !== "",
    nextCursor: nextOffset,
    total: Number(cur.all_count) || 0,
  };
}

function validCategory(id) {
  const value = String(id === null || id === undefined ? "" : id).trim();
  if (value === "") return true;
  return categoryDef(value) !== null || SEASON_CATEGORIES.some(def => def[0] === value);
}

module.exports = {
  categories: categories,
  validCategory: validCategory,
  catalogPage: catalogPage,
  detail: detail,
  resolveMedia: resolveMedia,
  search: search,
  danmakuIds: danmakuIds,
  danmaku: danmaku,
  comments: comments,
  account: account,
  customActionUi: customActionUi,
  customAction: customAction,
};
