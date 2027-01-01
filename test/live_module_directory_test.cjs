const assert = require('node:assert/strict');
const { existsSync, readFileSync } = require('node:fs');
const { join } = require('node:path');
const { test } = require('node:test');

const modulePath = (id) => join(__dirname, '..', 'native', 'modules', id, 'main.js');

function moduleTest(id, name, run) {
  test(name, { skip: !existsSync(modulePath(id)) && 'Local fixture unavailable' }, run);
}

function load(id, respond) {
  const cache = new Map();
  const host = {
    cacheGet: (key) => cache.get(key),
    cacheSet: (key, value) => cache.set(key, value),
    loadState: () => '',
    log() {},
    utf8Decode: (body) => body.toString(),
    fetch(options) {
      const result = respond(new URL(options.url), options);
      const text = typeof result === 'string' ? result : JSON.stringify(result);
      return { status: 200, body: options.binary ? Buffer.from(text) : text };
    },
  };
  const module = { exports: {} };
  const code = readFileSync(modulePath(id), 'utf8');
  new Function('module', 'exports', 'host', code)(module, module.exports, host);
  return module.exports;
}

function ids(page) {
  assert.equal(typeof page.hasMore, 'boolean');
  return page.rooms.map((room) => room.id);
}

moduleTest('bililive', 'Bilibili preserves parent and child IDs and advances the open area endpoint', () => {
  const bili = load('bililive', (url) => {
    if (url.pathname.endsWith('/getList')) {
      return { code: 0, data: [{ id: 2, name: '网游', list: [{ id: 7, name: '游戏', pic: '//example.com/a.png' }] }] };
    }
    assert.equal(url.pathname, '/room/v1/Area/getRoomList');
    assert.equal(url.searchParams.get('parent_area_id'), '2');
    return { code: 0, data: [{ roomid: url.searchParams.get('page') + url.searchParams.get('area_id'), title: '房间' }] };
  });
  const parent = bili.liveCategories()[1];
  assert.equal(parent.id, 'p2');
  assert.deepEqual(parent.children, [{ id: 'p2:7', name: '游戏', icon: 'https://example.com/a.png' }]);
  assert.deepEqual(ids(bili.liveRoomsPage(parent.id, 2, 1)), ['20']);
  assert.deepEqual(ids(bili.liveRoomsPage(parent.children[0].id, 2, 1)), ['27']);
});

moduleTest('cc', 'CC joins official metadata, separates room entries and advances server offsets', () => {
  const configId = '67b32cdd1801fc391a6c2657';
  const cc = load('cc', (url, request) => {
    if (url.host === 'inf.ds.163.com') {
      return { code: 200, result: [{ appKey: 'game', name: '游戏' }, { appKey: 'room', name: '官方' }] };
    }
    if (url.host === 'inf-act.ds.163.com') {
      assert.equal(request.method, 'POST');
      assert.equal(JSON.parse(request.body).id, configId);
      return { code: 200, result: { id: configId, itemList: [{ name: '直播入口列表', itemList: [
        { name: 'game', content: 'https://cc.163.com/n/ds_category/3/?source=test' },
        { name: 'room', content: 'https://cc.163.com/99/?source=test' },
      ] }] } };
    }
    assert.ok(['/api/category/live/', '/api/category/3/'].includes(url.pathname));
    const start = Number(url.searchParams.get('start'));
    return { gametype: 3, lives: [{ cuteid: start + 10, gametype: 3, title: '游戏直播' }] };
  });
  const [, games, official] = cc.liveCategories();
  assert.deepEqual(games.children.map((item) => item.id), ['3']);
  assert.deepEqual(official.children.map((item) => item.id), ['official:99']);
  assert.deepEqual(ids(cc.liveRoomsPage(games.id, 2, 1)), ['11']);
  assert.deepEqual(ids(cc.liveRoomsPage('3', 2, 2)), ['12']);
  assert.deepEqual(ids(cc.liveRoomsPage('official:99', 1, 1)), ['99']);
  assert.deepEqual(ids(cc.liveRoomsPage(official.id, 2, 1)), []);
});

