// 茶杯狐狸 · guoapp 站源模块
//
// 站点形态：苹果 CMS v10
//   列表  index.php/ajax/data?mid=1&tid=<分类>&limit=20&page=<页>   JSON
//   详情  /vos/<id>.html                                            HTML（含分集）
//   播放  /play/<id>-<sid>-<nid>.html                               HTML（player_aaaa）
//   搜索  /vodsearch/<关键词>----------<页>---.html                 HTML
//
// 结构：常量 → 工具 → 取数 → 解析 → 导出
// 运行在 goja：没有 fetch / URL / Buffer / console / async / Promise。

// ========== 【常量】 ==========

const site = "https://www.cupfox7.com";
const siteName = "茶杯狐狸";
const deskUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36";
const listTtl = 5 * 60 * 1000;
const searchPageLimit = 100;
const pageSize = 20;

// 分类 id 用站点 tid，会写进用户数据，发布后不能改
// 分组按站点首页导航（/cupfox/fenlei1..4.html）+ 各频道 /vodshow/ 的「按类型」筛选块取：
//   电影 8 项、电视剧 8 项、综艺 4 项 + 动漫 5 项（综艺不足五项，与动漫并组）、综合 5 项
// 站点的「动画片」标签实测 0 条（/vodshow/donghuapian.html 共检索到 0 条结果），不收
const baseCategories = [
  { id: "1", name: "电影", group: "综合频道" },
  { id: "2", name: "电视剧", group: "综合频道" },
  { id: "3", name: "综艺", group: "综合频道" },
  { id: "4", name: "动漫", group: "综合频道" },
  { id: "all", name: "全部影片", group: "综合频道", tid: "19" },
  { id: "6", name: "动作片", group: "电影" },
  { id: "7", name: "喜剧片", group: "电影" },
  { id: "8", name: "爱情片", group: "电影" },
  { id: "9", name: "科幻片", group: "电影" },
  { id: "10", name: "恐怖片", group: "电影" },
  { id: "11", name: "剧情片", group: "电影" },
  { id: "12", name: "战争片", group: "电影" },
  { id: "31", name: "记录片", group: "电影" },
  { id: "13", name: "国产剧", group: "电视剧" },
  { id: "14", name: "港剧", group: "电视剧" },
  { id: "33", name: "台湾剧", group: "电视剧" },
  { id: "15", name: "日剧", group: "电视剧" },
  { id: "16", name: "韩剧", group: "电视剧" },
  { id: "29", name: "欧美剧", group: "电视剧" },
  { id: "30", name: "泰剧", group: "电视剧" },
  { id: "34", name: "海外剧", group: "电视剧" },
  { id: "20", name: "大陆综艺", group: "综艺动漫" },
  { id: "21", name: "日韩综艺", group: "综艺动漫" },
  { id: "22", name: "港台综艺", group: "综艺动漫" },
  { id: "23", name: "欧美综艺", group: "综艺动漫" },
  { id: "24", name: "国产动漫", group: "综艺动漫" },
  { id: "25", name: "日韩动漫", group: "综艺动漫" },
  { id: "26", name: "欧美动漫", group: "综艺动漫" },
  { id: "36", name: "港台动漫", group: "综艺动漫" },
  { id: "27", name: "海外动漫", group: "综艺动漫" },
];

// ========== 【工具】 ==========

function clean(text) {
  return String(text === undefined || text === null ? "" : text).replace(/\s+/g, " ").trim();
}

function message(error) {
  var text = error && error.message ? String(error.message) : String(error);
  return text.length > 160 ? text.slice(0, 160) : text;
}

