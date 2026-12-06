// 最大资源网（zuida 系采集接口）站源模块
// 接口形态：maccms 兼容的 /api.php/provide/vod/ JSON；播放由 CDN 直连，无需二次解析
"use strict";

const siteName = "最大资源网";

// 站点域名可互换，zuidazy.me / zuida.xyz 等同源；按顺序探测第一个可用的
const seedBases = [
  "https://zuidazy.co",
  "https://zuida.xyz",
  "https://zuidazy.me",
];

const desktopUA =
  "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
  "(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36";

const PAGE_SIZE = 20;

// 分类 = 采集接口的 t 参数。id 一经发布不可更改（会写进用户数据）。
// group 是发现页的二级分组名：站点 ac=list 的 class[] 不带 type_pid，
// 分组按站点导航的频道归属给出；综艺(4) 与 其他(4) 都不足五项，并成「综艺其他」。
const CHANNELS = [
  {
    id: "movie",
    name: "电影",
    group: "电影",
    genres: [
      ["6", "动作片"], ["7", "喜剧片"], ["8", "爱情片"], ["9", "科幻片"],
      ["10", "恐怖片"], ["11", "剧情片"], ["12", "战争片"], ["20", "纪录片"],
      ["39", "动画片"], ["70", "邵氏电影"], ["71", "Netflix电影"], ["62", "4K电影"],
      ["51", "预告片"],
    ],
  },
  {
    id: "tv",
    name: "电视剧",
    group: "电视剧",
    genres: [
      ["13", "国产剧"], ["14", "欧美剧"], ["15", "韩剧"], ["16", "日剧"],
      ["17", "港剧"], ["18", "台剧"], ["19", "泰剧"], ["23", "海外剧"],
      ["72", "Netflix自制剧"], ["47", "演唱会"],
    ],
  },
  {
    id: "show",
    name: "综艺",
    group: "综艺其他",
    genres: [
      ["25", "大陆综艺"], ["27", "港台综艺"], ["26", "日韩综艺"], ["28", "欧美综艺"],
    ],
  },
  {
    id: "anime",
    name: "动漫",
    group: "动漫",
    genres: [
      ["29", "国产动漫"], ["30", "日韩动漫"], ["31", "欧美动漫"], ["44", "港台动漫"],
      ["45", "海外动漫"], ["63", "有声动漫"],
    ],
  },
  {
    id: "drama",
    name: "短剧",
    group: "短剧",
    genres: [
      ["64", "女频恋爱"], ["65", "反转爽剧"], ["66", "古装仙侠"], ["67", "年代穿越"],
      ["68", "脑洞悬疑"], ["69", "现代都市"], ["73", "擦边短剧"], ["75", "漫剧"],
      ["54", "爽文短剧"],
    ],
  },
  {
    id: "adult",
    name: "伦理",
    group: "伦理",
    genres: [
      ["57", "韩国伦理"], ["56", "港台三级"], ["58", "西方伦理"], ["59", "日本伦理"],
      ["55", "伦理"], ["61", "写真热舞"],
    ],
  },
  {
    id: "other",
    name: "其他",
    group: "综艺其他",
    genres: [
      ["53", "影视解说"], ["50", "足球"], ["49", "篮球"], ["74", "科普学习"],
    ],
  },
];

// ---------------------------------------------------------------------------
// 工具函数
// ---------------------------------------------------------------------------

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

