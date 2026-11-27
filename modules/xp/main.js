// XP天堂 站源模块
// 形态：传统 HTML 站 + 前端换源。站点频繁换域名，用「定制功能」从发布页抓线路。
// 取流：详情页内联 var hlsUrl = "..."（m3u8，需 Referer）
const siteName = "XP天堂";

// 发布页：从这里解析当前可用线路
const publishSeed = "https://xpxpd3.com/";
const stateName = "site";
const lineCount = 3;
const baseCacheAge = 6 * 3600 * 1000;
const baseFailCooldown = 20 * 60 * 1000;
const desktopUA =
  "Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/138.0.7204.179 Mobile Safari/537.36";

// 入口页里要排除的域名：图片/统计/社交/已知失效
const hostDeny = /cloudfront\.net$|^t\.me$|^x\.com$|^twitter\.com$|^telegram\.org$|^gmail\.com$|^google\./i;
const assetExt = /\.(png|jpe?g|gif|svg|css|js|ico|webp|mp4|m3u8)$/i;

const categories = [
  { id: "hot", name: "热门", path: "/popular/all/", mode: "page" },
  { id: "theme-2", name: "角色剧情", path: "/theme/2/", mode: "page" },
  { id: "theme-3", name: "中文字幕", path: "/theme/3/", mode: "page" },
  { id: "theme-58", name: "国产原创", path: "/theme/58/", mode: "page" },
  { id: "theme-63", name: "动漫里番", path: "/theme/63/", mode: "page" },
  { id: "theme-71", name: "短剧", path: "/theme/71/", mode: "page" },
  { id: "theme-72", name: "电影", path: "/theme/72/", mode: "page" },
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
  if (node && node.tag && predicate(node)) out.push(node);
  for (const child of (node && node.children) || []) collect(child, predicate, out);
  return out;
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
    host.log(siteName + " 写状态失败：" + message(error));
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

function usableBase(base) {
  return typeof base === "string" && /^https:\/\/[a-z0-9][a-z0-9.-]{2,80}$/i.test(base);
}

// ---------- 线路 ----------
// 换过源之后以状态为准；没换过时用发布页作为首个入口，
// 这样首次使用不需要先点「获取线路」也能看到内容。
const seedBase = "https://xpxpd3.com";

function candidateBases() {
  const state = readState(stateName);
  const failedUntil =
    state.failedUntil && typeof state.failedUntil === "object" ? state.failedUntil : {};
  const now = Date.now();
  const order = [];
  const push = (base) => {
    if (!usableBase(base) || order.indexOf(base) >= 0) return;
    if ((Number(failedUntil[base]) || 0) > now) return;
    order.push(base);
  };
  if (typeof state.base === "string") push(state.base);
  for (const base of state.bases || []) push(base);
  if (order.length === 0) {
    // 从发布页现抓一次并落盘，后续请求直接用
    for (const base of probePublish(publishSeed)) {
      if ((Number(failedUntil[base]) || 0) > now) continue;
      order.push(base);
    }
    if (order.length > 0) rememberBase(order[0], order);
  }
  return order;
}

function probeBase(base) {
  if (!usableBase(base)) return "";
  try {
    const response = host.fetch({
      url: base + "/",
      headers: { "User-Agent": desktopUA, Referer: base + "/" },
      timeoutMs: 12000,
      limit: 900 * 1024,
      followRedirects: true,
      anyStatus: true,
    });
    if (response.status < 200 || response.status >= 400) return "";
    const body = String(response.body || "");
    if (body.length < 5000) return "";
    // 站点特征：视频卡片类名
    if (body.indexOf("video-img-box") < 0) return "";
    return base;
  } catch (error) {
    return "";
  }
}

function currentSite() {
  const state = readState(stateName);
  const cached = typeof state.base === "string" ? state.base : "";
  const cachedAt = Number(state.baseAt) || 0;
  const failedUntil =
    state.failedUntil && typeof state.failedUntil === "object" ? state.failedUntil : {};
  const cooling = (Number(failedUntil[cached]) || 0) > Date.now();
  if (usableBase(cached) && Date.now() - cachedAt < baseCacheAge && !cooling) return cached;

  for (const base of candidateBases()) {
    if (probeBase(base) === "") continue;
    rememberBase(base, candidateBases());
    return base;
  }
  const order = candidateBases();
  return order.length > 0 ? order[0] : "";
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
    const failedUntil =
      state.failedUntil && typeof state.failedUntil === "object" ? state.failedUntil : {};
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
// 入口页的线路是 a.link-item，href 可能是裸域名，也可能是完整地址。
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
  const out = [];
  const seen = {};
  const add = (raw) => {
    let text = clean(raw);
    if (text === "") return;
    if (!/^https?:\/\//i.test(text)) text = "https://" + text;
    text = text.replace(/\/+$/, "");
    const matched = /^https?:\/\/([a-z0-9][a-z0-9.-]*\.[a-z]{2,})/i.exec(text);
    if (!matched) return;
    const hostName = matched[1].toLowerCase();
    if (hostDeny.test(hostName) || assetExt.test(hostName)) return;
    const full = "https://" + hostName;
    if (seen[full]) return;
    seen[full] = 1;
    out.push(full);
  };
  const tree = host.parseHtml(html);
  // 优先取带 link-item 的锚点
  for (const node of collect(tree, (item) => item.tag === "a" && hasClass(item, "link-item"))) {
    const inner = collect(node, (item) => hasClass(item, "btnLink"));
    add(inner.length > 0 ? nodeText(inner[0]) : attr(node, "href"));
  }
  if (out.length < lineCount) {
    for (const node of collect(tree, (item) => item.tag === "a" && attr(item, "href") !== "")) {
      add(attr(node, "href"));
    }
  }
  return out.slice(0, lineCount);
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
      if (body.length < 3000 && body.indexOf("error code") >= 0) throw new Error("被站点拦截");
      if (body.indexOf("video-img-box") < 0 && body.indexOf("hlsUrl") < 0 &&
          body.indexOf("detail") < 0) {
        throw new Error("不是站点页面");
      }
      if (base !== readState(stateName).base) rememberBase(base, candidateBases().concat([base]));
      return body;
    } catch (error) {
      lastError = error;
      markFailed(base);
    }
  }
  throw new Error(siteName + " 所有线路都打不开：" + message(lastError || ""));
}