// 实体反转义 + 去标签 + 压空白
function unescapeText(text) {
  var value = String(text === undefined || text === null ? "" : text);
  value = value.replace(/&nbsp;/gi, " ").replace(/&amp;/gi, "&").replace(/&lt;/gi, "<");
  value = value.replace(/&gt;/gi, ">").replace(/&quot;/gi, "\"").replace(/&#39;/g, "'");
  value = value.replace(/&ldquo;|&rdquo;/g, "\"").replace(/&hellip;/g, "…").replace(/&mdash;/g, "—");
  value = value.replace(/&#(\d{2,5});/g, function (whole, num) {
    var code = Number(num);
    return code > 0 && code < 65536 ? String.fromCharCode(code) : whole;
  });
  return value;
}

function stripTags(text) {
  // 站点常见双层转义（&amp;nbsp;），连解两次再剥标签
  var value = unescapeText(unescapeText(String(text === undefined || text === null ? "" : text)));
  value = value.replace(/<br\s*\/?>/gi, " ").replace(/<[^>]*>/g, " ");
  value = unescapeText(value);
  return clean(value);
}

// 简介限长：detail 的 intro 不超过 600 字
function truncateText(text, max) {
  var value = clean(text);
  if (max <= 0 || value.length <= max) return value;
  return value.slice(0, max).replace(/[\s，、]+$/, "") + "…";
}

function attr(node, name) {
  return (node && node.attrs && node.attrs[String(name).toLowerCase()]) || "";
}

function nodeText(node) {
  if (!node) return "";
  if (!node.tag) return node.text || "";
  var text = "";
  var children = node.children || [];
  for (var i = 0; i < children.length; i++) text += nodeText(children[i]);
  return text;
}

function collect(node, predicate, out) {
  out = out || [];
  if (node && node.tag && predicate(node)) out.push(node);
  var children = (node && node.children) || [];
  for (var i = 0; i < children.length; i++) collect(children[i], predicate, out);
  return out;
}

function first(node, predicate) {
  var found = collect(node, predicate);
  return found.length > 0 ? found[0] : null;
}

function classTokens(node) {
  var value = attr(node, "class");
  return value === "" ? [] : value.split(/\s+/);
}

function hasClass(node, name) {
  return classTokens(node).indexOf(name) >= 0;
}

function hasAnyClass(node, names) {
  var tokens = classTokens(node);
  for (var i = 0; i < names.length; i++) if (tokens.indexOf(names[i]) >= 0) return true;
  return false;
}

