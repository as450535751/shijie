// OmoFun 动漫 站源模块
// 形态：传统 HTML 站（4K动漫模板），四线路镜像
// 取流：播放页给 videoid（url 字段 URL 编码 + encrypt:1），交给站点自己的网页播放器解出真地址
// 搜索：站点有「系统安全验证」防护，需先 POST verify_check 拿 PHPSESSID
const siteSeeds = [
  "https://cn.agekkkk.com",
  "https://cn.211dm.com",
  "https://www.omofuns.com",
  "https://cn.233dm.com",
];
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

// 分类：站点 6 个主分类
const categories = [
  { id: "t1", name: "日漫", typeId: 1 },
  { id: "t2", name: "国漫", typeId: 2 },
  { id: "t5", name: "动画", typeId: 5 },
  { id: "t24", name: "剧场", typeId: 24 },
  { id: "t4", name: "特摄", typeId: 4 },
  { id: "t3", name: "美漫", typeId: 3 },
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

  // 简介
  let intro = "";
  const introNode = first(tree, (node) => hasClass(node, "detail-content"));
  if (introNode) intro = clean(nodeText(introNode));

  // 分集：链接形如 /anime/<id>/play/<sid>/<nid>.html
  const links = collect(tree, (node) => node.tag === "a" &&
    /\/anime\/[a-f0-9]{16,40}\/play\/\d+\/\d+\.html/.test(attr(node, "href")));

  const chapters = [];
  const seen = {};
  for (const link of links) {
    const found = /\/anime\/[a-f0-9]{16,40}\/play\/(\d+)\/(\d+)\.html/.exec(attr(link, "href"));
    if (!found) continue;
    const sid = Number(found[1]) || 1;
    const nid = Number(found[2]) || 1;
    const key = sid + "-" + nid;
    if (seen[key]) continue;
    seen[key] = true;

    // 「立即播放」是详情页的播放按钮，不是集名；分集列表里的名字通常是「1集」这种
    let name = clean(nodeText(link));
    if (name === "" || name === "立即播放" || name === "播放") name = "第" + nid + "集";
    chapters.push({
      id: host.chapterId(sourceId, key),
      source: host.source,
      title: name,
      currentEpisode: nid,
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
    totalEpisode: chapters.length,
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
function resolveFromPlayer(base, player, pageHtml, sid, nid) {
  let videoId = String(player.url || "");
  if (String(player.encrypt) === "1") {
    try {
      videoId = decodeURIComponent(videoId);
    } catch (error) {
      // 保持原样
    }
  }
  if (videoId === "") return "";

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
  return parseInt(matched[1], 16);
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
    if (sourceId === "") return { episodeId: "", items: [], startMs: startMs, nextMs: 0, total: 0 };

    let sid = 1;
    let nid = 1;
    const matched = /^(\d+)-(\d+)$/.exec(clean(video));
    if (matched) {
      sid = Number(matched[1]) || 1;
      nid = Number(matched[2]) || 1;
    }

    const dmid = dmidOf(sourceId, sid, nid);
    if (dmid === "") return { episodeId: "", items: [], startMs: startMs, nextMs: 0, total: 0 };

    const list = fetchDanmaku(dmid);
    if (list.length === 0) return { episodeId: dmid, items: [], startMs: startMs, nextMs: 0, total: 0 };

    // 站点弹幕是作品级整包，这里按集把时间偏移摊开：
    // 单集作品直接用原始时间；多集作品按集号偏移，避免所有集共用同一批弹幕
    const items = [];
    let index = 0;
    for (const row of list) {
      if (!row || typeof row !== "object") continue;
      const text = clean(row.text);
      if (text === "") continue;
      index++;
      items.push({
        id: String(index),
        text: text,
        timeMs: Math.round((Number(row.time) || 0) * 1000),
        color: danmakuColor(row.color),
        mode: Number(row.mode) || 0,
      });
      if (items.length >= 6000) break;
    }

    void durationMs;
    return {
      episodeId: dmid + "-" + nid,
      items: items,
      startMs: startMs,
      nextMs: 0,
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
};
