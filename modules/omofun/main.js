// OmoFun 动漫 站源模块
// 形态：传统 HTML 站（4K动漫模板），四线路镜像
// 取流：播放页给 videoid（url 字段 URL 编码 + encrypt:1），交给站点自己的网页播放器解出真地址
// 搜索：站点有「系统安全验证」防护，需先 POST verify_check 拿 PHPSESSID
// 内置兜底线路（发布页当前 4 条）。发布页换域名时，改这里即可。
const siteSeeds = [
  "https://cn.agekkkk.com",
  "https://cn.211dm.com",
  "https://www.omofuns.com",
  "https://cn.233dm.com",
];
// 发布页（线路集合就在这个页面里）
const publishPages = ["https://fb.omoo.tv/", "https://fb.omoo.com/"];
const lineStateName = "lines";
const siteName = "OmoFun";
const stateName = "site";
const baseCacheAge = 3 * 3600 * 1000;
const baseFailCooldown = 15 * 60 * 1000;
const pageSize = 36;
const maxPages = 500;

// 站点自己的播放器：解 videoid -> 真实地址，并自带弹幕
const playerHosts = [
  "https://art.v2player.top:8989/player/?",
  "https://low.v2player.top:8989/player/?",
];
// 播放器解析结果里的图片/片段主域
const mediaHome = "https://as.cfhls.top/";
// 站点自带弹幕接口（POST JSON：vid=dmid, sid, nid）
const DANMAKU_API = "https://danmu.v2player.top:8989/cxvbsfhapi.php/barrage/index";

const mobileUA =
  "Mozilla/5.0 (Linux; Android 13; SM-G991B) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36";

// 分类：站点真实分区就是 6 个（/type/1|2|3|4|5|24.html，标题分别为
// 日漫/国漫/美漫/特摄/动画/剧场），全部覆盖；统一挂在「动漫分区」二级下。
// 年份（?year=）与排序（?by=hits|time|score）只在该分区内生效，没有全站合流入口；
// 全站筛选页 /show/... 被混淆 JS 挑战拦住（带 PHPSESSID 也是 系统安全验证），故不凭空造年份分类。
const categoryGroup = "动漫分区";
const categories = [
  { id: "t1", name: "日漫", group: categoryGroup, typeId: 1 },
  { id: "t2", name: "国漫", group: categoryGroup, typeId: 2 },
  { id: "t5", name: "动画", group: categoryGroup, typeId: 5 },
  { id: "t24", name: "剧场", group: categoryGroup, typeId: 24 },
  { id: "t4", name: "特摄", group: categoryGroup, typeId: 4 },
  { id: "t3", name: "美漫", group: categoryGroup, typeId: 3 },
];

// verify_check 的混淆密钥（站点用它对时间戳做异或再 base64）
const VERIFY_KEY = [78, 63, 169, 194, 18, 125, 136, 239, 85, 170, 11, 205, 222, 173, 190, 239];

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

// ---------- 线路 ----------
function usableBase(base) {
  return typeof base === "string" && /^https:\/\/[a-z0-9][a-z0-9.-]{2,80}$/i.test(base);
}

function probeBase(base) {
  if (!usableBase(base)) return "";
  try {
    const response = host.fetch({
      url: base + "/",
      headers: { "User-Agent": mobileUA, Referer: base + "/" },
      timeoutMs: 10000,
      limit: 700 * 1024,
      followRedirects: true,
      anyStatus: true,
    });
    if (response.status < 200 || response.status >= 400) return "";
    const body = String(response.body || "");
    if (body.length < 20000) return "";
    if (body.indexOf("/anime/") < 0) return "";
    return base;
  } catch (error) {
    return "";
  }
}

// 线路池：换源面板抓到的优先，退回内置
function storedLines() {
  const state = readState(lineStateName);
  const list = state.list;
  if (list && typeof list === "object" && list.length >= 0) {
    const out = [];
    for (const item of list) {
      const base = usableBase(String(item)) ? String(item).replace(/\/+$/, "") : "";
      if (base !== "" && out.indexOf(base) < 0) out.push(base);
    }
    if (out.length > 0) return out;
  }
  return siteSeeds.slice(0);
}

function storeLines(lines) {
  host.exclusive(() => {
    const state = readState(lineStateName);
    state.list = lines.slice(0, 20);
    state.at = Date.now();
    writeState(lineStateName, state);
  });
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
  const granted = clean(host.preferredSite());
  if (usableBase(granted)) push(granted);
  if (typeof state.base === "string") push(state.base);
  for (const base of state.bases || []) push(base);
  for (const base of storedLines()) push(base);
  if (order.length === 0) {
    if (typeof state.base === "string") order.push(state.base);
    for (const base of storedLines()) if (order.indexOf(base) < 0) order.push(base);
  }
  return order;
}