function absolute(address) {
  var value = clean(address);
  if (value === "") return "";
  if (value.indexOf("//") === 0) return "https:" + value;
  if (/^https?:\/\//i.test(value)) return value;
  return host.resolveUrl(site + "/", value);
}

function readState(name) {
  try {
    var raw = host.loadState(name);
    if (!raw) return {};
    var value = JSON.parse(raw);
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

// ========== 【取数】 ==========

function fetchHtml(path, referer) {
  var address = path.indexOf("http") === 0 ? path : site + path;
  var response = null;
  try {
    response = host.fetchText({
      url: address,
      referer: referer || site + "/",
      userAgent: deskUA,
    });
  } catch (error) {
    var reason = message(error);
    if (/404/.test(reason)) throw new Error(siteName + "找不到该内容，可能已下架");
    throw new Error(siteName + "请求失败：" + reason);
  }
  var body = response && response.body ? String(response.body) : "";
  if (body.length < 200) {
    throw new Error(siteName + "返回内容异常，可能站点维护中");
  }
  return body;
}

function fetchJson(path, referer) {
  var text = fetchHtml(path, referer);
  try {
    return JSON.parse(text);
  } catch (error) {
    throw new Error(siteName + "返回的内容不是 JSON");
  }
}

function categoryEntry(category) {
  var value = clean(category);
  for (var i = 0; i < baseCategories.length; i++) {
    if (baseCategories[i].id === value) return baseCategories[i];
  }
  return null;
}

// 分类 id → 站点 tid。「all」走 tid=19（站点「全部」聚合，54663 条，真分页）
function categoryTid(category) {
  var entry = categoryEntry(category);
  if (entry === null) return baseCategories[0].tid || "1";
  return entry.tid || entry.id;
}

// ========== 【解析】列表（JSON） ==========

function yearOf(item) {
  return clean(item.vod_year);
}

function episodeCountOf(text, fallback) {
  var value = String(text || "");
  var match = /(\d{1,4})\s*(?:集|话|期)/.exec(value);
  if (match) return Number(match[1]);
  match = /(\d{1,4})/.exec(value);
  if (match) return Number(match[1]);
  return Number(fallback) || 0;
}

function statusOf(text) {
  var value = String(text || "");
  if (/完结|全集|全\d+集|已完/.test(value)) return "finished";
  if (/更新|连载|第\d+/.test(value)) return "ongoing";
  return "";
}

function categoryNameOf(item) {
  var info = item && item.type;
  if (info && typeof info === "object" && info.type_name) return clean(info.type_name);
  return clean(item && item.vod_class);
}

function dramaFromJson(item, fallbackCategory) {
  var sourceId = clean(item.vod_id || item.id);
  if (sourceId === "") return null;
  var title = clean(item.vod_name) || clean(item.vod_sub) || sourceId;
  var remarks = clean(item.vod_remarks);
  var intro = stripTags(item.vod_blurb) || stripTags(item.vod_content);
  var total = Number(item.vod_total) || episodeCountOf(remarks, 0);
  var status = statusOf(remarks) || (Number(item.vod_isend) === 1 ? "finished" : "");

  var drama = {
    id: host.dramaId(sourceId),
    source: host.source,
    sourceId: sourceId,
    title: title,
    name: title,
    cover: absolute(item.vod_pic || item.vod_pic_thumb),
    intro: intro,
    desc: intro,
    categoryName: categoryNameOf(item) || fallbackCategory || "",
    onlineDate: yearOf(item),
    badge: remarks,
    releaseStatus: status || undefined,
  };
  if (total > 0) drama.totalEpisode = total;
  var hits = Number(item.vod_hits);
  if (hits > 0) drama.heat = String(hits);
  var score = Number(item.vod_score);
  if (score > 0) drama.score = String(score);
  return drama;
}

function listFromJson(data, fallbackCategory) {
  var list = data && data.list && data.list.length ? data.list : [];
  var items = [];
  for (var i = 0; i < list.length; i++) {
    var drama = dramaFromJson(list[i], fallbackCategory);
    if (drama) items.push(drama);
  }
  return items;
}

// ========== 【解析】列表（HTML 卡片，搜索用） ==========

function dramaFromCard(box, fallbackCategory) {
  var link = first(box, function (node) {
    return node.tag === "a" && /\/vos\/\d+\.html/.test(attr(node, "href"));
  });
  if (!link) return null;
  var match = /\/vos\/(\d+)\.html/.exec(attr(link, "href"));
  if (!match) return null;
  var sourceId = match[1];
  var title = unescapeText(clean(attr(link, "title")));
  if (title === "") {
    var nameNode = first(box, function (node) { return hasClass(node, "title"); });
    title = stripTags(nodeText(nameNode));
  }
  if (title === "") title = sourceId;

  var kindNode = first(box, function (node) { return hasClass(node, "pic-text1"); });
  var remarkNode = first(box, function (node) { return hasClass(node, "pic-text"); });
  var kind = stripTags(nodeText(kindNode));
  var remarks = stripTags(nodeText(remarkNode));
  var total = episodeCountOf(remarks, 0);
  var status = statusOf(remarks);

  var drama = {
    id: host.dramaId(sourceId),
    source: host.source,
    sourceId: sourceId,
    title: title,
    name: title,
    cover: absolute(attr(link, "data-original") || attr(link, "src")),
    categoryName: kind || fallbackCategory || "",
    badge: remarks,
    releaseStatus: status || undefined,
  };
  if (total > 0) drama.totalEpisode = total;
  return drama;
}

function listFromHtml(html, fallbackCategory) {
  var tree = host.parseHtml(html);
  var boxes = collect(tree, function (node) { return hasClass(node, "stui-vodlist__box"); });
  var items = [];
  var seen = {};
  for (var i = 0; i < boxes.length; i++) {
    var drama = dramaFromCard(boxes[i], fallbackCategory);
    if (!drama || seen[drama.sourceId]) continue;
    seen[drama.sourceId] = true;
    items.push(drama);
  }
  return items;
}

// ========== 【解析】详情 ==========

function parseInfoRows(detailNode) {
  var info = { categoryName: "", area: "", year: "", state: "", updated: "", director: "", actors: "" };
  var rows = collect(detailNode, function (node) { return node.tag === "p"; });
  for (var i = 0; i < rows.length; i++) {
    var line = stripTags(nodeText(rows[i]));
    if (line === "") continue;
    if (/^类型[:：]/.test(line)) {
      var pieces = line.split(/\s*\/\s*/);
      for (var p = 0; p < pieces.length; p++) {
        var piece = pieces[p];
        if (/^类型[:：]/.test(piece)) info.categoryName = clean(piece.replace(/^类型[:：]/, ""));
        else if (/^地区[:：]/.test(piece)) info.area = clean(piece.replace(/^地区[:：]/, ""));
        else if (/^年份[:：]/.test(piece)) info.year = clean(piece.replace(/^年份[:：]/, ""));
      }
      continue;
    }
    if (/^状态[:：]/.test(line)) { info.state = clean(line.replace(/^状态[:：]/, "")); continue; }
    if (/^更新[:：]/.test(line)) { info.updated = clean(line.replace(/^更新[:：]/, "")); continue; }
    if (/^导演[:：]/.test(line)) { info.director = clean(line.replace(/^导演[:：]/, "")); continue; }
    if (/^主演[:：]/.test(line)) { info.actors = clean(line.replace(/^主演[:：]/, "")); continue; }
  }
  return info;
}

function parseIntro(tree) {
  var longNode = first(tree, function (node) { return hasClass(node, "detail-content"); });
  var shortNode = first(tree, function (node) { return hasClass(node, "detail-sketch"); });
  var longText = stripTags(nodeText(longNode));
  if (longText !== "") return longText;
  return stripTags(nodeText(shortNode));
}

function parseCover(tree) {
  var thumb = first(tree, function (node) { return hasClass(node, "stui-content__thumb"); });
  if (thumb) {
    var image = first(thumb, function (node) { return node.tag === "img"; });
    var address = attr(image, "data-original") || attr(image, "src");
    if (address !== "") return absolute(address);
  }
  var anyImage = first(tree, function (node) {
    return node.tag === "img" && (attr(node, "data-original") || "").indexOf("/upload/") >= 0;
  });
  return anyImage ? absolute(attr(anyImage, "data-original")) : "";
}

function parseChapters(tree, sourceId) {
  var lineNames = {};
  var tabLinks = collect(tree, function (node) {
    return node.tag === "a" && /^#playlist\d+$/.test(attr(node, "href"));
  });
  for (var t = 0; t < tabLinks.length; t++) {
    var anchor = String(attr(tabLinks[t], "href")).slice(1);
    lineNames[anchor] = stripTags(nodeText(tabLinks[t])) || anchor;
  }

  var panes = collect(tree, function (node) {
    return node.tag === "div" && /^playlist\d+$/.test(attr(node, "id"));
  });
  // 多线路判据是「线路块数量 > 1」，不是「单块链接数 > 1」（剧场版每条线路只有 1 集）
  var multiLine = panes.length > 1;
  var chapters = [];
  var seen = {};
  for (var p = 0; p < panes.length; p++) {
    var paneId = attr(panes[p], "id");
    var lineName = lineNames[paneId] || ("线路" + (p + 1));
    var links = collect(panes[p], function (node) {
      return node.tag === "a" && /\/play\/\d+-\d+-\d+\.html/.test(attr(node, "href"));
    });
    for (var i = 0; i < links.length; i++) {
      var href = attr(links[i], "href");
      var match = /\/play\/(\d+)-(\d+)-(\d+)\.html/.exec(href);
      if (!match) continue;
      var sid = match[2];
      var nid = match[3];
      // 线路 × 集 全展开：去重只看「同一条线路的同一集」，否则多线路会被削成一条
      var key = sid + "-" + nid;
      if (seen[key]) continue;
      seen[key] = true;
      var rawTitle = stripTags(nodeText(links[i])) || ("第 " + (Number(nid) || i + 1) + " 集");
      chapters.push({
        id: host.chapterId(sourceId, key),
        source: host.source,
        title: multiLine ? (lineName + " \u00b7 " + rawTitle) : rawTitle,
        currentEpisode: episodeCountOf(rawTitle, Number(nid) || i + 1),
        pageUrl: absolute(href),
        referer: site + "/",
      });
    }
  }
  chapters.sort(function (left, right) {
    return Number(left.currentEpisode) - Number(right.currentEpisode);
  });
  return chapters;
}

function parseDetail(html, sourceId) {
  var tree = host.parseHtml(html);
  var detailNode = first(tree, function (node) { return hasClass(node, "stui-content__detail"); }) || tree;
  var heading = first(detailNode, function (node) { return node.tag === "h1"; });
  var title = stripTags(nodeText(heading));
  if (title === "") title = "影片 " + sourceId;

  var info = parseInfoRows(detailNode);
  var intro = truncateText(parseIntro(tree), 600);
  var chapters = parseChapters(tree, sourceId);
  var status = statusOf(info.state);

  var drama = {
    id: host.dramaId(sourceId),
    source: host.source,
    sourceId: sourceId,
    title: title,
    name: title,
    cover: parseCover(tree),
    intro: intro,
    desc: intro,
    categoryName: info.categoryName,
    onlineDate: info.year,
    badge: info.state,
    releaseStatus: status || undefined,
  };
  var tags = [];
  var pieces = info.categoryName.split(/\s*[\/、,，]\s*/);
  for (var i = 0; i < pieces.length; i++) if (clean(pieces[i]) !== "") tags.push(clean(pieces[i]));
  if (info.area !== "") tags.push(info.area);
  if (tags.length > 0) drama.tags = tags;
  if (chapters.length > 0) drama.totalEpisode = chapters.length;

  return { drama: drama, chapters: chapters };
}

// ========== 【解析】播放 ==========

function decodeMaybeBase64(value) {
  var text = String(value || "");
  if (!/^[A-Za-z0-9+/=]{16,}$/.test(text)) return "";
  try {
    var bytes = host.base64Decode(text);
    var decoded = host.utf8Decode(bytes);
    return /^https?:\/\//i.test(decoded) ? decoded : "";
  } catch (error) {
    return "";
  }
}

function parsePlay(html) {
  var url = "";
  var from = "";
  var match = /var\s+player_aaaa\s*=\s*(\{[\s\S]*?\})\s*<\/script>/.exec(html);
  if (match) {
    var data = null;
    try {
      data = JSON.parse(match[1]);
    } catch (error) {
      data = null;
    }
    if (data) {
      url = String(data.url === undefined || data.url === null ? "" : data.url);
      from = clean(data.from);
      url = url.replace(/\\\//g, "/");
      if (!/^https?:\/\//i.test(url)) {
        var tail = url.indexOf("$") >= 0 ? url.slice(url.indexOf("$") + 1) : url;
        url = decodeMaybeBase64(tail) || decodeMaybeBase64(url);
      }
    } else {
      var raw = /"url"\s*:\s*"([^"]*)"/.exec(match[1]);
      if (raw) url = raw[1].replace(/\\\//g, "/");
      var rawFrom = /"from"\s*:\s*"([^"]*)"/.exec(match[1]);
      if (rawFrom) from = clean(rawFrom[1]);
    }
  }
  if (!/^https?:\/\//i.test(url)) {
    var direct = /https?:\/\/[^\s"'<>\\]+\.(?:m3u8|mp4)[^\s"'<>\\]*/.exec(html);
    if (direct) url = direct[0];
  }
  if (!/^https?:\/\//i.test(url)) {
    throw new Error(siteName + "该集暂无可播放地址，可能已下架");
  }
  return { url: url, from: from };
}

// ========== 【解析】清晰度 ==========

// 画面高度折算清晰度档：常规比例按高度，超宽银幕（高/宽 < 0.5）按宽度档
// 实测清单：RESOLUTION=1280x720 → 720；1920x1040 → 1080；1080x458 → 1080
function qualityTier(value) {
  const tiers = [144, 240, 360, 480, 540, 720, 1080, 1440, 2160];
  const size = Number(value) || 0;
  if (size <= 0) return 0;
  for (const tier of tiers) if (Math.abs(size - tier) <= tier * 0.12) return tier;
  return 0;
}

// 清晰度按画面高度取标准档（±12% 内归到最近的档）。
// 对不上标准档的分辨率（如 1080x608）回 0：不显示标签，而不是编一个 608P。
function qualityOf(width, height) {
  const byHeight = qualityTier(height);
  if (byHeight > 0) return byHeight;
  if (Number(width) > 0 && Number(width) === Number(height)) return qualityTier(width);
  return 0;
}

function playListOf(address, referer) {
  try {
    var response = host.fetchPlaylist({ url: address, referer: referer });
    return String((response && response.playlist) || "");
  } catch (error) {
    return "";
  }
}

// master 展开：每个 #EXT-X-STREAM-INF 一条；没有 STREAM-INF 返回空
function variantsOf(playlist, address) {
  var lines = String(playlist || "").split(/\r?\n/);
  var pending = "";
  var out = [];
  for (var i = 0; i < lines.length; i++) {
    var line = clean(lines[i]);
    if (line === "") continue;
    if (line.indexOf("#EXT-X-STREAM-INF") === 0) {
      pending = line;
      continue;
    }
    if (line.charAt(0) === "#" || pending === "") continue;
    var resolution = /RESOLUTION=(\d+)x(\d+)/i.exec(pending);
    var quality = resolution ? qualityOf(resolution[1], resolution[2]) : 0;
    out.push({
      url: absolute(host.resolveUrl(address, line)),
      referer: site + "/",
      quality: quality,
      qualityLabel: quality > 0 ? quality + "P" : "",
    });
    pending = "";
  }
  out.sort(function (left, right) {
    return Number(right.quality) - Number(left.quality);
  });
  return out;
}

// ========== 【导出】 ==========

module.exports = {
  validCategory: function (category) {
    var value = clean(category);
    if (value === "") return true;
    for (var i = 0; i < baseCategories.length; i++) if (baseCategories[i].id === value) return true;
    return false;
  },

  categories: function (force) {
    if (!force) {
      var cached = host.cacheGet("categories");
      if (cached !== null) {
        try {
          var parsed = JSON.parse(cached);
          if (parsed && parsed.length > 0) return parsed;
        } catch (error) {
          host.log(siteName + "分类缓存损坏，重新生成");
        }
      }
    }
    var items = [];
    for (var i = 0; i < baseCategories.length; i++) {
      items.push({
        id: baseCategories[i].id,
        name: baseCategories[i].name,
        group: baseCategories[i].group,
      });
    }
    try {
      host.cacheSet("categories", JSON.stringify(items), 12 * 3600 * 1000);
    } catch (error) {
      host.log(siteName + "分类缓存写入失败：" + message(error));
    }
    return items;
  },

  catalogPage: function (page, category) {
    var current = Math.max(1, Math.floor(Number(page) || 1));
    var selected = clean(category);
    if (!this.validCategory(selected)) {
      throw new Error(siteName + "没有分类 " + selected);
    }
    var tid = categoryTid(selected);
    var key = "list-" + tid + "-" + current;
    var data = null;
    var cached = host.cacheGet(key);
    if (cached !== null) {
      try {
        data = JSON.parse(cached);
      } catch (error) {
        data = null;
      }
    }
    if (!data) {
      data = fetchJson("/index.php/ajax/data?mid=1&tid=" + tid + "&limit=" + pageSize + "&page=" + current);
      try {
        host.cacheSet(key, JSON.stringify(data), listTtl);
      } catch (error) {
        host.log(siteName + "列表缓存写入失败：" + message(error));
      }
    }
    if (!data || Number(data.code) !== 1) {
      throw new Error(siteName + "列表接口返回异常");
    }

    var entry = categoryEntry(selected) || categoryEntry("");
    var fallbackName = entry === null ? "" : entry.name;
    var items = listFromJson(data, fallbackName);
    var pageCount = Number(data.pagecount) || 0;

    var signature = "";
    for (var i = 0; i < items.length; i++) signature += items[i].sourceId + "|";
    var stateName = "page-" + tid;
    var previous = readState(stateName);
    var repeated = previous.page === current - 1 && previous.signature === signature && signature !== "";
    writeState(stateName, { page: current, signature: signature });

    var hasMore = items.length > 0 && !repeated;
    if (pageCount > 0) hasMore = hasMore && current < pageCount;
    return { items: items, hasMore: hasMore };
  },

  search: function (page, query) {
    var keyword = clean(query);
    var current = Math.max(1, Math.floor(Number(page) || 1));
    if (keyword === "" || current > searchPageLimit) {
      return { items: [], hasMore: false };
    }
    var path = "/vodsearch/" + encodeURIComponent(keyword) + "----------" + current + "---.html";
    var html = fetchHtml(path, site + "/");
    var items = listFromHtml(html, "");
    var hasNext = new RegExp("----------" + (current + 1) + "---\\.html").test(html);
    var hasMore = items.length > 0 && (hasNext || items.length >= 12);
    if (current > 1 && items.length === 0) hasMore = false;
    return { items: items, hasMore: hasMore };
  },

  detail: function (sourceId) {
    var id = clean(sourceId);
    if (id === "") throw new Error(siteName + "影片 ID 为空");
    var html = fetchHtml("/vos/" + id + ".html", site + "/");
    var parsed = parseDetail(html, id);
    if (parsed.chapters.length === 0) {
      throw new Error(siteName + "该剧暂时没有可播放的分集");
    }
    return { drama: parsed.drama, chapters: parsed.chapters };
  },

  resolveMedia: function (task) {
    var chapter = (task && task.chapter) || {};
    var dramaIdText = String((task && task.dramaId) || chapter.id || "");
    var parts = dramaIdText.split(":");
    var sourceId = parts.length >= 2 ? clean(parts[1]) : "";
    var chapterParts = String(chapter.id || "").split(":");
    var key = chapterParts.length >= 3 ? clean(chapterParts.slice(2).join(":")) : "";

    var pageUrl = clean(chapter.pageUrl || chapter.videoUrl);
    if (pageUrl === "" && sourceId !== "" && key !== "") {
      pageUrl = site + "/play/" + sourceId + "-" + key + ".html";
    }
    if (pageUrl === "") {
      throw new Error(siteName + "播放信息无效，请刷新详情后重试");
    }

    var html = fetchHtml(pageUrl, site + "/");
    var media = parsePlay(html);
    var referer = site + "/";
    var playlist = playListOf(media.url, referer);
    var variants = playlist === "" ? [] : variantsOf(playlist, media.url);
    // 真多码率才给 variants；单档 master 只回 quality；普通清单 quality 0
    if (variants.length > 1) {
      return Object.assign({}, variants[0], { variants: variants });
    }
    var quality = variants.length === 1 ? variants[0].quality : 0;
    var result = { url: media.url, referer: referer, quality: quality };
    if (quality > 0) result.qualityLabel = quality + "P";
    return result;
  },
};