moduleTest('chzzk', 'CHZZK resumes the inclusive cursor once and pages a category snapshot', () => {
  let requests = 0;
  const row = (id, cat = 'game') => ({ liveId: id, liveTitle: `Live ${id}`, liveCategory: cat });
  const chzzk = load('chzzk', (url) => {
    if (url.pathname === '/service/v1/categories/live') {
      return { code: 200, content: { data: [{ categoryType: 'GAME', categoryId: 'game', categoryValue: 'Game' }] } };
    }
    if (url.pathname === '/service/v1/categories/GAME/game/lives') {
      return { code: 200, content: { liveInfoResponseList: [row(3), row(4, 'other'), row(5)] } };
    }
    assert.equal(url.pathname, '/service/v1/lives');
    requests++;
    if (url.searchParams.has('liveId')) {
      assert.equal(url.searchParams.get('size'), '2');
      assert.equal(url.searchParams.get('liveId'), '1');
      return { code: 200, content: { data: [row(1), row(2)], page: { next: { liveId: 1, concurrentUserCount: 10 } } } };
    }
    return { code: 200, content: { data: [row(1)], page: { next: { liveId: 1, concurrentUserCount: 10 } } } };
  });
  const [parent] = chzzk.liveCategories();
  assert.deepEqual(parent.children.map((item) => item.id), ['all', 'game']);
  const first = chzzk.liveRoomsPage(parent.id, 1, 1);
  const second = chzzk.liveRoomsPage('all', 2, 1, first.nextCursor);
  assert.deepEqual(ids(second), ['2']);
  assert.equal(second.hasMore, false);
  assert.equal(requests, 2);
  assert.deepEqual(ids(chzzk.liveRoomsPage('game', 2, 1)), ['5']);
});

moduleTest('douyinlive', 'Douyin sends the correct partition type and keeps non-aligned page boundaries', () => {
  const requests = [];
  const douyin = load('douyinlive', (url) => {
    const partition = url.searchParams.get('partition');
    const type = url.searchParams.get('partition_type');
    const offset = Number(url.searchParams.get('offset'));
    requests.push([partition, type, offset]);
    return { data: { data: Array.from({ length: 20 }, (_, i) => ({ web_rid: String(offset + i + 1), room: {} })) } };
  });
  assert.deepEqual(ids(douyin.liveRoomsPage('103,4', 2, 15)), Array.from({ length: 15 }, (_, i) => String(i + 16)));
  assert.deepEqual(ids(douyin.liveRoomsPage('1010045,1', 2, 20)), Array.from({ length: 20 }, (_, i) => String(i + 21)));
  assert.deepEqual(requests, [['103', '4', 0], ['103', '4', 20], ['1010045', '1', 20]]);
  assert.deepEqual(ids(douyin.liveRoomsPage('103,4,break', 1, 1)), []);
});

moduleTest('douyuchat', 'Douyu distinguishes parent, child and recommended mixList routes', () => {
  const requests = [];
  const douyu = load('douyuchat', (url) => {
    if (url.pathname === '/api/cate/list') {
      return { data: { cate1Info: [{ cate1Id: 1, cate1Name: '游戏' }], cate2Info: [{ cate1Id: 1, cate2Id: 1, cate2Name: '项目' }] } };
    }
    requests.push(url.pathname);
    return { data: { rl: [{ type: 1, rid: 7, rn: '直播' }, { type: 2, rid: 8, rn: '卡片' }], pgcnt: 2 } };
  });
  const parent = douyu.liveCategories()[1];
  assert.equal(parent.id, 'p1');
  assert.equal(parent.children[0].id, '1');
  const second = douyu.liveRoomsPage(parent.id, 2, 30);
  assert.deepEqual(ids(second), ['7']);
  assert.equal(second.hasMore, false);
  douyu.liveRoomsPage(parent.children[0].id, 1, 30);
  douyu.liveRoomsPage('', 1, 30);
  assert.deepEqual(requests, ['/gapi/rkc/directory/mixList/1_1/2', '/gapi/rkc/directory/mixList/2_1/1', '/gapi/rkc/directory/mixList/0_0/1']);
});