function currentSite() {
  const granted = clean(host.preferredSite());
  if (usableBase(granted)) return granted;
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

// ---------- 系统安全验证 ----------
// 站点对搜索等入口有防护：直接请求会返回「系统安全验证」页。
// 绕过方式：把「毫秒时间戳逐字节异或固定密钥后 base64」作为 i 参数 POST 到 verify_check，
// 服务端下发 PHPSESSID，之后带该 Cookie 请求即可正常返回结果。
function verifyToken() {
  let raw = String(Date.now());
  let mixed = "";
  for (let index = 0; index < raw.length; index++) {
    const code = raw.charCodeAt(index) & 255;
    mixed += String.fromCharCode(code ^ VERIFY_KEY[index % VERIFY_KEY.length]);
  }
  // 必须用逐字节 base64：host.base64Encode 走 UTF-8，
  // 异或后会有 >127 的字节被编成两字节，服务端判定 token 非法并重置连接
  return manualBase64(mixed);
}

function manualBase64(input) {
  const table = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  let out = "";
  for (let index = 0; index < input.length; index += 3) {
    const a = input.charCodeAt(index) & 255;
    const b = index + 1 < input.length ? input.charCodeAt(index + 1) & 255 : null;
    const c = index + 2 < input.length ? input.charCodeAt(index + 2) & 255 : null;
    const n = (a << 16) | ((b || 0) << 8) | (c || 0);
    out += table.charAt((n >> 18) & 63) + table.charAt((n >> 12) & 63) +
      (b === null ? "=" : table.charAt((n >> 6) & 63)) +
      (c === null ? "=" : table.charAt(n & 63));
  }
  return out;
}

function looksBlocked(body) {
  const text = String(body || "");
  if (text === "") return true;
  return text.indexOf("系统安全验证") >= 0 || text.indexOf("verify_check") >= 0;
}

// 拿到可用的 Cookie（每次调用重新取，站点 cookie 有效期不长）
function grabCookie(base) {
  try {
    const response = host.fetch({
      method: "POST",
      url: base + "/index.php/ajax/verify_check?type=search",
      headers: {
        "User-Agent": mobileUA,
        "Content-Type": "application/x-www-form-urlencoded",
        Referer: base + "/",
      },
      body: "i=" + encodeURIComponent(verifyToken()),
      timeoutMs: 12000,
      limit: 64 * 1024,
      followRedirects: true,
      anyStatus: true,
    });
    const text = String(response.body || "");
    if (text.indexOf('"code":1') < 0 && text.indexOf('"code": 1') < 0) return "";
    // 从 Set-Cookie 里取 PHPSESSID
    const cookie = responseHeaderCookie(response);
    return cookie;
  } catch (error) {
    return "";
  }
}

// host.fetch 的响应头形态不完全统一，这里兼容几种取法
function responseHeaderCookie(response) {
  const headers = (response && (response.headers || response.header)) || null;
  if (headers === null) return "";
  const read = (name) => {
    if (typeof headers.get === "function") {
      const value = headers.get(name);
      return value === null || value === undefined ? "" : String(value);
    }
    const key = String(name).toLowerCase();
    for (const name2 of Object.keys(headers)) {
      if (String(name2).toLowerCase() === key) return String(headers[name2]);
    }
    return "";
  };
  let raw = read("Set-Cookie") || read("set-cookie");
  if (raw === "") return "";
  // host.fetch 的头值可能是数组（多值头），转成字符串再匹配
  if (Object.prototype.toString.call(raw) === "[object Array]") raw = raw.join("; ");
  raw = String(raw);
  const match = /PHPSESSID=([^;,\s]+)/.exec(raw);
  return match ? "PHPSESSID=" + match[1] : "";
}

// 简介清洗：解实体、去 &nbsp; 与零宽字符，压空白后截到 600 字
function cleanIntro(text) {
  let value = decodeEntities(text)
    .replace(/&nbsp;/gi, " ")
    .replace(/[\u200b-\u200f\u2028\u2029\ufeff]/g, "")
    .replace(/\s+/g, " ")
    .trim();
  if (value.length > 600) value = value.slice(0, 600).trim();
  return value;
}

// ---------- 取页面 ----------
function fetchPage(path, needCookie) {
  const tried = [];
  let lastError = null;

  for (const base of candidateBases()) {
    if (tried.indexOf(base) >= 0) continue;
    tried.push(base);
    try {
      const headers = { "User-Agent": mobileUA, Referer: base + "/" };
      if (needCookie) {
        const cookie = grabCookie(base);
        if (cookie !== "") headers.Cookie = cookie;
      }
      let body = requestText(base + path, headers);

      // 命中安全验证：换 cookie 重试一次
      if (looksBlocked(body)) {
        const cookie = grabCookie(base);
        if (cookie !== "") {
          headers.Cookie = cookie;
          body = requestText(base + path, headers);
        }
      }
      if (looksBlocked(body)) throw new Error("被安全验证拦截");
      if (body.length < 2000) throw new Error("页面过短");

      if (base !== readState(stateName).base) rememberBase(base, candidateBases().concat([base]));
      return body;
    } catch (error) {
      lastError = error;
      markFailed(base);
    }
  }
  throw new Error(siteName + "所有线路都打不开：" + message(lastError || ""));
}

function requestText(url, headers) {
  const response = host.fetch({
    url: url,
    headers: headers,
    timeoutMs: 18000,
    limit: 3 * 1024 * 1024,
    followRedirects: true,
    anyStatus: true,
  });
  if (response.status < 200 || response.status >= 400) throw new Error("HTTP " + response.status);
  return String(response.body || "");
}

// ---------- 列表解析 ----------
function parseCards(html) {
  const tree = host.parseHtml(html);

  // 卡片：a[href=/anime/<hash>.html]，标题在 title 属性，封面在 data-original
  const links = collect(tree, (node) => node.tag === "a" &&
    /\/anime\/[a-f0-9]{16,40}\.html/.test(attr(node, "href")));

  const items = [];
  const seen = {};
  for (const link of links) {
    const found = /\/anime\/([a-f0-9]{16,40})\.html/.exec(attr(link, "href"));
    if (!found) continue;
    const sourceId = found[1];
    if (seen[sourceId]) continue;

    // 标题：title 属性优先，其次卡片里的标题节点
    let title = clean(decodeEntities(attr(link, "title")));
    if (title === "") {
      const heading = first(link, (node) => node.tag === "h3" || node.tag === "h4" ||
        hasClass(node, "title"));
      if (heading) title = clean(nodeText(heading));
    }
    if (title === "") title = clean(nodeText(link));
    if (title === "") title = siteName + " " + sourceId;

    // 封面：该模板把 data-original 直接挂在 <a> 上，卡片内没有 <img>
    let cover = attr(link, "data-original") || attr(link, "data-src");
    if (cover === "") {
      const image = first(link, (node) => node.tag === "img");
      if (image) cover = attr(image, "data-original") || attr(image, "data-src") || attr(image, "src");
    }

    // 角标：卡片里有多个 span>b，取「集数」那个做角标（字幕/年份信息跳过）
    let badge = "";
    for (const span of collect(link, (node) => node.tag === "span")) {
      const text = clean(nodeText(span));
      if (text === "" || text.length > 20) continue;
      if (/集|话|更新|全集/.test(text)) {
        badge = text;
        break;
      }
    }
    const total = badge !== "" ? (/全\s*(\d+)\s*[集话]/.exec(badge) || [])[1] : null;

    seen[sourceId] = true;
    items.push({
      id: host.dramaId(sourceId),
      source: host.source,
      sourceId: sourceId,
      title: title,
      name: title,
      cover: absolute(cover),
      badge: badge !== "" ? badge : undefined,
      totalEpisode: total ? Number(total) : undefined,
    });
  }
  return items;
}

// ---------- 详情与分集 ----------
function detailOf(sourceId) {
  const html = fetchPage("/anime/" + encodeURIComponent(sourceId) + ".html");
  const tree = host.parseHtml(html);

  let title = "";
  const titleTag = /<title>([\s\S]*?)<\/title>/.exec(html);
  if (titleTag) title = clean(titleTag[1].split("免费观看")[0].split("-")[0]);
  if (title === "") {
    const heading = first(tree, (node) => node.tag === "h1" && clean(nodeText(node)) !== "");
    if (heading) title = clean(nodeText(heading));
  }
  if (title === "") title = siteName + " " + sourceId;

  // 封面
  let cover = "";
  const image = first(tree, (node) => node.tag === "img" && attr(node, "data-original") !== "");
  if (image) cover = absolute(attr(image, "data-original"));

  // 简介：detail-content 里大量 &nbsp; 占位，且常带站点口播，统一走 cleanIntro
  let intro = "";
  const introNode = first(tree, (node) => hasClass(node, "detail-content"));
  if (introNode) intro = cleanIntro(nodeText(introNode));
  if (intro === "") {
    const meta = /<meta[^>]+name=["']description["'][^>]+content=["']([^"']*)["']/i.exec(html);
    if (meta) intro = cleanIntro(meta[1]);
  }

  // 线路名：<a href="#playlist1" data-toggle="tab">精品<span>219</span></a>
  const lineNames = {};
  for (const tab of collect(tree, (node) => node.tag === "a" &&
      /^#playlist\d+$/.test(attr(node, "href")))) {
    const matched = /^#playlist(\d+)$/.exec(attr(tab, "href"));
    if (!matched) continue;
    const raw = clean(nodeText(tab));
    const name = clean(raw.replace(/\d+\s*$/, ""));
    if (name !== "") lineNames[Number(matched[1])] = name;
  }

  // 分集：链接形如 /anime/<id>/play/<sid>/<nid>.html
  const links = collect(tree, (node) => node.tag === "a" &&
    /\/anime\/[a-f0-9]{16,40}\/play\/\d+\/\d+\.html/.test(attr(node, "href")));

  // 先按线路归组，再按集号排序，保证同一线路的集连续排列
  const groups = {};
  const seen = {};
  for (const link of links) {
    const found = /\/anime\/[a-f0-9]{16,40}\/play\/(\d+)\/(\d+)\.html/.exec(attr(link, "href"));
    if (!found) continue;
    const sid = Number(found[1]) || 1;
    const nid = Number(found[2]) || 1;
    const key = sid + "-" + nid;
    if (seen[key]) continue;
    seen[key] = true;

    // 「立即播放」是详情页的播放按钮，不是集名；分集列表里通常是「1集」「第1集」这种
    let name = clean(nodeText(link));
    if (name === "" || name === "立即播放" || name === "播放") name = "第" + nid + "集";

    if (!groups[sid]) groups[sid] = [];
    groups[sid].push({ sid: sid, nid: nid, key: key, name: name, href: attr(link, "href") });
  }

  const chapters = [];
  const sids = Object.keys(groups).map(Number).sort((left, right) => left - right);
  for (const sid of sids) {
    const lineName = lineNames[sid] || ("线路" + sid);
    const episodes = groups[sid];
    episodes.sort((left, right) => left.nid - right.nid);
    for (const episode of episodes) {
      chapters.push({
        id: host.chapterId(sourceId, episode.key),
        source: host.source,
        // 线路名必须在 title 开头，且用 " · "（空格+U+00B7+空格）分隔，
        // App 靠这个分隔符识别分集线路分组 —— 用普通空格不会被识别成多线路
        title: lineName + " · " + episode.name,
        currentEpisode: episode.nid,
        pageUrl: absolute(episode.href),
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
    totalEpisode: sids.length > 0 ? groups[sids[0]].length : chapters.length,
  };

  return { drama: drama, chapters: chapters };
}

// ---------- 播放 ----------
// 播放页里的 player 变量：encrypt=1 时 url 是 URL 编码的 videoid。
// 真实地址由站点网页播放器解出（它同时提供弹幕），模块把参数拼好交给 App。
function parsePlayer(html) {
  const marker = "player_";
  const start = html.indexOf(marker);
  if (start < 0) return null;

  const begin = html.indexOf("{", start);
  if (begin < 0) return null;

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
  if (end < 0) return null;

  try {
    return JSON.parse(html.slice(begin, end + 1));
  } catch (error) {
    return null;
  }
}

// 播放器页面里 url 是 playData(cipher, iv)：
//   AES-128-CBC + 固定密钥 ABABEF777999CCCD + PKCS7，解出真实视频地址。
// 宿主的 aesCbcDecrypt 不做填充，需要自己补去 PKCS7。
const PLAYER_KEY = "ABABEF777999CCCD";

function pkcs7Unpad(data) {
  if (!data || data.length === 0) return data;
  const pad = data[data.length - 1];
  if (!(pad >= 1 && pad <= 16)) return data;
  return data.subarray(0, data.length - pad);
}

// 请求播放器页，从 playData 里解出真实地址
// 线路给的值可能是两种东西：
//   1) 加密过的视频 ID（「精品线路」那种，要交给站点播放器解）
//   2) 完整直链（其他线路，可能带 %XX 或 JS 的 %uXXXX 编码）
// 不区分就会把直链当 ID 送去解密，播放器判参数非法，返回空壳。
function decodeLineUrl(raw) {
  let text = String(raw || "");
  if (text === "") return "";
  // 顺序很重要：先处理 %uXXXX（JS escape）。
  // 站点会把直链做成混合编码 —— ASCII 用 %XX、中文用 %uXXXX。
  // 直接 decodeURIComponent 会因 %u 不是合法 URI 转义而整体抛错，
  // 结果整串都解不出来。
  text = text.replace(/%u([0-9A-Fa-f]{4})/g, function (match, hex) {
    return String.fromCharCode(parseInt(hex, 16));
  });
  try {
    text = decodeURIComponent(text);
  } catch (error) {
    // 仍有非法转义时保持现状，交给下游判断
  }
  return text;
}

function resolveFromPlayer(base, player, pageHtml, sid, nid) {
  const videoId = decodeLineUrl(player.url);
  if (videoId === "") return "";

  // 已经是 http(s) 直链：直接播，不经过站点播放器
  if (/^https?:\/\//i.test(videoId)) {
    try {
      return encodeURI(videoId);
    } catch (error) {
      return videoId;
    }
  }

  // dmid 是弹幕用的作品级 ID，页面里比 player 变量更可靠
  let dmid = "";
  const matched = /"dmid"\s*:\s*"?(\d+)"?/.exec(pageHtml);
  if (matched) dmid = matched[1];
  if (dmid === "") dmid = String(player.id || "");

  const vodData = player.vod_data && typeof player.vod_data === "object" ? player.vod_data : {};

  // h 参数的兜底：从播放页 URL 或 player.link 里取作品 hash
  let sourceIdFromPage = "";
  const linkMatch = /\/anime\/([a-f0-9]{16,40})\//.exec(String(player.link || ""));
  if (linkMatch) sourceIdFromPage = linkMatch[1];
  if (sourceIdFromPage === "") {
    const pageMatch = /\/anime\/([a-f0-9]{16,40})\//.exec(String(pageHtml || ""));
    if (pageMatch) sourceIdFromPage = pageMatch[1];
  }

  // 参数必须给全套：缺任何一个播放器都只返回空壳，不渲染 playData
  const query = [
    "url=" + encodeURIComponent(videoId),
    "dmid=" + encodeURIComponent(dmid),
    "next=" + encodeURIComponent(String(player.link_next || "")),
    "name=" + encodeURIComponent(String(vodData.vod_name || "")),
    "sid=" + encodeURIComponent(String(sid || player.sid || 1)),
    "nid=" + encodeURIComponent(String(nid || player.nid || 1)),
    "ph=" + encodeURIComponent(mediaHome),
    // h 必须是作品级 hash（player.id）；缺失时用页面 URL 里的 id 兜底，
    // 都不能为空，否则播放器判「参数被拒」并返回空壳
    "h=" + encodeURIComponent(String(player.id || sourceIdFromPage || "")),
    "pic=" + encodeURIComponent(String(vodData.vod_pic || "")),
  ].join("&");

  let page = "";
  let lastError = null;
  for (const playerHost of playerHosts) {
    try {
      const response = host.fetch({
        url: playerHost + query,
        headers: {
          "User-Agent": mobileUA,
          Referer: base + "/",
          Accept: "text/html,application/xhtml+xml",
        },
        timeoutMs: 15000,
        limit: 512 * 1024,
        followRedirects: true,
        anyStatus: true,
      });
      const body = String(response.body || "");
      if (body.length > 4000 && body.indexOf("playData(") >= 0) {
        page = body;
        break;
      }
    } catch (error) {
      lastError = error;
    }
  }
  if (page === "") {
    throw new Error(siteName + "播放器未返回数据 [dmid=" + dmid + " h=" + String(player.id || sourceIdFromPage || "") +
      " name=" + String(vodData.vod_name || "").slice(0, 12) + "] " + message(lastError || "空壳"));
  }

  const cipherMatch = /playData\('([^']+)','([^']+)'\)/.exec(page);
  if (!cipherMatch) throw new Error(siteName + "播放器数据格式异常");

  const cipher = cipherMatch[1];
  const ivHex = cipherMatch[2];
  if (ivHex.length !== 32) throw new Error(siteName + "播放器向量异常");

  const sealed = host.base64Decode(cipher);
  const keyBytes = host.utf8Encode(PLAYER_KEY);
  const ivBytes = host.hexDecode(ivHex);
  const plain = pkcs7Unpad(host.aesCbcDecrypt(keyBytes, ivBytes, sealed));
  let address = host.utf8Decode ? host.utf8Decode(plain) : String.fromCharCode.apply(null, plain);
  address = String(address).trim();

  if (address.indexOf("org.h://") === 0) address = "https://" + address.slice(8);
  if (!/^https?:\/\//i.test(address)) {
    throw new Error(siteName + "播放地址解密异常：" + address.slice(0, 60));
  }
  return address;
}

// ---------- 弹幕 ----------
// 弹幕按「作品级 dmid」聚合，接口返回 { list: [{ time, mode, color, text }] }
// 缓存住作品级的 dmid 与整包弹幕，避免每次播放都重抓

function danmakuCacheKey(sourceId) {
  return "dm-" + sourceId;
}

// 从播放页取 dmid（作品级 ID，比 player.id 可靠）
function dmidOf(sourceId, sid, nid) {
  const key = "dmid-" + sourceId;
  const cached = host.cacheGet(key);
  if (cached !== null && String(cached) !== "") return String(cached);

  const path = "/anime/" + encodeURIComponent(sourceId) + "/play/" + sid + "/" + nid + ".html";
  const html = fetchPage(path);
  let dmid = "";
  const matched = /"dmid"\s*:\s*"?(\d+)"?/.exec(html);
  if (matched) dmid = matched[1];
  if (dmid === "") {
    const player = parsePlayer(html);
    if (player !== null) dmid = String(player.id || "");
  }
  if (dmid !== "") {
    try {
      host.cacheSet(key, dmid, 6 * 3600 * 1000);
    } catch (error) {
      // 缓存失败不影响
    }
  }
  return dmid;
}

// 拉整包弹幕（同一作品所有集共用一份，按时间过滤交给上层）
function fetchDanmaku(dmid) {
  const key = "dmlist-" + dmid;
  const cached = host.cacheGet(key);
  if (cached !== null) {
    try {
      const parsed = JSON.parse(cached);
      if (Object.prototype.toString.call(parsed) === "[object Array]") return parsed;
    } catch (error) {
      // 继续走网络
    }
  }

  let list = [];
  try {
    const response = host.fetch({
      method: "POST",
      url: DANMAKU_API,
      headers: {
        "User-Agent": mobileUA,
        "Content-Type": "application/json;charset=UTF-8",
        Origin: "https://art.v2player.top:8989",
        Referer: "https://art.v2player.top:8989/player/",
      },
      body: JSON.stringify({ vid: Number(dmid) || 0, sid: 0, nid: 1 }),
      timeoutMs: 15000,
      limit: 4 * 1024 * 1024,
      followRedirects: true,
      anyStatus: true,
    });
    const text = String(response.body || "");
    if (text.charAt(0) === "{") {
      const data = JSON.parse(text);
      if (data && Object.prototype.toString.call(data.list) === "[object Array]") list = data.list;
    }
  } catch (error) {
    host.log(siteName + "弹幕获取失败：" + message(error));
  }

  if (list.length > 0) {
    try {
      host.cacheSet(key, JSON.stringify(list), 6 * 3600 * 1000);
    } catch (error) {
      // 缓存失败不影响
    }
  }
  return list;
}

// 站点用 #RRGGBB，宿主需要十进制；站点 mode 0/1 大致对应滚动/顶部
function danmakuColor(value) {
  const matched = /^#?([0-9a-fA-F]{6})$/.exec(String(value || "").replace(/\s/g, ""));
  if (!matched) return 16777215;
  const rgb = parseInt(matched[1], 16);
  // 宿主约定 color==0 表示「跟随全局」，黑色弹幕回退成白色避免歧义
  return rgb === 0 ? 16777215 : rgb;
}

// ---------- 定制功能：换源 ----------
// 发布页的线路藏在混淆 JS 里（X() 数组重排），静态正则抓不全。
// 所以策略是：宽松捞页面里的候选域名 + 合并内置池，一起逐条实测，只留真能出列表的。
function pickHosts(text) {
  const found = [];
  const pattern = /([a-z0-9][a-z0-9-]*(?:\.[a-z0-9-]+)*\.(?:com|net|tv|cc|xyz|top|icu|lat|vip|cfd))/gi;
  let matched = pattern.exec(String(text || ""));
  while (matched !== null) {
    const host = matched[1].toLowerCase();
    if (found.indexOf(host) < 0) found.push(host);
    matched = pattern.exec(String(text || ""));
  }
  return found;
}

function discoverLines() {
  const candidates = [];
  for (const page of publishPages) {
    try {
      const response = host.fetch({
        url: page,
        headers: { "User-Agent": mobileUA, Accept: "text/html" },
        timeoutMs: 10000,
        limit: 512 * 1024,
        followRedirects: true,
        anyStatus: true,
      });
      if (response.status < 200 || response.status >= 400) continue;
      const body = String(response.body || "");
      for (const host of pickHosts(body)) {
        if (/^(fb\.|art\.|low\.|danmu\.|as\.|s6\.)/.test(host)) continue;
        if (/\.(jpg|png|css|js|ico|webp)$/.test(host)) continue;
        const line = "https://" + host;
        if (candidates.indexOf(line) < 0) candidates.push(line);
      }
    } catch (error) {
      // 换下一个发布页
    }
  }
  for (const line of siteSeeds) {
    if (candidates.indexOf(line) < 0) candidates.push(line);
  }
  return candidates;
}

// 逐条探测；够 need 条就停（面板动作 30 秒上限）
function probeAll(lines, need, cap) {
  const want = Number(need) || 2;
  const limit = Number(cap) || 8;
  const results = [];
  let alive = 0;
  for (const base of lines) {
    if (alive >= want || results.length >= limit) break;
    const started = Date.now();
    const ok = probeBase(base) !== "";
    results.push({ base: base, ok: ok, ms: ok ? Date.now() - started : -1 });
    if (ok) alive++;
  }
  results.sort((left, right) => {
    if (left.ms < 0) return 1;
    if (right.ms < 0) return -1;
    return left.ms - right.ms;
  });
  return results;
}

function panelRows(state) {
  const current = readState(stateName).base || "（未确定）";
  const lines = storedLines();
  const probe = state && state.probe && state.probe.length >= 0 ? state.probe : [];
  const note = state && state.note ? String(state.note) : "";
  const rows = [];

  rows.push({ type: "label", name: "当前线路：" + String(current).replace(/^https?:\/\//, "") });
  rows.push({ type: "label", name: "线路池：" + lines.length + " 条" });
  if (note !== "") rows.push({ type: "label", name: note });

  rows.push({ type: "text", key: "publish", name: "发布页地址",
    value: String((state && state.publish) || publishPages[0]),
    hint: "站点换域名时改这里" });
  rows.push({ type: "button", name: "从发布页获取线路并测速", action: "discover" });
  rows.push({ type: "button", name: "重新测速线路池", action: "speedtest" });
  rows.push({ type: "button", name: "检查当前线路", action: "check" });
  rows.push({ type: "label", name: "—— 点任一线路切换 ——" });

  const shown = lines.slice(0, 10);
  for (let index = 0; index < shown.length; index++) {
    const base = shown[index];
    const hit = probe[index];
    let mark = "";
    if (hit && hit.base === base) mark = hit.ms >= 0 ? " " + hit.ms + "ms" : " 不通";
    const isCurrent = base === current;
    rows.push({
      type: "button",
      name: (isCurrent ? "▶ " : "") + base.replace(/^https?:\/\//, "") + mark,
      action: "pick:" + index,
    });
  }

  rows.push({ type: "text", key: "manual", name: "手动填域名", value: "",
    hint: "如 cn.agekkkk.com，不用带 https://" });
  rows.push({ type: "button", name: "使用手填域名", action: "manual" });
  rows.push({ type: "button", name: "恢复内置默认线路", action: "reset" });
  return rows;
}

function switchTo(base) {
  const value = usableBase(String(base)) ? String(base).replace(/\/+$/, "") : "";
  if (value === "") return { error: { message: "域名格式不对，只填 host 部分" } };
  if (probeBase(value) === "") {
    return { error: { message: value.replace(/^https?:\/\//, "") + " 探测不通，未切换" } };
  }
  rememberBase(value, storedLines().concat([value]));
  return { ok: true, base: value };
}

// ---------- 换源授权（宿主驱动）----------
// 纯解析：发布页线路藏在混淆 JS 里，按宽松域名捞候选；宿主负责抓取和测速。
function siteCandidates(publish, html) {
  const out = [];
  const body = String(html || "");
  for (const host of pickHosts(body)) {
    if (/^(fb\.|art\.|low\.|danmu\.|as\.|s6\.)/.test(host)) continue;
    if (/\.(jpg|png|css|js|ico|webp)$/.test(host)) continue;
    const line = "https://" + host;
    if (out.indexOf(line) < 0) out.push(line);
  }
  for (const line of siteSeeds) {
    if (out.indexOf(line) < 0) out.push(line);
  }
  return out.slice(0, 12);
}

// 纯校验：候选首页必须带 /anime/ 路由，避免把任意站点当目标源。
function siteVerify(url, html) {
  const body = String(html || "");
  if (body.length < 20000) return false;
  return body.indexOf("/anime/") >= 0;
}

// 默认发布页：宿主换源面板预填用。
function sitePublishPage() {
  return publishPages[0];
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

    // 分页格式：/type/<id>.html、/type/<id>-2.html、/type/<id>-3.html …
    const path = current <= 1
      ? "/type/" + entry.typeId + ".html"
      : "/type/" + entry.typeId + "-" + current + ".html";

    const html = fetchPage(path);
    const items = parseCards(html);
    if (items.length === 0) return { items: [], hasMore: false };

    return { items: items, hasMore: items.length >= pageSize };
  },

  search(page, query) {
    const keyword = clean(query);
    const current = Math.max(1, Math.floor(Number(page) || 1));
    if (keyword === "" || current > 100) return { items: [], hasMore: false };

    // 搜索路径：/search/<词>----------<页>---.html（10 个短横线 + 页号 + 3 个短横线）
    const path = "/search/" + encodeURIComponent(keyword) + "----------" + current + "---.html";
    const html = fetchPage(path, true);
    const items = parseCards(html);
    if (items.length === 0) return { items: [], hasMore: false };

    return { items: items, hasMore: items.length >= pageSize };
  },

  detail(sourceId) {
    const id = clean(sourceId);
    if (id === "") throw new Error(siteName + "作品 ID 为空");
    return detailOf(id);
  },

  // 5 秒超时，这里只做本地推导，不发网络请求
  danmakuIds(task) {
    const parts = String((task && task.dramaId) || "").split(":");
    const sourceId = parts.length >= 2 ? parts.slice(1).join(":") : "";
    const chapter = (task && task.chapter) || {};
    const key = String(chapter.id || "").split(":");
    const chapterKey = key.length >= 3 ? key.slice(2).join(":") : "";
    return { series: sourceId, video: chapterKey || "1-1" };
  },

  danmaku(series, video, startMs, durationMs) {
    const sourceId = clean(series);
    const start = Math.max(0, Math.floor(Number(startMs) || 0));
    const duration = Math.max(0, Math.floor(Number(durationMs) || 0));
    const empty = {
      episodeId: clean(video),
      items: [],
      startMs: start,
      nextMs: 0,
      total: 0,
    };
    if (sourceId === "") return empty;

    let sid = 1;
    let nid = 1;
    const parts = /^(\d+)-(\d+)$/.exec(clean(video));
    if (parts) {
      sid = Number(parts[1]) || 1;
      nid = Number(parts[2]) || 1;
    }

    const dmid = dmidOf(sourceId, sid, nid);
    if (dmid === "") return empty;

    // 宿主按 30 秒窗口分段拉取：一次只给一段，下段起点是 nextMs。
    // 返回整包会让条数超上限、nextMs 也不合法，整包会被丢弃。
    const WINDOW = 30000;
    const MAX_ITEMS = 90;
    let end = start + WINDOW;
    if (duration > 0 && end > duration) end = duration;
    if (end <= start) return empty;

    const list = fetchDanmaku(dmid);
    const items = [];
    let index = 0;
    for (const row of list) {
      if (!row || typeof row !== "object") continue;
      const text = clean(row.text);
      if (text === "") continue;
      let timeMs = Math.round((Number(row.time) || 0) * 1000);
      if (timeMs < 0) timeMs = 0;
      if (timeMs < start || timeMs >= end) continue;
      index++;
      items.push({
        id: String(index),
        text: text,
        timeMs: timeMs,
        color: danmakuColor(row.color),
        size: Number(row.size) || 25,
        mode: Number(row.mode) || 0,
      });
      if (items.length >= MAX_ITEMS) break;
    }

    return {
      // 宿主拿 danmakuIds 的 video 当 danmakuId，两端必须一致，
      // 否则整包被判「时间范围无效」直接丢弃。
      episodeId: clean(video),
      items: items,
      startMs: start,
      nextMs: end,
      total: items.length,
    };
  },

  resolveMedia(task) {
    const chapter = (task && task.chapter) || {};
    const parts = String(chapter.id || "").split(":");
    const sourceId = parts.length >= 2 ? clean(parts[1]) : "";
    const key = parts.length >= 3 ? clean(parts.slice(2).join(":")) : "";
    if (sourceId === "") throw new Error(siteName + "播放信息无效，请刷新详情");

    let sid = 1;
    let nid = Number(chapter.currentEpisode) || 1;
    const matched = /^(\d+)-(\d+)$/.exec(key);
    if (matched) {
      sid = Number(matched[1]) || 1;
      nid = Number(matched[2]) || 1;
    }

    const path = "/anime/" + encodeURIComponent(sourceId) + "/play/" + sid + "/" + nid + ".html";
    const html = fetchPage(path);
    const player = parsePlayer(html);
    if (player === null) throw new Error(siteName + "播放数据解析失败");

    const address = resolveFromPlayer(currentSite(), player, html, sid, nid);
    if (address === "") throw new Error(siteName + "该集暂无可播放地址");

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

  // ---------- 换源面板 ----------
  customActionUi(state) {
    return { rows: panelRows(state || {}) };
  },

  customAction(action, state, form) {
    const current = state && typeof state === "object" ? state : {};
    const data = form && typeof form === "object" ? form : {};
    const name = String(action || "");

    if (name === "discover") {
      const publish = clean(data.publish) || publishPages[0];
      const found = discoverLines();
      if (found.length === 0) {
        return { error: { message: "发布页没取到候选，且内置池为空" } };
      }
      const probed = probeAll(found, 2, 8);
      const alive = probed.filter((one) => one.ok);
      if (alive.length === 0) {
        return { error: { message: "取了 " + found.length + " 个候选，全部探测不通" } };
      }
      storeLines(found);
      rememberBase(alive[0].base, found);
      const next = {
        publish: publish,
        probe: probed,
        note: "候选 " + found.length + " 个，测了 " + probed.length + " 个，可用 " + alive.length + " 个",
      };
      return { state: next, ui: { rows: panelRows(next) } };
    }

    if (name === "speedtest") {
      const lines = storedLines();
      const probed = probeAll(lines, 2, 8);
      const alive = probed.filter((one) => one.ok);
      if (alive.length === 0) return { error: { message: "线路池全部不通，试试从发布页获取" } };
      rememberBase(alive[0].base, lines);
      const next = { publish: current.publish, probe: probed,
        note: "测速完成，最快 " + alive[0].ms + "ms" };
      return { state: next, ui: { rows: panelRows(next) } };
    }

    if (name === "check") {
      const base = readState(stateName).base || currentSite();
      const started = Date.now();
      const ok = probeBase(base) !== "";
      const ms = Date.now() - started;
      if (!ok) return { error: { message: String(base).replace(/^https?:\/\//, "") + " 当前不通，建议测速换线" } };
      const next = { publish: current.publish, probe: current.probe, note: "线路正常 · " + ms + "ms" };
      return { state: next, ui: { rows: panelRows(next) } };
    }

    if (name.indexOf("pick:") === 0) {
      const index = Number(name.slice(5));
      const lines = storedLines();
      if (!(index >= 0) || index >= lines.length) return { error: { message: "线路序号超出范围" } };
      const result = switchTo(lines[index]);
      if (result.error) return result;
      const next = { publish: current.publish, probe: current.probe,
        note: "已切到 " + result.base.replace(/^https?:\/\//, "") };
      return { state: next, ui: { rows: panelRows(next) } };
    }

    if (name === "manual") {
      let value = clean(data.manual);
      if (value === "") return { error: { message: "先填一个域名" } };
      if (!/^https?:\/\//i.test(value)) value = "https://" + value;
      const result = switchTo(value);
      if (result.error) return result;
      const lines = storedLines();
      if (lines.indexOf(result.base) < 0) storeLines([result.base].concat(lines));
      const next = { publish: current.publish, probe: current.probe,
        note: "已用手填域名 " + result.base.replace(/^https?:\/\//, "") };
      return { state: next, ui: { rows: panelRows(next) } };
    }

    if (name === "reset") {
      storeLines(siteSeeds.slice(0));
      host.exclusive(() => {
        const state2 = readState(stateName);
        state2.base = siteSeeds[0];
        state2.baseAt = Date.now();
        state2.bases = siteSeeds.slice(0, 10);
        state2.failedUntil = {};
        writeState(stateName, state2);
      });
      const next = { publish: current.publish, probe: [], note: "已恢复 " + siteSeeds.length + " 条内置线路" };
      return { state: next, ui: { rows: panelRows(next) } };
    }

    return { state: current, ui: { rows: panelRows(current) } };
  },

  siteCandidates: siteCandidates,
  siteVerify: siteVerify,
  sitePublishPage: sitePublishPage,
};