// 绝对地址：// 开头补 https，/ 开头拼域名，其余视为已完整
function absolute(base, address) {
  const value = String(address === null || address === undefined ? "" : address).trim();
  if (value === "") return "";
  if (value.indexOf("//") === 0) return "https:" + value;
  if (/^https?:\/\//i.test(value)) return value;
  if (value.charAt(0) === "/") return base + value;
  return base + "/" + value;
}

function escapeQuery(text) {
  return encodeURIComponent(String(text === null || text === undefined ? "" : text));
}

// ---------------------------------------------------------------------------
// 域名漂移：接口域名可互换，缓存可用的那个
// ---------------------------------------------------------------------------

// 探测一个候选域名是否真的返回采集接口的合法 JSON
function probeBase(base) {
  let response;
  try {
    response = host.fetch({
      url: base + "/api.php/provide/vod/?ac=list&pg=1",
      headers: { "User-Agent": desktopUA, Accept: "application/json, */*" },
      timeoutMs: 12000,
      limit: 256 * 1024,
      followRedirects: true,
      anyStatus: true,
    });
  } catch (error) {
    return false;
  }
  if (response.status !== 200) return false;
  const body = String(response.body || "");
  if (body.indexOf('"code"') < 0) return false;
  // 必须真的像采集接口，不能是安全验证页或错误页
  return body.indexOf('"list"') >= 0 || body.indexOf('"pagecount"') >= 0;
}

function resolveBase() {
  const cached = host.cacheGet("base");
  if (cached) {
    const value = String(cached);
    if (seedBases.indexOf(value) >= 0) return value;
  }

  const state = readState("site");
  const ordered = [];
  if (state.base && seedBases.indexOf(state.base) >= 0) ordered.push(state.base);
  for (const base of seedBases) {
    if (ordered.indexOf(base) < 0) ordered.push(base);
  }

  for (const base of ordered) {
    if (probeBase(base)) {
      host.cacheSet("base", base, 10 * 60 * 1000);
      host.exclusive(() => {
        const current = readState("site");
        current.base = base;
        current.baseAt = Date.now();
        writeState("site", current);
      });
      return base;
    }
  }
  // 全部探测失败：仍然给出第一个，让上层报出可读的站点错误
  return seedBases[0];
}

function forgetBase(base) {
  host.cacheSet("base", null, 0);
  host.exclusive(() => {
    const state = readState("site");
    if (state.base === base) state.base = "";
    writeState("site", state);
  });
}

// ---------------------------------------------------------------------------
// 采集接口
// ---------------------------------------------------------------------------

function apiGet(base, query) {
  const url = base + "/api.php/provide/vod/?" + query;
  const response = host.fetch({
    url: url,
    headers: {
      "User-Agent": desktopUA,
      Accept: "application/json, */*",
      Referer: base + "/",
    },
    timeoutMs: 20000,
    limit: 4 * 1024 * 1024,
    followRedirects: true,
    anyStatus: true,
  });

  const body = String(response.body || "").replace(/^\uFEFF/, "");
  if (response.status !== 200) {
    throw new Error(siteName + "接口返回 HTTP " + response.status + "，稍后重试");
  }
  if (body === "") {
    throw new Error(siteName + "接口没有返回内容，稍后重试");
  }

  let data;
  try {
    data = JSON.parse(body);
  } catch (error) {
    throw new Error(siteName + "接口返回的不是有效数据，站点可能已更换接口");
  }
  if (!data || Number(data.code) !== 1) {
    const message = clean(data && data.msg) || "站点没有返回数据";
    throw new Error(siteName + message);
  }
  return data;
}

// 换域名重试一次：采集站单域名经常抽风
function apiGetAnyBase(query) {
  const base = resolveBase();
  try {
    return { base: base, data: apiGet(base, query) };
  } catch (error) {
    forgetBase(base);
    const fallback = resolveBase();
    if (fallback === base) throw error;
    return { base: fallback, data: apiGet(fallback, query) };
  }
}

// ---------------------------------------------------------------------------
// 字段映射
// ---------------------------------------------------------------------------

// 列表项最小信息：只有 vod_id / vod_name / vod_time / vod_remarks 等
function dramaOfBrief(item, fallbackCategory) {
  const id = String(item.vod_id === null || item.vod_id === undefined ? "" : item.vod_id).trim();
  if (id === "") return null;

  const title = clean(item.vod_name);
  if (title === "") return null;

  const drama = {
    id: host.dramaId(id),
    source: host.source,
    sourceId: id,
    title: title,
    categoryName: clean(item.type_name) || fallbackCategory || "",
  };

  const remarks = clean(item.vod_remarks);
  if (remarks !== "") drama.badge = truncate(remarks, 16);

  const cover = absolute("", item.vod_pic);
  if (cover !== "") drama.cover = cover;

  // 列表行也带上简介（ac=detail 会一起返回），压到一行短简介
  const blurb = clean(item.vod_blurb);
  if (blurb !== "" && !/^暂无/.test(blurb)) drama.intro = truncate(blurb, 120);

  const year = clean(item.vod_year);
  if (year !== "" && year !== "0") drama.onlineDate = year;

  const score = Number(item.vod_score);
  if (score > 0) drama.score = String(score);

  return drama;
}

// 详情项信息完整，字段尽量都填上
function dramaOfDetail(item, fallbackCategory) {
  const drama = dramaOfBrief(item, fallbackCategory);
  if (drama === null) return null;

  const intro = clean(item.vod_content) || clean(item.vod_blurb);
  if (intro !== "" && !/^暂无/.test(intro)) {
    // 详情简介上限 600 字，超出按句读截断
    drama.intro = truncate(intro, 600);
    drama.desc = drama.intro;
  }

  const tags = [];
  const pushTag = (value) => {
    const text = clean(value);
    if (text !== "" && text !== "0" && tags.indexOf(text) < 0) tags.push(text);
  };
  pushTag(item.type_name);
  pushTag(item.vod_class);
  pushTag(item.vod_year);
  pushTag(item.vod_area);
  pushTag(item.vod_lang);
  if (item.vod_tag) {
    for (const part of String(item.vod_tag).split(/[,，]/)) pushTag(part);
  }
  if (tags.length > 0) drama.tags = tags;

  const score = Number(item.vod_score);
  if (score > 0) drama.score = score.toFixed(1);

  const remarks = clean(item.vod_remarks);
  if (remarks !== "") drama.badge = truncate(remarks, 16);

  // 连载状态：vod_isend=1 表示完结
  const isEnd = String(item.vod_isend === null || item.vod_isend === undefined ? "" : item.vod_isend);
  if (isEnd === "1") drama.releaseStatus = "finished";
  else if (/更新|连载/.test(remarks) || Number(item.vod_serial) > 0) drama.releaseStatus = "ongoing";

  return drama;
}

// ---------------------------------------------------------------------------
// 播放地址：多线路 × 多集
// ---------------------------------------------------------------------------

// vod_play_from / vod_play_url 用 $$$ 分隔多条线路，线路内用 # 分隔集，
// 集内用 $ 分隔「集名」与「地址」。只取地址非空的集。
function linesOf(item) {
  const fromRaw = String(item.vod_play_from || "");
  const urlRaw = String(item.vod_play_url || "");
  if (urlRaw === "") return [];

  const fromParts = fromRaw === "" ? [] : fromRaw.split("$$$");
  const urlParts = urlRaw.split("$$$");
  const lines = [];

  for (let i = 0; i < urlParts.length; i++) {
    const name = clean(fromParts[i]) || "线路" + (i + 1);
    const episodes = [];
    for (const chunk of urlParts[i].split("#")) {
      const text = String(chunk || "").trim();
      if (text === "") continue;
      const cut = text.indexOf("$");
      if (cut <= 0) continue;
      const label = clean(text.slice(0, cut));
      const address = text.slice(cut + 1).trim();
      if (address === "") continue;
      episodes.push({ label: label, address: address });
    }
    if (episodes.length > 0) lines.push({ name: name, episodes: episodes });
  }
  return lines;
}

// 线路名收进 title 前缀，用 " · "（空格 + U+00B7 + 空格）分组，
// 只有一条线路时不加前缀，避免选集面板出现多余分组
function chaptersOf(item, sourceId) {
  const lines = linesOf(item);
  const chapters = [];
  const grouped = lines.length > 1;

  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    for (let j = 0; j < line.episodes.length; j++) {
      const episode = line.episodes[j];
      const label = episode.label !== "" ? episode.label : "第 " + (j + 1) + " 集";
      const title = grouped ? line.name + " · " + label : label;
      chapters.push({
        id: host.chapterId(sourceId, "L" + i + "E" + (j + 1)),
        source: host.source,
        title: title,
        currentEpisode: j + 1,
        // 地址塞进 videoUrl：分集对象会被严格筛选，自定义字段会被丢掉
        videoUrl: episode.address,
        referer: "",
      });
    }
  }
  return chapters;
}