moduleTest('huyalive', 'Huya filters a parent by server bussType, and uses gameId for children', () => {
  const huya = load('huyalive', (url) => {
    if (url.hostname === 'live.cdn.huya.com') {
      return { data: [{ gid: { value: '19,20' }, gameFullName: '项目', totalCount: 0 }] };
    }
    const gameId = url.searchParams.get('gameId');
    const page = url.searchParams.get('page');
    if (gameId === '19') return { data: { totalPage: 2, datas: [{ profileRoom: '19', bussType: 8 }] } };
    assert.equal(gameId, '0');
    return { data: { totalPage: 2, datas: [{ profileRoom: '1', bussType: 1 }, { profileRoom: page + '9', bussType: 8 }] } };
  });
  const parent = huya.liveCategories().find((item) => item.id === 'g8');
  assert.equal(parent.children[0].id, '19');
  assert.deepEqual(ids(huya.liveRoomsPage(parent.id, 2, 30)), ['29']);
  assert.deepEqual(ids(huya.liveRoomsPage('19', 2, 30)), ['19']);
});

moduleTest('kuaishoulive', 'Kuaishou loads subsequent category pages and routes to the right board', () => {
  const requests = [];
  const ks = load('kuaishoulive', (url) => {
    const page = Number(url.searchParams.get('page'));
    if (url.pathname.endsWith('/category/data')) {
      const type = Number(url.searchParams.get('type'));
      const list = type === 6 ? [{ id: page === 1 ? '1000003' : '1000004', name: '娱乐' }] : type === 2 ? [{ id: '1', name: '游戏' }] : [];
      return { data: { list, hasMore: type === 6 && page === 1 } };
    }
    const id = url.searchParams.get('gameId');
    requests.push([url.pathname, id, page]);
    return { data: { list: [{ id: id + '_' + page, author: { id: 'author' } }], hasMore: page < 2 } };
  });
  const parent = ks.liveCategories().find((item) => item.id === 'type:6');
  assert.deepEqual(parent.children.map((item) => item.id), ['1000003', '1000004']);
  const first = ks.liveRoomsPage(parent.id, 1, 20);
  const second = ks.liveRoomsPage(parent.id, 2, 20, first.nextCursor);
  assert.deepEqual(ids(second), ['1000003_2@author']);
  assert.ok(second.hasMore);
  ks.liveRoomsPage('1', 2, 20);
  assert.deepEqual(requests, [
    ['/live_api/non-gameboard/list', '1000003', 1],
    ['/live_api/non-gameboard/list', '1000003', 2],
    ['/live_api/gameboard/list', '1', 2],
  ]);
});

moduleTest('picartolive', 'Picarto requests server-side category pagination and validates room category membership', () => {
  const row = (name, category, adult = false) => ({ name, adult, online: true, categories: [{ id: category, name: 'Art' }] });
  const picarto = load('picartolive', (url) => {
    if (url.pathname === '/api/languages-categories') return { categories: [{ id: 1, label: 'Art' }] };
    assert.equal(url.pathname, '/api/explore');
    assert.equal(url.searchParams.get('filter_params[adult]'), 'false');
    const page = Number(url.searchParams.get('page'));
    if (page === 2) assert.equal(url.searchParams.get('filter_params[categories]'), '1: true');
    else assert.equal(url.searchParams.has('filter_params[categories]'), false);
    return { current_page: page, per_page: 3, last_page: 2, data: [row('match', 1), row('other', 2), row('adult', 1, true)] };
  });
  const [parent] = picarto.liveCategories();
  assert.deepEqual(parent.children.map((item) => item.id), ['all', '1']);
  assert.deepEqual(ids(picarto.liveRoomsPage(parent.id, 1, 3)), ['match', 'other']);
  const second = picarto.liveRoomsPage('1', 2, 3);
  assert.deepEqual(ids(second), ['match']);
  assert.equal(second.hasMore, false);
});