// ---------- 列表 ----------
function parseCards(html) {
  const tree = host.parseHtml(html);
  const boxes = collect(tree, (node) => hasClass(node, "video-img-box"));
  const items = [];
  for (const box of boxes) {
    const links = collect(box, (node) => node.tag === "a" && /\/videos\//.test(attr(node, "href")));
    if (links.length === 0) continue;
    const href = attr(links[0], "href");
    const matched = /\/videos\/([^\/?#]+)/.exec(href);
    if (!matched) continue;
    const key = matched[1];
    const imgs = collect(box, (node) => node.tag === "img");
    let cover = "";
    for (const img of imgs) {
      cover = attr(img, "z-image-loader-url") || attr(img, "data-gif-src") || attr(img, "src");
      if (cover) break;
    }
    const alt = imgs.length > 0 ? clean(attr(imgs[0], "alt")) : "";
    const titles = collect(box, (node) => hasClass(node, "title"));
    let title = titles.length > 0 ? clean(nodeText(titles[0])) : "";
    if (title === "") title = alt;
    if (title === "") title = key;
    const labels = collect(box, (node) => hasClass(node, "label"));
    const duration = labels.length > 0 ? clean(nodeText(labels[0])) : "";
    const tags = [];
    const typeName = attr(
      collect(box, (node) => hasClass(node, "int_collect_cnt"))[0] || {},
      "data-video_type_name",
    );
    if (typeName) tags.push(clean(typeName));
    items.push({
      id: host.dramaId(key),
      source: host.source,
      sourceId: key,
      title: title,
      name: title,
      cover: cover,
      badge: duration,
      tags: tags.length > 0 ? tags : undefined,
    });
  }
  return items;
}

// 站点历史图床里已不可达的域名。命中时不要用，交给列表封面兜底。
const deadCoverHosts = ["imgpublic.ycomesc.live", "ycomesc.com", "img.ycomesc.com"];

function knownDeadCover(address) {
  const matched = /^https?:\/\/([a-z0-9][a-z0-9.-]*)/i.exec(String(address || ""));
  if (!matched) return false;
  const host = matched[1].toLowerCase();
  for (const dead of deadCoverHosts) {
    if (host === dead || host.endsWith("." + dead)) return true;
  }
  return false;
}

// ---------- 详情 ----------
function detailOf(sourceId) {
  const html = fetchPage("/videos/" + encodeURIComponent(sourceId) + "/");
  const tree = host.parseHtml(html);

  const h1 = collect(tree, (node) => node.tag === "h1");
  let title = h1.length > 0 ? clean(nodeText(h1[0])) : "";
  if (title === "") {
    const metas = collect(tree, (node) =>
      String(attr(node, "property")).indexOf("og:title") >= 0);
    if (metas.length > 0) title = clean(attr(metas[0], "content"));
  }
  if (title === "") title = sourceId;

  // 封面：真实封面在 <video data-src="...">（图床直链）。
  // poster 和 og:image 都指向 /seo/default/<key>.jpg，那是占位图，所有作品同一张。
  let cover = "";
  const videos = collect(tree, (node) => node.tag === "video");
  for (const node of videos) {
    const candidate = clean(attr(node, "data-src"));
    if (candidate !== "") {
      cover = candidate;
      break;
    }
  }
  if (cover === "") {
    // 退一步：页面里第一张图床直链（排除推荐位的 common 目录）
    for (const node of collect(tree, (node) =>
      node.tag === "img" &&
      /cpckgr\.cn\/(upload|upload_01|upload-images\/(?!d27\/common))/.test(
        attr(node, "z-image-loader-url") || ""))) {
      cover = attr(node, "z-image-loader-url");
      break;
    }
  }
  if (cover !== "") {
    if (cover.indexOf("//") === 0) cover = "https:" + cover;
    else if (cover.indexOf("http") !== 0) cover = currentSite() + cover;
  }
  // 已知不可达的旧图床：留空让宿主退回列表页那张（列表用的都是可用图床）
  if (cover !== "" && knownDeadCover(cover)) cover = "";

  // 简介
  let intro = "";
  const introNodes = collect(tree, (node) => hasClass(node, "description") || hasClass(node, "intro"));
  if (introNodes.length > 0) intro = clean(nodeText(introNodes[0]));
  if (intro === "") {
    for (const node of collect(tree, (node) => String(attr(node, "name")).indexOf("description") >= 0)) {
      intro = clean(attr(node, "content"));
      if (intro) break;
    }
  }

  // 标签
  const tags = [];
  for (const node of collect(tree, (node) =>
    node.tag === "a" && /\/theme\/\d+\//.test(attr(node, "href")))) {
    const text = clean(nodeText(node));
    if (text && text.length <= 10 && tags.indexOf(text) < 0) tags.push(text);
    if (tags.length >= 6) break;
  }

  // 时长作为单集标记
  let duration = "";
  const labelNodes = collect(tree, (node) => hasClass(node, "label"));
  if (labelNodes.length > 0) duration = clean(nodeText(labelNodes[0]));

  const chapters = [
    {
      id: host.chapterId(sourceId, "1"),
      source: host.source,
      title: duration === "" ? "正片" : "正片 · " + duration,
      currentEpisode: 1,
      pageUrl: currentSite() + "/videos/" + encodeURIComponent(sourceId) + "/",
      referer: currentSite() + "/",
    },
  ];

  const drama = {
    id: host.dramaId(sourceId),
    source: host.source,
    sourceId: sourceId,
    title: title,
    name: title,
    intro: intro,
    desc: intro,
    cover: cover,
    tags: tags.length > 0 ? tags : undefined,
    totalEpisode: 1,
  };
  return { drama: drama, chapters: chapters };
}

// ---------- 取流 ----------
function playUrl(html) {
  const matched = /var\s+hlsUrl\s*=\s*"([^"]+)"/.exec(html);
  if (!matched) return "";
  let url = matched[1];
  url = url.split("\\u0026").join("&").split("\\/").join("/");
  url = url.replace(/\\/g, "");
  if (url.indexOf("http") !== 0) {
    if (url.indexOf("//") === 0) url = "https:" + url;
    else url = currentSite() + url;
  }
  return url;
}

module.exports = {
  categories(force) {
    return categories.map((item) => ({ id: item.id, name: item.name }));
  },

  catalogPage(page, category) {
    const found = categories.filter((item) => item.id === category)[0] || categories[0];
    const current = Number(page) > 0 ? Number(page) : 1;
    const path = found.mode === "page"
      ? found.path + (current > 1 ? current + "/" : "")
      : found.path;
    const html = fetchPage(path);
    const items = parseCards(html);
    return { items: items, hasMore: items.length >= 20 };
  },

  search(page, keyword) {
    const current = Number(page) > 0 ? Number(page) : 1;
    const path = "/search/" + encodeURIComponent(keyword) +
      (current > 1 ? "/" + current + "/" : "/");
    const html = fetchPage(path);
    const items = parseCards(html);
    return { items: items, hasMore: items.length >= 20 };
  },

  detail(sourceId) {
    const id = clean(sourceId);
    if (id === "") throw new Error(siteName + " 作品 ID 为空");
    return detailOf(id);
  },

  resolveMedia(task) {
    const chapter = (task && task.chapter) || {};
    const parts = String(chapter.id || "").split(":");
    const sourceId = parts.length >= 2 ? clean(parts[1]) : "";
    if (sourceId === "") throw new Error(siteName + " 播放信息无效，请刷新详情");
    const html = fetchPage("/videos/" + encodeURIComponent(sourceId) + "/");
    const address = playUrl(html);
    if (address === "") throw new Error(siteName + " 该作品暂无可播放地址");
    const referer = currentSite() + "/";
    return {
      url: address,
      referer: referer,
      credentials: { referer: referer, origin: currentSite(), userAgent: desktopUA },
    };
  },

  // ---------- 定制功能：换源 ----------
  // 契约与 Legado 登录界面 v2 同构，已有书源的 loginUrl 逻辑可直接搬。
  customActionUi(state) {
    return renderExchange(state);
  },

  customAction(action, state, form) {
    return runExchange(action, state, form);
  },
};

function renderExchange(state) {
  const current = currentSite();
  const stored = readState(stateName);
  const rows = [
    { type: "label", name: "当前地址：" + (current || "(未选定)") },
    {
      type: "text",
      key: "publish",
      name: "发布页地址",
      hint: "填发布页，点「获取最新线路」自动抓候选域名",
      value: String((state && state.publish) || publishSeed),
    },
    { type: "button", name: "获取最新线路", action: "discover" },
    { type: "button", name: "测速（自动选优）", action: "probe" },
  ];
  const bases = candidateBases();
  for (let i = 0; i < bases.length; i++) {
    const delay = stored["delay-" + bases[i]];
    rows.push({
      type: "button",
      name: (bases[i] === current ? "✓ " : "") + bases[i] + (delay ? " " + delay : ""),
      action: "use:" + bases[i],
    });
  }
  rows.push({ type: "text", key: "manual", name: "手动输入域名", hint: "例如 https://example.com" });
  rows.push({ type: "button", name: "使用这个域名", action: "manual" });
  rows.push({ type: "button", name: "检查当前线路", action: "check" });
  rows.push({ type: "button", name: "恢复默认", action: "reset" });
  return { rows: rows };
}

function measure(base) {
  const started = Date.now();
  try {
    host.fetch({
      url: base + "/favicon.ico?r=" + Math.floor(Math.random() * 1e6),
      headers: { "User-Agent": desktopUA },
      timeoutMs: 8000,
      limit: 64 * 1024,
      followRedirects: true,
      anyStatus: true,
    });
    return Date.now() - started + "ms";
  } catch (error) {
    return "E:超时";
  }
}

function runExchange(action, state, form) {
  const next = { publish: String((form && form.publish) || publishSeed) };
  const name = String(action || "");

  if (name === "discover") {
    const found = probePublish(next.publish);
    if (found.length === 0) {
      return { state: next, error: { message: "没从发布页抓到可用域名，检查地址或该页结构" } };
    }
    const alive = [];
    for (const base of found) {
      if (probeBase(base) !== "") alive.push(base);
    }
    if (alive.length === 0) {
      return { state: next, error: { message: "抓到 " + found.length + " 个域名，但都探测不通" } };
    }
    rememberBase(alive[0], candidateBases().concat(alive));
    return { state: next, ui: renderExchange(next) };
  }

  if (name === "probe") {
    const bases = candidateBases();
    if (bases.length === 0) {
      return { state: next, error: { message: "先点「获取最新线路」" } };
    }
    let best = "";
    let bestMs = 2147483647;
    host.exclusive(() => {
      const stored = readState(stateName);
      for (const base of bases) {
        const delay = measure(base);
        stored["delay-" + base] = delay;
        const matched = /^(\d+)ms$/.exec(delay);
        if (matched) {
          const ms = parseInt(matched[1], 10);
          if (ms < bestMs) {
            bestMs = ms;
            best = base;
          }
        }
      }
      writeState(stateName, stored);
    });
    if (best === "") {
      return { state: next, error: { message: "测速完成，无可用线路" } };
    }
    rememberBase(best, candidateBases());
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
    if (base === "" || probeBase(base) === "") {
      if (base !== "") markFailed(base);
      return { state: next, error: { message: "当前线路打不开，换一条试试" } };
    }
    return { state: next, ui: renderExchange(next) };
  }

  if (name === "reset") {
    host.exclusive(() => writeState(stateName, {}));
    return { state: next, ui: renderExchange(next) };
  }

  return { state: next };
}