// ---------------------------------------------------------------------------
// 播放地址修正
// ---------------------------------------------------------------------------

// 该 CDN 群的实际可达性：清单主机多数只认 http；分片主机只认 TLS 1.0 与 http。
// 播放器通常只走 https，所以统一把协议降成 http，并把清单里写死的 https 分片
// 一并改写。返回 playlist 文本时宿主按 mpegurl 处理，url 作相对基准。
function fixPlaylist(text, baseUrl) {
  const lines = String(text || "").split(/\r?\n/);
  const output = [];
  for (const raw of lines) {
    const line = raw.trim();
    if (line === "") continue;
    if (line.charAt(0) === "#") {
      // #EXT-X-KEY / #EXT-X-MAP 里的 URI 也要绝对化并降协议
      output.push(
        line.replace(/URI="([^"]+)"/g, (whole, uri) => {
          const fixed = downgrade(absoluteOf(baseUrl, uri));
          return 'URI="' + fixed + '"';
        })
      );
      continue;
    }
    output.push(downgrade(absoluteOf(baseUrl, line)));
  }
  return output.join("\n");
}

function absoluteOf(baseUrl, address) {
  const value = String(address || "").trim();
  if (value === "") return "";
  if (/^https?:\/\//i.test(value)) return value;
  if (value.indexOf("//") === 0) return "https:" + value;
  const dir = baseUrl.replace(/[?#].*$/, "").replace(/\/[^/]*$/, "/");
  return dir + value;
}

function downgrade(address) {
  return String(address || "").replace(/^https:\/\//i, "http://");
}

function isMaster(text) {
  return text.indexOf("#EXT-X-STREAM-INF") >= 0;
}

// master 里挑一个变体：按 RESOLUTION 高度降序取最高，无 RESOLUTION 时取最后一条
function bestVariant(text, baseUrl) {
  const lines = String(text || "").split(/\r?\n/);
  let pending = "";
  const variants = [];
  for (const raw of lines) {
    const line = raw.trim();
    if (line === "") continue;
    if (line.indexOf("#EXT-X-STREAM-INF") === 0) {
      pending = line;
      continue;
    }
    if (line.charAt(0) === "#") continue;
    if (pending === "") continue;
    const match = /RESOLUTION=(\d+)x(\d+)/i.exec(pending);
    variants.push({
      address: absoluteOf(baseUrl, line),
      height: match ? Number(match[2]) : 0,
    });
    pending = "";
  }
  if (variants.length === 0) return "";
  variants.sort((a, b) => b.height - a.height);
  return variants[0].address;
}

// 同一份 master 里的多码率才是清晰度：展开成 variants（quality 填画面高度数字）
function variantListOf(text, baseUrl) {
  const lines = String(text || "").split(/\r?\n/);
  const out = [];
  let attributes = "";
  for (const raw of lines) {
    const line = raw.trim();
    if (line === "") continue;
    if (line.indexOf("#EXT-X-STREAM-INF") === 0) {
      attributes = line;
      continue;
    }
    if (line.charAt(0) === "#" || attributes === "") continue;
    const match = /RESOLUTION=(\d+)x(\d+)/i.exec(attributes);
    const height = match ? Number(match[2]) : 0;
    const address = downgrade(absoluteOf(baseUrl, line));
    if (address !== "") {
      out.push({ url: address, quality: height, qualityLabel: qualityLabelOf(height) });
    }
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

// 该 CDN 群只在 http 下稳定可达：清单主机 https 多数不通；分片主机只支持 TLS 1.0，
// 播放器走 https 会握手失败。所以统一降成 http 取，并把分片地址一并改写。
// 死线路（整台主机不可达）要尽快放弃，别让用户在播放前干等。
function fetchTextAny(address, referer, timeoutMs) {
  try {
    const response = host.fetch({
      url: address,
      headers: {
        "User-Agent": desktopUA,
        Accept: "application/vnd.apple.mpegurl, */*",
        Referer: referer,
      },
      timeoutMs: timeoutMs || 6000,
      limit: 4 * 1024 * 1024,
      followRedirects: true,
      anyStatus: true,
    });
    if (response.status !== 200) return "";
    return String(response.body || "");
  } catch (error) {
    return "";
  }
}

// 已知播放域主机名。用于判断「这个地址属于本模块负责修正的 CDN」，
// 不属于时原样返回，不要动其它站点的地址。
function isManagedAddress(address) {
  const match = /^(?:https?):\/\/([^/?#]+)/i.exec(String(address || ""));
  if (!match) return false;
  const name = match[1].toLowerCase();
  if (name.indexOf("zuidazym3u8.com") >= 0) return true;
  if (name.indexOf("tscjzy.com") >= 0) return true;
  return false;
}

// ---------------------------------------------------------------------------
// 导出
// ---------------------------------------------------------------------------


// 从播放地址里能读到的清晰度（如 2000k_1080）标出来，供宿主显示清晰度
function qualityFromUrl(address) {
  const m = /(?:^|[\/_])(\d{3,4})(?:k|p|\/)/i.exec(String(address || ""));
  if (m) {
    const h = Number(m[1]);
    if (h >= 240 && h <= 4320) return h;
  }
  return 0;
}

module.exports = {
  categories(force) {
    if (force !== true) {
      const cached = host.cacheGet("categories");
      if (cached) {
        try {
          const items = JSON.parse(String(cached));
          if (Array.isArray(items) && items.length > 0) return items;
        } catch (error) {
          // 缓存坏了就重建
        }
      }
    }

    const items = [];
    for (const channel of CHANNELS) {
      for (const genre of channel.genres) {
        items.push({
          id: channel.id + "-" + genre[0],
          name: genre[1],
          // 频道只用于显示分组，不再拼进分类名。
          // 站点的 class[] 不带 type_pid，没有真实层级，所以不声明 parent：
          // 通道是模块自己合成的分组，不是站点的一级分类。
          group: channel.group,
          typeId: genre[0],
        });
      }
    }

    host.cacheSet("categories", JSON.stringify(items), 12 * 3600 * 1000);
    return items;
  },

  validCategory(id) {
    const value = String(id === null || id === undefined ? "" : id).trim();
    if (value === "") return true;
    // 分类 id = <频道>-<t 参数>；只有 t 参数是数字才算合法
    const cut = value.lastIndexOf("-");
    if (cut <= 0) return false;
    const typeId = value.slice(cut + 1);
    if (!/^[0-9]{1,4}$/.test(typeId)) return false;
    const channel = value.slice(0, cut);
    if (channel === "search") return false;
    for (const item of CHANNELS) {
      if (item.id !== channel) continue;
      for (const genre of item.genres) {
        if (genre[0] === typeId) return true;
      }
      return false;
    }
    return false;
  },

  catalogPage(page, category) {
    const current = Math.max(1, Number(page) || 1);
    const categoryId = String(category === null || category === undefined ? "" : category).trim();

    // 分类 id 格式 <频道>-<t>；没有分类时用全站最新
    let typeId = "";
    let categoryName = "";
    const cut = categoryId.lastIndexOf("-");
    if (cut > 0 && /^[0-9]{1,4}$/.test(categoryId.slice(cut + 1))) {
      typeId = categoryId.slice(cut + 1);
      const channel = categoryId.slice(0, cut);
      for (const item of CHANNELS) {
        if (item.id !== channel) continue;
        for (const genre of item.genres) {
          if (genre[0] === typeId) categoryName = genre[1];
        }
      }
    }

    // ac=detail 才会带回封面、备注、标签、简介；ac=list 只有 id/名称，
    // 发现页会变成一排没有封面的文字行。
    const query =
      "ac=detail" + (typeId === "" ? "" : "&t=" + typeId) + "&pg=" + current;
    const result = apiGetAnyBase(query);
    const data = result.data;
    const list = Array.isArray(data.list) ? data.list : [];

    const items = [];
    for (const item of list) {
      const drama = dramaOfBrief(item, categoryName);
      if (drama !== null) items.push(drama);
    }

    // 站点给了 pagecount 与 total，两者都用上更稳
    const pageCount = Number(data.pagecount) || 0;
    const total = Number(data.total) || 0;
    let hasMore;
    if (pageCount > 0) {
      hasMore = current < pageCount;
    } else if (total > 0) {
      hasMore = current * PAGE_SIZE < total;
    } else {
      hasMore = items.length >= PAGE_SIZE;
    }

    return { items: items, hasMore: hasMore };
  },

  detail(sourceId) {
    const id = String(sourceId === null || sourceId === undefined ? "" : sourceId).trim();
    if (id === "" || id.indexOf(":") >= 0) {
      throw new Error(siteName + "剧集标识无效，请刷新列表后重试");
    }

    const result = apiGetAnyBase("ac=detail&ids=" + escapeQuery(id));
    const list = Array.isArray(result.data.list) ? result.data.list : [];
    if (list.length === 0) {
      throw new Error(siteName + "没有找到这部剧，可能已下架");
    }

    const item = list[0];
    const drama = dramaOfDetail(item, "");
    if (drama === null) throw new Error(siteName + "详情数据缺少片名");

    const chapters = chaptersOf(item, id);
    if (chapters.length === 0) {
      throw new Error(siteName + "该剧暂时没有可播放的分集");
    }

    drama.totalEpisode = chapters.length;
    return { drama: drama, chapters: chapters };
  },

  search(page, query) {
    const keyword = String(query === null || query === undefined ? "" : query).trim();
    if (keyword === "") return { items: [], hasMore: false };

    const current = Math.max(1, Number(page) || 1);

    // /api.php/provide/vod/ 的 wd 参数被站点忽略（返回全库），
    // 只有 maccms 的 ajax/suggest 真的按关键词过滤；它固定最多 10 条且不分页。
    const base = resolveBase();
    const url =
      base + "/index.php/ajax/suggest?mid=1&wd=" + escapeQuery(keyword);

    let response;
    try {
      response = host.fetch({
        url: url,
        headers: {
          "User-Agent": desktopUA,
          Accept: "application/json, */*",
          Referer: base + "/",
          "X-Requested-With": "XMLHttpRequest",
        },
        timeoutMs: 18000,
        limit: 1024 * 1024,
        followRedirects: true,
        anyStatus: true,
      });
    } catch (error) {
      throw new Error(siteName + "搜索请求失败，稍后重试");
    }

    if (response.status !== 200) {
      throw new Error(siteName + "搜索返回 HTTP " + response.status + "，稍后重试");
    }

    const body = String(response.body || "").replace(/^\uFEFF/, "");
    let data;
    try {
      data = JSON.parse(body);
    } catch (error) {
      throw new Error(siteName + "搜索没有返回有效数据，稍后重试");
    }

    const list = Array.isArray(data && data.list) ? data.list : [];
    const items = [];
    for (const row of list) {
      const id = String(row && row.id !== undefined ? row.id : "").trim();
      const name = clean(row && row.name);
      if (id === "" || name === "") continue;
      const drama = {
        id: host.dramaId(id),
        source: host.source,
        sourceId: id,
        title: name,
      };
      const cover = absolute("", row.pic);
      if (cover !== "") drama.cover = cover;
      items.push(drama);
    }

    // suggest 无分页：第一页给结果，之后没有更多
    return { items: items, hasMore: false };
  },


  resolveMedia(task) {
    const chapter = (task && task.chapter) || {};
    const address = String(chapter.videoUrl || "").trim();

    if (address === "") {
      throw new Error(siteName + "该集暂无可播放地址，换一集试试");
    }
    if (!/^https?:\/\//i.test(address)) {
      throw new Error(siteName + "播放地址无法识别，换一条线路试试");
    }
    if (!/\.(m3u8|mp4)(\?|$)/i.test(address)) {
      throw new Error(siteName + "该线路给的不是可播放地址，换一条线路试试");
    }

    const referer = resolveBase() + "/";

    // 非本模块负责的 CDN：原样返回，别动别人的地址
    if (!isManagedAddress(address)) {
      return { url: address, referer: referer, quality: qualityFromUrl(address) };
    }

    // 该 CDN 群的清单主机与分片主机都只在 http 下稳定可达：
    // 清单主机 https 多数不通；分片主机只支持 TLS 1.0，播放器走 https 会握手失败。
    // 所以统一降成 http 再取，并把清单里写死 https 的分片地址一并改写。
    const plain = downgrade(address);
    const text = fetchTextAny(plain, referer, 6000);

    if (text === "" || text.indexOf("#EXTM3U") !== 0) {
      // 取不到清单时直接交出原地址：播放器自己可能能拉通，别把地址吞掉
      return { url: address, referer: referer, quality: qualityFromUrl(address) };
    }

    if (isMaster(text)) {
      const variants = variantListOf(text, plain);
      variants.sort((a, b) => b.quality - a.quality);
      const top = variants.length > 0 ? variants[0] : null;
      const target = top !== null ? top.url : bestVariant(text, plain);
      if (target === "") return { url: plain, referer: referer, quality: qualityFromUrl(plain) };

      const variantText = fetchTextAny(target, referer, 12000);
      const media = {
        url: target,
        referer: referer,
        quality: top !== null && top.quality > 0 ? top.quality : qualityFromUrl(target),
      };
      // 只有一个码率时不造 variants，避免清晰度菜单里出现一条「未知」
      if (variants.length > 1) media.variants = variants;
      if (variantText !== "" && variantText.indexOf("#EXTM3U") === 0) {
        media.playlist = fixPlaylist(variantText, target);
      }
      return media;
    }

    return {
      url: plain,
      referer: referer,
      quality: qualityFromUrl(plain),
      playlist: fixPlaylist(text, plain),
    };
  },
};
