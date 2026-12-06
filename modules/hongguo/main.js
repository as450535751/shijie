
/* ===== v5 签名（源自 aston314/hongguo-tv webos，GPL-3.0）===== */
// 模块运行时兼容层：Uint8Array 补出 HgBuffer 常用方法，并造一个最小 crypto
// 完全不依赖 global / Node HgBuffer / Node crypto，只用 host
function __hgInstallShim(host) {
  var P = Uint8Array.prototype;
  var origToString = P.toString;

  function hx(b) {
    var s = '';
    for (var i = 0; i < b.length; i++) s += (b[i] < 16 ? '0' : '') + b[i].toString(16);
    return s;
  }
  var B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  function b64(b) {
    var out = '', i;
    for (i = 0; i + 2 < b.length; i += 3) {
      var n = (b[i] << 16) | (b[i + 1] << 8) | b[i + 2];
      out += B64[(n >> 18) & 63] + B64[(n >> 12) & 63] + B64[(n >> 6) & 63] + B64[n & 63];
    }
    var rest = b.length - i;
    if (rest === 1) {
      var n1 = b[i] << 16;
      out += B64[(n1 >> 18) & 63] + B64[(n1 >> 12) & 63] + '==';
    } else if (rest === 2) {
      var n2 = (b[i] << 16) | (b[i + 1] << 8);
      out += B64[(n2 >> 18) & 63] + B64[(n2 >> 12) & 63] + B64[(n2 >> 6) & 63] + '=';
    }
    return out;
  }

  if (!P.__hgbuf) {
    P.__hgbuf = 1;
    P.toString = function (enc) {
      if (enc === 'hex') return hx(this);
      if (enc === 'base64') return b64(this);
      if (enc === 'utf8' || enc === 'utf-8' || enc === undefined) return host.utf8Decode(this);
      return origToString.call(this);
    };
    P.readUInt32LE = function (o) {
      o = o || 0;
      return (this[o] | (this[o + 1] << 8) | (this[o + 2] << 16) | (this[o + 3] << 24)) >>> 0;
    };
    P.readUInt32BE = function (o) {
      o = o || 0;
      return ((this[o] << 24) | (this[o + 1] << 16) | (this[o + 2] << 8) | this[o + 3]) >>> 0;
    };
    P.readUInt16LE = function (o) {
      o = o || 0;
      return this[o] | (this[o + 1] << 8);
    };
    P.readUInt16BE = function (o) {
      o = o || 0;
      return (this[o] << 8) | this[o + 1];
    };
    P.writeUInt32LE = function (v, o) {
      o = o || 0;
      this[o] = v & 255;
      this[o + 1] = (v >>> 8) & 255;
      this[o + 2] = (v >>> 16) & 255;
      this[o + 3] = (v >>> 24) & 255;
      return o + 4;
    };
    P.writeUInt32BE = function (v, o) {
      o = o || 0;
      this[o] = (v >>> 24) & 255;
      this[o + 1] = (v >>> 16) & 255;
      this[o + 2] = (v >>> 8) & 255;
      this[o + 3] = v & 255;
      return o + 4;
    };
    P.writeFloatLE = function (v, o) {
      o = o || 0;
      var f = new Float32Array(1);
      f[0] = v;
      var u = new Uint8Array(f.buffer);
      for (var i = 0; i < 4; i++) this[o + i] = u[i];
      return o + 4;
    };
    P.copy = function (dst, dstStart, srcStart, srcEnd) {
      var start = srcStart || 0;
      var end = srcEnd === undefined ? this.length : srcEnd;
      var slice = this.subarray(start, end);
      for (var i = 0; i < slice.length; i++) dst[(dstStart || 0) + i] = slice[i];
      return slice.length;
    };
    P.equals = function (other) {
      if (!other || other.length !== this.length) return false;
      for (var i = 0; i < this.length; i++) if (this[i] !== other[i]) return false;
      return true;
    };
  }

  function from(x, enc) {
    if (typeof x === 'string') {
      if (enc === 'hex') {
        var n = x.length >> 1;
        var b = new Uint8Array(n);
        for (var i = 0; i < n; i++) b[i] = parseInt(x.substr(i * 2, 2), 16);
        return b;
      }
      if (enc === 'base64') return host.base64Decode(x);
      return host.utf8Encode(x);
    }
    if (x instanceof Uint8Array) {
      var c = new Uint8Array(x.length);
      c.set(x);
      return c;
    }
    if (Array.isArray(x)) return new Uint8Array(x);
    return new Uint8Array(0);
  }

  var BufferImpl = {
    alloc: function (n) { return new Uint8Array(n); },
    from: from,
    concat: function (arr) {
      var total = 0, i;
      for (i = 0; i < arr.length; i++) total += arr[i].length;
      var out = new Uint8Array(total), at = 0;
      for (i = 0; i < arr.length; i++) { out.set(arr[i], at); at += arr[i].length; }
      return out;
    },
    isBuffer: function (x) { return x instanceof Uint8Array; },
  };

  var cryptoImpl = {
    createHash: function () {
      var parts = [];
      return {
        update: function (b) { parts.push(typeof b === 'string' ? host.utf8Encode(b) : b); return this; },
        digest: function () { return host.md5(BufferImpl.concat(parts)); },
      };
    },
    randomBytes: function (n) { return host.randomBytes(n); },
  };

  return { HgBuffer: BufferImpl, crypto: cryptoImpl };
}



var __hgShim = (function () {
  var o = __hgInstallShim(host);
  return o;
}());
var HgBuffer = __hgShim.HgBuffer;
var crypto = __hgShim.crypto;
// 自动生成：v5 播放签名（源自 aston314/hongguo-tv webos/service，GPL-3.0）
// 依赖外层提供：crypto(md5/randomBytes) 与 HgBuffer 兼容层
var V5CONST = {"magic":"2d4b4fca49750d433fb5ae2c226dcc56","key":"b23c2a470a20d105dc3f8c4438f8272ed46d6c89ffdcdedd5108698d26e9489d","sbox":"53290fe9e51f316f90f74a7e034d367784ab49237cd0135cdc632c322fd3be0e2624a417ecd9151a7ff64f60730a87f9445ec6ada2f865d22b696c4188f24c0df37b75510b939f6bc2fe6883e68bc8c722181ba0bdb08c9871b50c9a16b46eea8eed20ba4b8a14e0fcf1468dbbef05a93e5a9d7dcf06898635c1fd99f5de287a80c594daaab19b6279fbd75070cb52eb2555c456e39e7839853874e2f0013ac0b64742d8ca10e4b79c955de8b843ce4ed464a6a72ed508091c92e7b3eedd1e1dd12afac321618fa3d65f9167c982f43d66a53c6a1997585b346dbf9672ff37cdbc073b2dae11453304df00815476b2a13fccdb30b957a8acafe127400248591238922563e36406d37a24100b7902a028044e218453c2a399199c9d13dc40c55ba67e502273850ebdc1a2e2188b8f2d9e3cb909b8c46a2a9f4a6dd93007eafa65b7b3a881aa908cc74f0ad76bbbb58617c37012ca05a469fd44e62eecf1e4" + 
    "272ce860c0ae5eadf99b20d8f0234174006f3f110d7657d01645d4eff8f71471cbfe1cb2f52648727bf3c9de55153e031b4d61757db63dbf7782eeafe9018a8891362fb14759ac32bab03b349aeb5a377c5156be4c8dfbe13a684bda39cf836697c894545fe0f2491acea9fc6252f4ff1e0fe72bd2df6e67a7f635e5bcc6d1a5dd951d89960887a18eb40c785cdb1f80ed42299333ab98cdd67f316cd54346585dccd759fb722789b08807cc0fda293f7e5e1819bb0353517020b31d3d00374952bea2c421e862040a9ec892a05b266b7a0d0cc316f483b81af39715657ffe32ad8de0c13077646035236ee5363e5f900e9a7cf850a81cd9960b6df73317226f99eaa6fff15cec34acb98246639b918ab2851466a7cdfc4ad1b52c2ae95a58d3734e47ddd5b7560193f644ef9c408b7dee39b4d6aabf4de761e3252d4c7ba3843187745d55e6a5db05d42b45caed43c0c5d0b64bfa9d94a4a9d8f2f0e1a1" + 
    "08dcfd288fd2bc1fc7bd675412138169cb09249875ba3b68cfb11180afae104fc9789571c6dfce02413886796ae21e3c488cc21b9f423a066c2eabf98e2fdeeb5776e4f5d09a515ba58cbbab3e37b09fd4f6d9244df80512e84cd7956be301cf64f1429d58577cc241f3a2c655144f81aaf95a4e108da894b38970561ae9002619fbbac91fa922ed202bfc62cb08e0de2a7f3631435f8b47c8a3c563b4db4071ce74c46da6fa696a9e282d1e825d66"+"3b93bfd56c48dce1884bb10fccea063929f746443fd830a4232e53da21a1f2d1bdfebc3a02c10a1b8ad31d04fd616590d272ac737e98eb33af60528716bee78ec0ee8699031177277d9cff32542c67caf5f44591681335ae0e178f3409a7803db83892dde5b9b7f0c750e24aef077badd678a09b850b84ec1597e4963cb5e675df1c0d6fb618496ecd76c35c798325590c2fb27a5e","hashTable":[3954593711,128638146,3476129727,3759225087,1829502207,1513137086,3021657656,873991864,4063488879,2980414668,3435335111,1204935505,3579204574,1890078625,1464286226,4151247496,738688778,
    3658336976,4223168364,4257533696,1753874957,3866543782,2362848139,440175886,3437801579,1792077067,2689738519,3698437251,579197809,3585400230,1936688720,1700802668,1635574438,3827515774,172024131,1414414386,2296380202,1902910176,1279687304,95566771,3788552294,3131301048,2922607827,3275233872,386070363,4268598120,4038381384,1309670328,1923797261,650459709,4072464630,3025499521,1243971549,2352054946,2869640070,1029569300,1326462516,3548074711,1146027798,3943314385,1822977902,2640807,137919738,1605596550]};
var V5Carrier = (function () {
  

'use strict';
var constants = V5CONST;
return  function (data, ts, key, iv) {
  if (data.length < 248 || key.length !== 16 || iv.length !== 16)
    throw new Error('signature payload is too short');
  var branch = ts & 3,
    box = HgBuffer.from(constants.sbox, 'hex').slice(branch * 256, (branch + 1) * 256),
    con = [
      [2, 0, 3, 1],
      [1, 3, 2, 0],
      [3, 2, 1, 0],
      [2, 3, 1, 0]
    ][branch],
    orders = [
      [0, 9, 14, 15, 4, 13, 2, 7, 8, 1, 6, 3, 12, 5, 10, 11],
      [0, 9, 14, 11, 4, 13, 2, 3, 8, 1, 6, 15, 12, 5, 10, 7],
      [0, 9, 14, 3, 4, 13, 2, 15, 8, 1, 6, 11, 12, 5, 10, 7],
      [0, 9, 14, 15, 4, 13, 2, 3, 8, 1, 6, 11, 12, 5, 10, 7]
    ][branch],
    init = [0xbbb5de72, 0xd4638d5b, 0x92a5f73b, 0x89f8a1c9][branch],
    mk = HgBuffer.alloc(48),
    r = 8;
  for (var j = 0; j < 16; j++) mk[j] = key[j] ^ ((init >>> ((j % 4) * 8)) & 255);
  for (j = 4; j < 12; j++) {
    var prev = HgBuffer.from(mk.slice(j * 4 - 4, j * 4));
    if (j % 4 === 0)
      prev = HgBuffer.from([
        ((init >>> (r & 24)) & 255) ^ box[prev[1]],
        box[prev[2]],
        box[prev[3]],
        box[prev[0]]
      ]);
    r += 2;
    for (var k = 0; k < 4; k++) mk[j * 4 + k] = prev[k] ^ mk[j * 4 + k - 16];
  }
  function block(src) {
    var b = HgBuffer.from(src),
      prev,
      z,
      index,
      col,
      aa,
      cc,
      dd,
      ee,
      t;
    function add(base) {
      for (z = 0; z < b.length; z++) b[z] ^= mk[base + Math.floor(z / 4) * 4 + con[z % 4]];
    }
    add(0);
    for (var round = 1; round <= 2; round++) {
      prev = HgBuffer.from(b);
      for (z = 0; z < b.length; z++) {
        index = orders[z];
        b[z] = box[prev[con[Math.floor(index / 4)] * 4 + (index % 4)]];
      }
      if (round === 1) {
        prev = HgBuffer.from(b);
        for (z = 0; z < b.length; z++) b[z] = prev[Math.floor(z / 4) * 4 + con[z % 4]];
        var xt = function (x) {
          return x & 128 ? ((x << 1) ^ 0x1b) & 255 : (x << 1) & 255;
        };
        for (col = 0; col < 4; col++) {
          aa = b[col];
          cc = b[4 + col];
          dd = b[8 + col];
          ee = b[12 + col];
          t = aa ^ cc ^ dd ^ ee;
          b[col] ^= t ^ xt(aa ^ cc);
          b[4 + col] ^= t ^ xt(cc ^ dd);
          b[8 + col] ^= t ^ xt(dd ^ ee);
          b[12 + col] ^= t ^ xt(ee ^ aa);
        }
      }
      add(round * 16);
    }
    for (z = 0; z < b.length; z++) b[z] ^= mk[16 + z];
    return b;
  }
  var wire = [6, 5, 3, 4, 2, 7, 1, 0],
    compact = [1, 7, 3, 6, 2, 0, 4, 5],
    plain = HgBuffer.alloc(32);
  for (j = 0; j < 31; j++)
    for (k = 0; k < 8; k++) plain[j] |= ((data[j * 8 + k] >>> wire[k]) & 1) << compact[k];
  plain[31] = 1;
  var previous = HgBuffer.from(iv),
    encrypted = HgBuffer.alloc(32);
  for (j = 0; j < 32; j += 16) {
    for (k = 0; k < 16; k++) plain[j + k] ^= previous[k];
    previous = block(plain.slice(j, j + 16));
    previous.copy(encrypted, j);
  }
  var out = HgBuffer.concat([HgBuffer.from([encrypted[31]]), data]);
  for (j = 0; j < 31; j++)
    for (k = 0; k < 8; k++) {
      var at = 1 + j * 8 + k;
      out[at] = (out[at] & ~(1 << wire[k])) | (((encrypted[j] >>> compact[k]) & 1) << wire[k]);
    }
  return out;
};

}());
var V5Passport = (function () {
  'use strict';

  /* crypto 由外层注入 */
  var SBOX = HgBuffer.from('fa7d086b9c59b34b045f39d0384a91990067a6209ff54d827326eedf18668333800319fbd9feaeaaa9b052c60bf379254e78b436ac5d1a279e88dbbd3c63ec4915c1301fdcb856d46ccdca0943c835a3ef1ef496d2fc0e727b9484d1ea455a62023fd31281342bdd7ee628f2a54613013b21f66137292a0ded8cafbf9d5cbb24760f75e45389e1988db19a65704f544c58ab6e6f8b23c407110cbacfa0a48ed8053d14b2da74c3d7e7bed67fde48163e8590a155b7774222c986502e17f964312c9bf16d1c4468e3e9a89397cb3257ebe5716aadc0ccc7c5fd601da22d47a7e251695e7ace0a41b6958ff7b987e03a06108ab5f85bd5f0bc92ff7c2fc2e81b40ec1bdabdba98910cb22b83413467fb0ad876b546055961237590872ae350154cacb179ebaee595470468f0863d518b0fca8ee4b94ef21282bc0ed5f7ef2825cf5b5de96a5502e133be93e7f5ad9d3e3924a8e2fa1757d07a0d0830d6b8a3' + 
    '8dfd079ac41e6e226497d21db0bf45663f6cdddb2780a711dca6c552f8c0b6c85c0073607ba01913aac935484bd3a4cd9f99f3104440547e29f4061fa2aba12f3cf6af856236217f5edf201ab3b4e6ff72848f6526945a77ea4378c74acc2c146bc6e87453fcd41cce317003188c96383289f13a5fd7f9a969b7633758c23bc371cb9e92018a0b4d889bbb4f6d6fe0fea549de561609ed9cc12dee817dd97cd12e425b4dc1a65dea44fd454e1ba13fd189e17d2faadbabad59cbb1ce9a28c9e0f670394ad7ff30f5ddbc573b118db2ee00b6e61a5a7cf9dec4cd2e80bbb94ca59f8408c66f426cf027e78b3a9c51fb6721754131a7ca20432ab7bfd97af2b5f88c2c23834f8f60a004133714e301c563665c7481df58bd68903dd2b334f419933229d649ae0d4bd8079eac1e2d0b40b872ba761071a8e4561d48fee5c24791da87269d1f886bc098be25099733a385165e7fdc6e54e9f7a9c8e8c377d082' + 
    '2bec02628a920e3eb00f05f3f19678388636183c24cf0ab453cc6165a4c794d5157e6def792235126a8e5206557b46645095e20cedd31703a29b99eb1cfcafd47369fa5ff72c1ebfc8e1f39f76807148aa94ad64fb89c660c332b34dd2e044dd5fa8b1c7682334c96d127fb7eb15bea9d17893a00c92a4d747e38ac270ab26419a79a7d814858fc06f56d08c11b92e3ce29dcf0ede035d463ecd38430f335ad91a656c223bfc30a688ea37a2b48d8e519cd640eef9f884f4ae97e9ca0a456757042f835cd5c5c482b6a391981f4aac96816ecb1b0908af1895497d54edfa16313adab866f5a5f1fe10010674cc63df7c2825f6ceb24f8be5bc8769bb8621070036e70b50599b1ce862581961f2bd275eba1de699423d0d2ab5dc5b29f02d4c537b6a734e3f75ff4ba1351755723920d3b0fdef02ec777ee42bdb90c1059e7ad4526b2413', 'hex');
  var ORDERS = HgBuffer.from('0f0704000908030a060b050d0e010c020f05080c0009020103070e060b0a0d04060500070c000a04080f010b0d09020e060b02050403080101070a000d0c090e0d070e0f0b0208030c0509010004060a0d0902060f0b0a040807000c0503010e0c090f07060f030e020d0405010b0a000c050a090e0802040407030f01060b000b0f0408020a0700090d06010e03050c0b060a0508020c03070f0e090d0001040906080f050800040a0b030d01020c0e090d0c0604070a03030f00080105020e01000d0f090a0b0e0402080703060c0501080a0c0f0905060b000304020e070d04080f000c0f0e0d0a01060207090503040205080d0b0a0606000e0f070c09030a08040f000b01060d0c0709030e05020a070b050f00020e0108030d0c0609040d070f08050f06040b0a0e0c090002030d0c020704010b0e0e08060f09050003', 'hex');
  var MD5C = [0xa7aefe20,0x7149f1d6,0x47e4ca07,0xe9b58f67,0x93b924de,0xc614d0f5,0x38afe0ef,0xb2bbad73,0xe24444c3,0x9d3aec9b,0xdf7b37e4,0xd8b16d40,0xf8ac31b8,0x76b9a90b,0x31d833ee,0x953fce64,0x353595a4,0x4609c13b,0x36925008,0x8c6d0925,0x5df5c177,0x1cfbf52b,0x8a4fa7f0,0x114ca35e,0x8193f984,0x7a7a8733,0x316ab4d5,0x3c20cfc9,0xa6d84453,0x3a18500c,0x798ec47a,0x97a76b28,0x66c4ff96,0x51716443,0x0dd2fc3b,0xb5696da7,0xbbeb3ac5,0x5c53d204,0xd32608ce,0x7279b9ec,0xf4188ecf,0xf7d793db,0x332cc491,0xab76ae15,0x9bebe727,0x18a01384,0x5be9f8a7,0x5f90a754,0x39b663c0,0x36673c83,0x7c92f514,0x9d7d94d7,0xe2e8d9aa,0x5f7e9ea9,0x7abd4551,0x569e05da,0x40a25632,0x3df5a9a5,0xbab37d80,0x454286dc,0x3f5d4e78,0x03d7b75d,0xb1fe4af7,0xa5ab26a3];

  function u32(n) { return n >>> 0; }
  function rol32(x, n) { n &= 31; return n ? ((x << n) | (x >>> (32 - n))) >>> 0 : x >>> 0; }
  function rol8(x, n) { n &= 7; return n ? ((x << n) | (x >>> (8 - n))) & 255 : x & 255; }
  function reverse8(x) { x = x & 255; var y = 0; for (var i = 0; i < 8; i++) y |= ((x >>> i) & 1) << (7 - i); return y; }
  function le32(n) { var b = HgBuffer.alloc(4); b.writeUInt32LE(n >>> 0, 0); return b; }
  function md5(data) { return crypto.createHash('md5').update(data).digest(); }
  function sm3(data) {
    var bitLength = data.length * 8, padded = HgBuffer.concat([data, HgBuffer.from([0x80])]);
    while (padded.length % 64 !== 56) padded = HgBuffer.concat([padded, HgBuffer.from([0])]);
    var tail = HgBuffer.alloc(8); tail.writeUInt32BE(Math.floor(bitLength / 4294967296), 0); tail.writeUInt32BE(bitLength >>> 0, 4); padded = HgBuffer.concat([padded, tail]);
    var v = [0x7380166f,0x4914b2b9,0x172442d7,0xda8a0600,0xa96f30bc,0x163138aa,0xe38dee4d,0xb0fb0e4e];
    function p0(x) { return (x ^ rol32(x, 9) ^ rol32(x, 17)) >>> 0; }
    function p1(x) { return (x ^ rol32(x, 15) ^ rol32(x, 23)) >>> 0; }
    for (var offset = 0; offset < padded.length; offset += 64) {
      var w = new Array(68), wp = new Array(64);
      for (var j = 0; j < 16; j++) w[j] = padded.readUInt32BE(offset + j * 4);
      for (j = 16; j < 68; j++) w[j] = (p1(w[j-16] ^ w[j-9] ^ rol32(w[j-3],15)) ^ rol32(w[j-13],7) ^ w[j-6]) >>> 0;
      for (j = 0; j < 64; j++) wp[j] = (w[j] ^ w[j+4]) >>> 0;
      var a=v[0], b=v[1], c=v[2], d=v[3], e=v[4], f=v[5], g=v[6], h=v[7];
      for (j = 0; j < 64; j++) {
        var t = j < 16 ? 0x79cc4519 : 0x7a879d8a;
        var ff = j < 16 ? (a ^ b ^ c) : ((a & b) | (a & c) | (b & c));
        var gg = j < 16 ? (e ^ f ^ g) : ((e & f) | (~e & g));
        var ss1 = rol32((rol32(a,12) + e + rol32(t,j)) >>> 0, 7);
        var ss2 = (ss1 ^ rol32(a,12)) >>> 0;
        var tt1 = (ff + d + ss2 + wp[j]) >>> 0;
        var tt2 = (gg + h + ss1 + w[j]) >>> 0;
        d=c; c=rol32(b,9); b=a; a=tt1; h=g; g=rol32(f,19); f=e; e=p0(tt2);
      }
      v = [(v[0]^a)>>>0,(v[1]^b)>>>0,(v[2]^c)>>>0,(v[3]^d)>>>0,(v[4]^e)>>>0,(v[5]^f)>>>0,(v[6]^g)>>>0,(v[7]^h)>>>0];
    }
    var out = HgBuffer.alloc(32); for (var k=0;k<8;k++) out.writeUInt32BE(v[k],k*4); return out;
  }
  function passportIV(data, iv) {
    for (var i=0;i<data.length;i++) { var x=data[i]; if ((i&1)===0) iv=(iv>>>4)^iv^(iv<<6)^x; else iv=~((iv>>>7)^iv^(x|(iv<<12))); iv >>>= 0; }
    return iv >>> 0;
  }
  function branch(query, body, ts) {
    var q=sm3(HgBuffer.from(query)), m=body.length?md5(body):HgBuffer.alloc(16);
    var iv=passportIV(le32(ts),passportIV(m,passportIV(q,0x20230928)));
    return {iv:iv,q:q,m:m};
  }
  function queryEscape(value) { return encodeURIComponent(String(value)).replace(/[!'()*]/g,function(c){return '%'+c.charCodeAt(0).toString(16).toUpperCase();}).replace(/%20/g,'+'); }
  function sortedQuery(values) { return Object.keys(values).sort().map(function(k){return queryEscape(k)+'='+queryEscape(values[k]);}).join('&'); }
  function appendVarint(out, value) { var n=Math.floor(value); while(n>127){out.push((n&127)|128); n=Math.floor(n/128);} out.push(n&127); }
  function protoSint(out, field, n) { appendVarint(out,field<<3); appendVarint(out,n<0?(-n*2-1):(n*2)); }
  function protoBlob(out, field, data) { if(!data.length)return; appendVarint(out,(field<<3)|2); appendVarint(out,data.length); Array.prototype.push.apply(out,data); }
  function protoText(out, field, text) { protoBlob(out,field,HgBuffer.from(text)); }
  function protoFloat(out,field,n) { appendVarint(out,(field<<3)|5); var b=HgBuffer.alloc(4); b.writeFloatLE(n,0); Array.prototype.push.apply(out,b); }
  function protoDevice(deviceID) {
    var d=[]; protoSint(d,1,1);protoSint(d,2,2);protoText(d,3,'8662');protoText(d,4,deviceID);protoText(d,5,'Ai6svO3PyrwDOUSmO6ZcResxu');protoText(d,6,'!noperm!');protoSint(d,7,-888888);protoSint(d,8,-888888);protoSint(d,9,3);protoSint(d,10,-888888);protoText(d,11,'!notset!');protoText(d,12,'Asia/Shanghai,8');protoText(d,13,'zh_CN');protoSint(d,14,4);
    [255.24993896484375,35.58599090576172,3.467449188232422,3.467449188232422,255.1754913330078,42.17544174194336].forEach(function(x,i){protoFloat(d,16+i,x);});
    protoText(d,22,'16');protoSint(d,23,41);protoSint(d,24,36);for(var f=25;f<=28;f++)protoSint(d,f,1728388016635+(f===28?2:0));protoSint(d,29,-1);
    ['25053RT47C','Redmi','25053RT47C','25053RT47C','Redmi','Redmi','Redmi'].forEach(function(x,i){protoText(d,30+i,x);});protoSint(d,38,31);return HgBuffer.from(d);
  }
  function passportProto(query,ts,nonce,deviceID,q,m,f13,version) {
    version=version||'7.3.5.32';
    var device=protoDevice(deviceID), report=[], env=[], count=[], p=[];
    protoSint(report,1,ts);protoSint(report,2,-2);protoSint(report,4,200);
    protoSint(env,1,110);protoSint(env,2,146331399);protoSint(env,3,146331396);protoSint(env,5,7);protoText(env,6,'v04.06.04.03-bugfix');protoSint(env,7,11001);protoBlob(env,12,device);protoBlob(env,13,report);protoText(env,14,version);
    protoSint(count,1,111);protoSint(count,2,10);protoSint(count,3,694367);protoSint(count,5,586952199);
    protoBlob(p,1,HgBuffer.from('f7e85ffad7d7dc3bd62ac87057cf6118','hex'));protoSint(p,2,3);protoSint(p,3,nonce);protoText(p,4,'8662');protoText(p,5,deviceID);protoText(p,6,'1588093228');protoText(p,7,version);protoText(p,8,'v04.06.04-ml-android');protoSint(p,9,67503104);protoBlob(p,10,HgBuffer.from('4001000000000000','hex'));protoSint(p,12,ts);protoBlob(p,13,f13);protoBlob(p,14,q.slice(0,6));protoBlob(p,15,HgBuffer.from(count));protoText(p,16,'AXYQOS6n2m60x1fVZHIrH3iol');protoSint(p,17,ts);protoBlob(p,19,sm3(HgBuffer.concat([HgBuffer.from(query),m,HgBuffer.from('none')])));protoText(p,20,'none');protoSint(p,21,312);protoBlob(p,23,HgBuffer.from(env));protoText(p,24,'{"cmr":16777216,"cmr2":16777216,"un_h":1879194040,"vpn":0,"kd":0,"fkd":3672518972,"pd":-1872573247,"dyn":"","do":0,"tk":true}');return HgBuffer.from(p);
  }
  function passportF13(iv,ts,q,m) {
    var group=Math.floor(((iv&15)-2)/3), seeds=[0x8980f29b,0xeb549c7f,0xb08726db,0xd40cb5e6,0xe8f559e4], count=(seeds[group]+ts)>>>0, shift=(count+5)&7;
    var pad=HgBuffer.from('8496779dd4150bf8','hex');
    for(var pi=0;pi<pad.length;pi++)pad[pi]=(pad[pi]*257>>>shift)&255;
    var msg=HgBuffer.concat([q,m,le32(ts),pad,HgBuffer.from([0xa0,1,0,0])]);
    var start=[0x79e0f2fb,0xc8b52570,0xebc2f8cd,0x7c104d93], end=[0x19be4866,0xe85986b4,0xe19b326e,0x71d1d7d4], shifts=[[7,12,17,22],[5,9,14,20],[4,11,16,23],[6,10,15,21]];
    // The fourth round uses the exact protocol rotation values below.
    shifts[2]=[4,11,16,23]; shifts[3]=[6,10,15,21];
    start=start.map(function(x){return rol32(x,-(count&31));});end=end.map(function(x){return rol32(x,-((count+6)&31));});
    var a=start[0],b=start[1],c=start[2],d=start[3];
    for(var i=0;i<64;i++){var round=Math.floor(i/16), f=round===0?((b&c)|(~b&d)):round===1?((b&d)|(c&~d)):round===2?(b^c^d):(c^(b|~d));var idx=ORDERS[group*64+i];var word=msg.readUInt32LE(idx*4);var x=(b+rol32((a+f+word+rol32(MD5C[i],-((count+1)&31)))>>>0,shifts[round][i%4]))>>>0;a=d;d=c;c=b;b=x;}
    var result=HgBuffer.alloc(20);[a,b,c,d].forEach(function(x,i){result.writeUInt32LE(((start[i]+x)^end[i])>>>0,i*4);});var check=0x20220420;for(i=0;i<12;i++){var v=result[i];check=i&1?((check>>>5)^check^(~(v|(check<<11))))>>>0:((check>>>3)^check^v^(check<<7))>>>0;}result.writeUInt32LE(((check|4)^0x1000000)>>>0,16);return result;
  }
  function pair(lo,hi){return {lo:lo>>>0,hi:hi>>>0};}
  function pairReadLE(b,o){return pair(b.readUInt32LE(o),b.readUInt32LE(o+4));}
  function pairWriteLE(b,o,x){b.writeUInt32LE(x.lo>>>0,o);b.writeUInt32LE(x.hi>>>0,o+4);}
  function pairXor(a,b){return pair(a.lo^b.lo,a.hi^b.hi);}
  function pairAdd(a,b){var lo=(a.lo+b.lo)>>>0;return pair(lo,(a.hi+b.hi+(lo<a.lo?1:0))>>>0);}
  function pairRotl(a,n){n&=63;if(!n)return pair(a.lo,a.hi);if(n===32)return pair(a.hi,a.lo);if(n<32)return pair((a.lo<<n)|(a.hi>>>(32-n)),(a.hi<<n)|(a.lo>>>(32-n)));n-=32;return pair((a.hi<<n)|(a.lo>>>(32-n)),(a.lo<<n)|(a.hi>>>(32-n)));}
  function pairRotr(a,n){return pairRotl(a,64-(n&63));}
  function helios(ts,nonce){var key=md5(HgBuffer.concat([le32(nonce),HgBuffer.from('8662')]));var raw=HgBuffer.from(key.toString('hex'));var k=pairReadLE(raw,0), pending=[pairReadLE(raw,8),pairReadLE(raw,16),pairReadLE(raw,24)], rounds=[k];for(var i=0;i<33;i++){var x=pairXor(pairAdd(pairRotr(pending[0],8),k),pair( i,0));pending=[pending[1],pending[2],x];k=pairXor(x,pairRotl(k,3));rounds.push(k);}var text=HgBuffer.from(String(ts)+'-1588093228-8662'),pad=16-text.length%16,plain=HgBuffer.concat([text,HgBuffer.alloc(pad,pad)]),out=HgBuffer.concat([le32(nonce),HgBuffer.alloc(plain.length)]);for(var at=0;at<plain.length;at+=16){var a=pairReadLE(plain,at),b=pairReadLE(plain,at+8);for(i=0;i<rounds.length;i++){b=pairXor(rounds[i],pairAdd(a,pairRotr(b,8)));a=pairXor(b,pairRotl(a,3));}pairWriteLE(out,4+at,a);pairWriteLE(out,12+at,b);}return out.toString('base64');}
  function gorgon(query,body,ts,nonce){var q=md5(HgBuffer.from(query)),m=body.length?md5(body):HgBuffer.alloc(16),data=HgBuffer.alloc(20);q.copy(data,0,0,4);m.copy(data,4,0,4);data.writeUInt32LE(67503104,12);data.writeUInt32BE(ts>>>0,16);var key=[0x4a,0x40,0x16,(nonce>>>8)&255,0x47,0x6c,1,nonce&255],s=new Array(256);for(var i=0;i<256;i++)s[i]=i;var j=0;for(i=0;i<256;i++){j=(j+s[i]+key[i%8])&255;s[i]=s[j];}j=0;for(i=0;i<20;i++){j+=s[i+1];var y=s[j&255];s[i+1]=y;data[i]^=s[(y*2)&255];}for(i=0;i<20;i++){data[i]=rol8(data[i],4);var next=i<19?data[i+1]:data[0];data[i]=~(reverse8(data[i]^next)^20)&255;}var head=HgBuffer.from([0x84,4,nonce&255,(nonce>>>8)&255,0x40,1]);return HgBuffer.concat([head,data]).toString('hex');}
  function xmxor(data,key){var out=HgBuffer.alloc(data.length);for(var i=0;i<data.length;i++){var k=(i*4)&28,a=key[k],b=key[k+1],v=(~(rol8(data[i],4)+a)^b)&255;v=(rol8(v,3)+b)&255;out[out.length-1-i]=~(v^a)&255;}var flag=out[out.length-1]^out[out.length-2],old=out[0];out[0]=(out[0]+(~flag))&255;out[1]=(out[1]+(out[0]^out[out.length-1]^254))&255;out[2]=(out[2]+((flag-old)^rol8(out[1],3)^2))&255;for(i=0;i<out.length-4;i++)out[i+3]=(out[i+3]+(~(rol8(out[i+2],3)^out[i+1]^(i+3))))&255;out[out.length-1]^=out[out.length-2];var sum=0;for(i=1;i<out.length;i++)sum=(sum+out[i])&255;out[0]=((out[0]^out[1])+sum)&255;return out;}
  function aesV3(data,ts){if(data.length<248)throw new Error('signature payload is too short');var branch=ts&3,box=SBOX.slice(branch*256,(branch+1)*256),con=[[1,0,2,3],[2,0,3,1],[0,1,3,2],[1,0,2,3]][branch],orders=[[0,9,14,11,4,13,2,7,8,1,6,15,12,5,10,3],[0,9,14,15,4,13,2,7,8,1,6,3,12,5,10,11],[0,9,14,7,4,13,2,11,8,1,6,3,12,5,10,15],[0,9,14,11,4,13,2,7,8,1,6,15,12,5,10,3]][branch],init=[0xca025ddc,0x823dc546,0xc9420583,0xc298225f][branch],key=HgBuffer.from('f1593376766ea98d34f31b057a9d5be4','hex'),mk=HgBuffer.alloc(48),r=8;for(var j=0;j<16;j++)mk[j]=key[j]^((init>>>((j%4)*8))&255);for(j=4;j<12;j++){var prev=HgBuffer.from(mk.slice(j*4-4,j*4));if(j%4===0)prev=HgBuffer.from([((init>>> (r&24))&255)^box[prev[1]],box[prev[2]],box[prev[3]],box[prev[0]]]);r+=2;for(var k=0;k<4;k++)mk[j*4+k]=prev[k]^mk[j*4+k-16];}
    function block(src){var b=HgBuffer.from(src),prev,z,index,col,aa,cc,dd,ee,t;function add(base){for(z=0;z<b.length;z++)b[z]^=mk[base+Math.floor(z/4)*4+con[z%4]];}add(0);for(var round=1;round<=2;round++){prev=HgBuffer.from(b);for(z=0;z<b.length;z++){index=orders[z];b[z]=box[prev[con[Math.floor(index/4)]*4+index%4]];}if(round===1){prev=HgBuffer.from(b);for(z=0;z<b.length;z++)b[z]=prev[Math.floor(z/4)*4+con[z%4]];var xt=function(x){return x&128?((x<<1)^0x1b)&255:(x<<1)&255;};for(col=0;col<4;col++){aa=b[col];cc=b[4+col];dd=b[8+col];ee=b[12+col];t=aa^cc^dd^ee;b[col]^=t^xt(aa^cc);b[4+col]^=t^xt(cc^dd);b[8+col]^=t^xt(dd^ee);b[12+col]^=t^xt(ee^aa);}}add(round*16);}for(z=0;z<b.length;z++)b[z]^=mk[16+z];return b;}
    var plain=HgBuffer.alloc(32);for(j=0;j<31;j++){var d=data.slice(j*8),v=d[0];plain[j]=((v>>>4)&2)|(d[1]&64)|((d[2]>>>2)&1)|((d[3]<<3)&128)|((d[4]>>>1)&4)|((d[5]<<3)&16)|((d[6]<<5)&32)|((d[7]>>>4)&8);}plain[31]=1;var previous=HgBuffer.from('1fe109a4125283f418de9e051a969e12','hex'),encrypted=HgBuffer.alloc(32);for(j=0;j<32;j+=16){for(k=0;k<16;k++)plain[j+k]^=previous[k];previous=block(plain.slice(j,j+16));previous.copy(encrypted,j);}var out=HgBuffer.concat([HgBuffer.from([encrypted[31]]),data]);for(j=0;j<31;j++){d=out.slice(1+j*8);v=encrypted[j];d[0]=(d[0]&~32)|(v<<4&32);d[1]=(d[1]&~64)|(v&64);d[2]=(d[2]&~4)|(v<<2&4);d[3]=(d[3]&~16)|(v>>>3&16);d[4]=(d[4]&~8)|(v<<1&8);d[5]=(d[5]&~2)|(v>>>3&2);d[6]=(d[6]&~1)|(v>>>5&1);d[7]=(d[7]&127)|(v<<4&128);}return out;}
  function medusa(query,ts,nonce,hashRand,xmRand,deviceID,iv,q,m,version){var f13=passportF13(iv,ts,q,m),p=passportProto(query,ts,nonce,deviceID,q,m,f13,version),signKey=HgBuffer.from('8ebdfa3806ecc5cee79423e6029ed82540bc2218bb7eaef71cb691f7aa8aa2f5','hex'),key=sm3(HgBuffer.concat([signKey,le32(hashRand),signKey])),d1=(hashRand>>>16)&255,seed=le32(~((((d1<<11)|(hashRand>>>24))^(d1>>>5)^d1)>>>0));p=HgBuffer.concat([HgBuffer.from('4001000000000000','hex'),xmxor(p,key)]);p=HgBuffer.from(p).reverse();for(var i=0;i<p.length;i++)p[i]^=seed[(~i)&3];var check=(0x18000001|((q[0]&63)<<14)|((f13[0]&63)<<8))>>>0;var body=HgBuffer.concat([HgBuffer.from([0x35]),le32(xmRand),le32(check),p,le32(hashRand).slice(2)]);var encrypted=aesV3(body,ts),header=HgBuffer.from('03000000f7e85ffad7d7dc3bd62ac87057cf6118','hex');for(i=0;i<20;i+=4)header.writeUInt32LE((header.readUInt32LE(i)^ts)>>>0,i);return HgBuffer.concat([header,le32(hashRand).slice(0,2),HgBuffer.from([0,1]),encrypted]);}
  function tune(values,body,stamp){for(var i=0;i<256;i++){values._rticket=String(stamp+i);var query=sortedQuery(values),b=branch(query,body,Math.floor(stamp/1000));if(((b.iv&15)%3)===2)return {query:query,branch:b,stamp:stamp+i};}throw new Error('unable to select signature branch');}
  function random32(){return crypto.randomBytes(4).readUInt32LE(0);}
  function sign(values,bodyBytes,stamp,deviceID,version){var tuned=tune(values,bodyBytes,stamp),query=tuned.query,b=tuned.branch,ts=Math.floor(stamp/1000)>>>0,n=[random32(),random32(),random32(),random32()],med=medusa(query,ts,n[0],n[1],n[2],deviceID,b.iv,b.q,b.m,version),h={
    'X-Khronos':String(ts),'X-SS-Req-Ticket':String(values._rticket),'X-Helios':helios(ts,n[3]),'X-Medusa':med.toString('base64'),'X-Gorgon':gorgon(query,bodyBytes,ts,n[0]&65535)
  };if(bodyBytes.length)h['X-SS-STUB']=b.m.toString('hex').toUpperCase();return {query:query,headers:h};}
  // Playback 551 protocol uses the existing SM3 and 32-bit-pair arithmetic so
  // this service also runs on webOS Node versions without native 64-bit integers.
  function playbackPad(data) {
    var n = 16 - data.length % 16;
    return HgBuffer.concat([data, HgBuffer.alloc(n, n)]);
  }
  function playbackParam(query, name) {
    var parts = query.split('&');
    for (var i = 0; i < parts.length; i++) {
      var at = parts[i].indexOf('='), key = at < 0 ? parts[i] : parts[i].slice(0, at);
      try {
        if (decodeURIComponent(key.replace(/\+/g, ' ')) === name) return decodeURIComponent((at < 0 ? '' : parts[i].slice(at + 1)).replace(/\+/g, ' '));
      } catch (ignored) {}
    }
    return '';
  }
  function playbackVarint(out, field, value) {
    appendVarint(out, field * 8); appendVarint(out, value >>> 0);
  }
  function playbackBlob(out, field, value) {
    appendVarint(out, field * 8 + 2); appendVarint(out, value.length);
    Array.prototype.push.apply(out, value);
  }
  function playbackText(out, field, value) { playbackBlob(out, field, HgBuffer.from(value)); }
  function playbackSimonKeys(seed) {
    var raw = seed || HgBuffer.from('fc78e0a9657a0c748ce51559903ccf03510e51d3cff232d71343e88a321c5304', 'hex');
    var sequence = pair(0x046d678b, 0x3dc94c3a), keys = [];
    for (var i = 0; i < 4; i++) keys.push(pairReadLE(raw, i * 8));
    for (i = 4; i < 72; i++) {
      var x = pairXor(pairRotr(keys[i - 1], 3), keys[i - 3]);
      var bit = pairRotr(sequence, (i - 4) % 62).lo & 1;
      keys.push(pairXor(pairXor(pairXor(pair(~keys[i - 4].lo, ~keys[i - 4].hi), x), pairRotr(x, 1)), pair(bit ^ 3, 0)));
    }
    return keys;
  }
  function playbackArgus(query, body, ts, nonce, registered) {
    var p = [], counters = [], device = [];
    playbackVarint(p, 1, 1077940818); playbackVarint(p, 2, 2); playbackVarint(p, 3, registered ? nonce & 0x7fffffff : nonce);
    playbackText(p, 4, playbackParam(query, 'aid') || '1967');
    playbackText(p, 5, playbackParam(query, 'device_id'));
    playbackText(p, 6, '1611921764');
    playbackText(p, 7, playbackParam(query, 'version_name'));
    playbackText(p, 8, registered ? 'v04.07.01-ml-android' : 'v04.04.05-ov-android');
    playbackVarint(p, 9, registered ? 135135744 : 134744640); playbackBlob(p, 10, HgBuffer.alloc(8));
    playbackVarint(p, 11, 0); playbackVarint(p, 12, ts << 1);
    playbackBlob(p, 13, sm3(body.length ? md5(body) : HgBuffer.alloc(16)).slice(0, 6));
    playbackBlob(p, 14, sm3(query ? HgBuffer.from(query) : HgBuffer.alloc(16)).slice(0, 6));
    playbackVarint(counters, 1, 1); playbackVarint(counters, 2, 1);
    playbackVarint(counters, 3, 1); playbackVarint(counters, 7, 0xc792eccc);
    playbackBlob(p, 15, HgBuffer.from(counters)); playbackText(p, 16, registered ? '' : playbackParam(query, 'iid'));
    playbackText(p, 20, 'none'); playbackVarint(p, 21, 738);
    if (registered) { playbackText(device, 1, '25053RT47C'); playbackText(device, 2, '16'); playbackText(device, 3, 'update_64'); playbackVarint(device, 4, 2147483648); }
    else { playbackText(device, 1, 'NX551J'); playbackVarint(device, 2, 8196); playbackVarint(device, 4, 0x80e0d800); }
    playbackBlob(p, 23, HgBuffer.from(device)); playbackVarint(p, 25, 2);
    var registeredKey = HgBuffer.from('ac1adaae95a7af94a5114ab3b3a97dd80050aa0a39314c40528caec95256c28c', 'hex');
    var plain = playbackPad(HgBuffer.from(p)), keys = playbackSimonKeys(registered ? sm3(HgBuffer.concat([registeredKey, HgBuffer.from('3ccc567b','hex'), registeredKey])) : null);
    for (var at = 0; at < plain.length; at += 16) {
      var a = pairReadLE(plain, at), b = pairReadLE(plain, at + 8);
      for (var i = 0; i < keys.length; i++) {
        var r1 = pairRotl(b, 1), r8 = pairRotl(b, 8);
        var next = pairXor(pairXor(pairXor(a, pair(r1.lo & r8.lo, r1.hi & r8.hi)), pairRotl(b, 2)), keys[i]);
        a = b; b = next;
      }
      pairWriteLE(plain, at, a); pairWriteLE(plain, at + 8, b);
    }
    if (registered) {
      var registeredMask = HgBuffer.from('d04ffdffd04ffdff','hex');
      for (i = 0; i < plain.length; i++) plain[i] ^= registeredMask[i % 8];
      var registeredFrame = HgBuffer.concat([registeredMask, plain]); registeredFrame.reverse();
      registeredFrame = playbackPad(HgBuffer.concat([HgBuffer.from('a6e783ee7001100918','hex'), registeredFrame, HgBuffer.from('567b','hex')]));
      var registeredCipher = crypto.createCipheriv('aes-128-cbc', md5(registeredKey.slice(0,16)), md5(registeredKey.slice(16))); registeredCipher.setAutoPadding(false);
      return HgBuffer.concat([HgBuffer.from('3ccc','hex'), registeredCipher.update(registeredFrame), registeredCipher.final()]).toString('base64');
    }
    var mask = HgBuffer.from('f2f7fcfff2f7fcff', 'hex');
    var frame = HgBuffer.concat([mask, plain, HgBuffer.from('eafb2cfe8568519154', 'hex')]);
    for (i = 8; i < frame.length; i++) frame[i] ^= mask[i % 8];
    frame.reverse();
    frame = playbackPad(HgBuffer.concat([frame, HgBuffer.from([0x61, 0x6f])]));
    var cipher = crypto.createCipheriv('aes-128-cbc', HgBuffer.from('d31e3718288a1027baab59f146a09a9c', 'hex'), HgBuffer.from('ea180a0336ed352fcd24e4d50018ae54', 'hex'));
    cipher.setAutoPadding(false);
    return HgBuffer.concat([HgBuffer.from([0xf2, 0x81]), cipher.update(frame), cipher.final()]).toString('base64');
  }
  function playbackLadon(ts, aid, nonce) {
    var seed = le32(nonce), raw = HgBuffer.from(md5(HgBuffer.concat([seed, HgBuffer.from(aid)])).toString('hex'));
    var k = pairReadLE(raw, 0), pending = [pairReadLE(raw, 8), pairReadLE(raw, 16), pairReadLE(raw, 24)], keys = [];
    for (var i = 0; i < 34; i++) {
      keys.push(k);
      var x = pairXor(pairAdd(pairRotr(pending[0], 8), k), pair(i, 0));
      pending = [pending[1], pending[2], x]; k = pairXor(x, pairRotl(k, 3));
    }
    var plain = playbackPad(HgBuffer.from(String(ts) + '-1611921764-' + aid));
    for (var at = 0; at < plain.length; at += 16) {
      var a = pairReadLE(plain, at), b = pairReadLE(plain, at + 8);
      for (i = 0; i < keys.length; i++) {
        b = pairXor(keys[i], pairAdd(a, pairRotr(b, 8))); a = pairXor(b, pairRotl(a, 3));
      }
      pairWriteLE(plain, at, a); pairWriteLE(plain, at + 8, b);
    }
    return HgBuffer.concat([seed, plain]).toString('base64');
  }
  // Playback shares the verified branch-2 primitives, but its version and
  // timestamps belong to this request, never to a logged-in account.
  function signPlayback(values,bodyBytes,stamp,deviceID) {
    values=Object.assign({},values,{ts:String(Math.floor(stamp/1000))});
    var result=sign(values,bodyBytes,stamp,deviceID,values.version_name);
    // Account Medusa and playback 551 are different profiles; sending both
    // causes HTTP 200 / empty body. Account sign() remains unchanged.
    delete result.headers['X-Medusa'];
    var ts=Math.floor(stamp/1000)>>>0;
    Object.assign(result.headers,{
      'X-Argus':playbackArgus(result.query,bodyBytes,ts,random32()),
      'X-Ladon':playbackLadon(ts,values.aid || '1967',random32()),
      'Sdk-Version':'2','X-Xs-From-Web':'0','X-Tt-Dt':'',
      'X-Tt-Store-Region':'cn','X-Tt-Store-Region-Src':'did'
    });
    return result;
  }
  function signSingleRegistered(values, body, stamp) {
    var params = Object.assign({}, values, { _rticket: String(stamp) });
    function escape(value) { return encodeURIComponent(String(value)).replace(/[!'()*]/g, function (c) { return '%' + c.charCodeAt(0).toString(16).toUpperCase(); }).replace(/%20/g, '+'); }
    var query = Object.keys(params).sort().map(function (key) { return escape(key) + '=' + escape(params[key]); }).join('&');
    var ts = Math.floor(stamp / 1000) >>> 0, payload = HgBuffer.alloc(20);
    md5(HgBuffer.from(query)).copy(payload,0,0,4); if (body.length) md5(body).copy(payload,4,0,4);
    HgBuffer.from([0,6,11,28]).copy(payload,12); payload.writeUInt32BE(ts,16);
    var key = HgBuffer.from('44b9b9d9a4aef9fca493aa757ca3c2c4a496938f','hex');
    for (var i=0;i<20;i++) payload[i] ^= key[i];
    for (i=0;i<20;i++) payload[i] = reverse8(rol8(payload[i],4) ^ payload[(i+1)%20]) ^ 255 ^ 20;
    return { query:query, headers:{
      'X-Argus':playbackArgus(query,body,ts,random32(),true), 'X-Ladon':playbackLadon(ts,'8662',random32()),
      'X-Gorgon':HgBuffer.concat([HgBuffer.from('8404401c0000','hex'),payload]).toString('hex'),
      'X-Khronos':String(ts), 'X-SS-Req-Ticket':String(stamp), 'X-SS-STUB':md5(body).toString('hex').toUpperCase()
    } };
  }
  function internationalGorgon(query,body,ts,nonce){var q=md5(HgBuffer.from(query)),m=body.length?md5(body):HgBuffer.alloc(16),data=HgBuffer.alloc(20);q.copy(data,0,0,4);m.copy(data,4,0,4);data.writeUInt32LE(67503104,12);data.writeUInt32BE(ts>>>0,16);var key=[0x4a,0x40,0x16,(nonce>>>8)&255,0x47,0x6c,1,nonce&255],s=new Array(256);for(var i=0;i<256;i++)s[i]=i;var j=0;for(i=0;i<256;i++){j=(j+s[i]+key[i%8])&255;var swap=s[i];s[i]=s[j];s[j]=swap;}var ii=0; j=0;for(i=0;i<data.length;i++){ii=(ii+1)&255;j=(j+s[ii])&255;swap=s[ii];s[ii]=s[j];s[j]=swap;data[i]^=s[(s[ii]+s[j])&255];}for(i=0;i<data.length;i++){data[i]=rol8(data[i],4);var next=i<19?data[i+1]:data[0];data[i]=~(reverse8(data[i]^next)^20)&255;}return HgBuffer.concat([HgBuffer.from([0x84,4,nonce&255,(nonce>>>8)&255,0x40,1]),data]).toString('hex');}
  function signInternational(values,bodyBytes,stamp){var tuned=tune(values,bodyBytes,stamp),query=tuned.query,ts=Math.floor(tuned.stamp/1000)>>>0,raw=crypto.randomBytes(14),be=HgBuffer.alloc(4);be.writeUInt32BE(ts,0);var trace=(('00000000'+tun32(tuned.stamp).toString(16)).slice(-8)+'10'+raw.slice(6).toString('hex'));var h={'X-Khronos':String(ts),'X-SS-Req-Ticket':String(values._rticket),'X-Argus':le32(ts).toString('base64'),'X-Ladon':be.toString('base64'),'X-Helios':helios(ts,raw.readUInt32LE(2)),'X-Gorgon':internationalGorgon(query,bodyBytes,ts,raw.readUInt16LE(0)),'X-TT-Trace-Id':'00-'+trace+'-'+trace.slice(0,16)+'-01'};if(bodyBytes.length)h['X-SS-STUB']=md5(bodyBytes).toString('hex').toUpperCase();return {query:query,headers:h};}
  function tun32(value){return value>>>0;}
  function le32(value){var b=HgBuffer.alloc(4);b.writeUInt32LE(value>>>0,0);return b;}
  return {signSingleRegistered:signSingleRegistered,playbackArgus:playbackArgus,playbackLadon:playbackLadon,signPlayback:signPlayback,sign:sign,signInternational:signInternational,sm3:sm3,branch:branch,passportF13:passportF13,passportProto:passportProto,helios:helios,gorgon:gorgon,medusa:medusa,aesV3:aesV3,internationalGorgon:internationalGorgon};
}());

var V5Signer = (function () {
  




var passport = V5Passport;
var constants = V5CONST;
var carrier = V5Carrier;
var MAGIC = HgBuffer.from(constants.magic, 'hex'),
  KEY = HgBuffer.from(constants.key, 'hex');
var started = Date.now(),
  processNonce = crypto
    .randomBytes(18)
    .toString('base64')
    .replace(/\+/g, '-')
    .replace(/\//g, '_')
    .replace(/=+$/, '');
function le32(n) {
  var b = HgBuffer.alloc(4);
  b.writeUInt32LE(n >>> 0, 0);
  return b;
}
function rol(x, n) {
  n &= 31;
  return ((x << n) | (x >>> ((32 - n) & 31))) >>> 0;
}
function rol8(x, n) {
  return ((x << n) | (x >>> (8 - n))) & 255;
}
function md5(b) {
  return crypto.createHash('md5').update(b).digest();
}
function f13(q, m, ts) {
  var seed = 0x9d4a97c2,
    count = (seed + ts) >>> 0,
    pad = HgBuffer.from([0xfa, 0x45, 0x61, 0xd7]);
  for (var i = 0; i < 4; i++) pad[i] = (pad[i] * 257) >>> ((count + 2) & 7);
  var data = HgBuffer.concat([q, m, le32(ts), pad, HgBuffer.from('00000000000001a0', 'hex')]),
    words = new Array(128);
  for (i = 0; i < 16; i++) words[i] = data.readUInt32BE(i * 4);
  for (i = 0; i < 112; i++) {
    var x = words[i + 1],
      y = words[i + 14];
    words[i + 16] =
      (words[i] +
        words[i + 9] +
        ((rol(x, 14) ^ rol(x, 25) ^ (x >>> 3)) >>> 0) +
        ((rol(y, 13) ^ rol(y, 15) ^ (y >>> 10)) >>> 0)) >>>
      0;
  }
  var initial = [
    0x7aba4fc8, 0x67166507, 0x6403fa00, 0x340f512f, 984304912, 3005047866, 2874125293, 2152413264
  ].map(function (n) {
    return rol(n, -(count & 31));
  });
  var d = initial.slice();
  for (i = 0; i < 96; i++) {
    var base = (seed + i) >>> 0,
      n1 = (((d[4] ^ d[0]) & d[1]) ^ d[4]) >>> 0;
    var n2 = (rol(d[1], 26) ^ rol(d[1], 21) ^ rol(d[1], 7)) >>> 0;
    var n4 =
      (words[base & 127] +
        n1 +
        n2 +
        rol(constants.hashTable[base & 63], -((count + 1) & 31)) +
        d[6]) >>>
      0;
    var n5 = (rol(d[3], 30) ^ rol(d[3], 19) ^ rol(d[3], 10)) >>> 0;
    var n6 = ((d[3] & d[5]) | ((d[3] | d[5]) & d[2])) >>> 0,
      old = d[7];
    d.unshift(d.pop());
    d[7] = (n5 + n6 + n4) >>> 0;
    d[0] = (old + n4) >>> 0;
  }
  var ret = HgBuffer.alloc(32),
    out = HgBuffer.alloc(20);
  for (i = 0; i < 8; i++) ret.writeUInt32BE((d[i] + initial[i]) >>> 0, i * 4);
  for (i = 0; i < 16; i++) out[i] = ret[i] ^ ret[i + 16];
  var check = 0x20220420;
  for (i = 0; i < 12; i++)
    check =
      (i & 1
        ? (check >>> 5) ^ check ^ ~(out[i] | (check << 11))
        : (check >>> 3) ^ check ^ out[i] ^ (check << 7)) >>> 0;
  out.writeUInt32LE((((check | 4) ^ 0x1000000) | 0x20) >>> 0, 16);
  return out;
}
function varint(out, n) {
  while (n > 127) {
    out.push(n % 128 | 128);
    n = Math.floor(n / 128);
  }
  out.push(n);
}
function sint(out, tag, n) {
  varint(out, tag * 8);
  varint(out, n < 0 ? -n * 2 - 1 : n * 2);
}
function blob(out, tag, value) {
  if (!value.length) return;
  varint(out, tag * 8 + 2);
  varint(out, value.length);
  for (var i = 0; i < value.length; i++) out.push(value[i]);
}
function text(out, tag, value) {
  blob(out, tag, HgBuffer.from(value));
}
function proto(values, ts, nonce, q, hash, proc) {
  var device = [],
    env = [],
    counters = [],
    p = [];
  sint(device, 1, 1);
  sint(device, 2, 2);
  text(device, 3, '8662');
  text(device, 4, values.device_id);
  text(device, 5, proc.nonce);
  text(device, 6, '!noperm!');
  text(device, 12, 'Asia/Shanghai,8');
  text(device, 13, 'zh_CN');
  text(device, 22, values.os_version);
  sint(device, 25, proc.started);
  text(device, 30, values.device_type);
  text(device, 31, 'HONOR');
  text(device, 32, values.device_type);
  text(device, 34, 'HONOR');
  text(env, 6, 'v04.10.03.04-bugfix');
  text(env, 8, values.channel);
  blob(env, 12, device);
  text(env, 14, values.version_name);
  [1, 2, 3, 5].forEach(function (n) {
    sint(counters, n, 1);
  });
  blob(p, 1, MAGIC);
  sint(p, 2, 5);
  sint(p, 3, nonce);
  text(p, 4, '8662');
  text(p, 5, values.device_id);
  text(p, 6, '646637794');
  text(p, 7, values.version_name);
  text(p, 8, 'v04.10.03-ml-android');
  sint(p, 9, 0x040a0300);
  blob(p, 10, HgBuffer.alloc(8));
  sint(p, 12, ts);
  blob(p, 13, hash);
  blob(p, 14, q.slice(0, 6));
  blob(p, 15, counters);
  sint(p, 17, ts);
  text(p, 20, 'none');
  // v04.10.03 uses wire value 738; 754 receives HTTP 200 / an empty body.
  sint(p, 21, 369);
  blob(p, 23, env);
  text(
    p,
    24,
    '{"cmr":16777216,"cmr2":16777216,"un_h":11,"vpn":0,"kd":0,"dyn":"","do":1,"tk":true}'
  );
  return HgBuffer.from(p);
}
function medusa(values, ts, q, m, n, proc) {
  var hash = f13(q, m, ts),
    message = proto(values, ts, n[0], q, hash, proc);
  var key = passport.sm3(HgBuffer.concat([KEY, le32(n[1]), KEY])),
    high = (n[1] >>> 16) & 255;
  var seed = le32(~(((high << 11) | (n[1] >>> 24)) ^ (high >>> 5) ^ high));
  var transformed = HgBuffer.concat([HgBuffer.alloc(8), xmxor(message, key)]).reverse();
  for (var i = 0; i < transformed.length; i++) transformed[i] ^= seed[~i & 3];
  var check = (0x18000001 | ((q[0] & 63) << 14) | ((hash[0] & 63) << 8)) >>> 0;
  var packed = HgBuffer.concat([
    HgBuffer.from([0xca]),
    le32(n[2]),
    le32(check),
    transformed,
    le32(n[1]).slice(2)
  ]);
  var encrypted = carrier(packed, ts, md5(KEY.slice(0, 16)), md5(KEY.slice(16)));
  var prefix = HgBuffer.concat([le32(5), MAGIC]),
    timestamp = le32(ts);
  for (i = 0; i < prefix.length; i++) prefix[i] ^= timestamp[i & 3];
  return HgBuffer.concat([prefix, le32(n[1]).slice(0, 2), HgBuffer.from([0, 1]), encrypted]).toString(
    'base64'
  );
}
function tune(values, body, stamp) {
  return tuneKeys(values, body, stamp, [
    'aid',
    'app_name',
    'version_code',
    'version_name',
    'manifest_version_code',
    'channel',
    'device_platform',
    'device_type',
    'os_version',
    'update_version_code',
    'iid',
    'cdid',
    'device_id',
    '_rticket'
  ]);
}
function tuneKeys(values, body, stamp, keys) {
  for (var offset = 0; offset < 1024; offset++) {
    var query = keys
      .map(function (key) {
        var value = key === '_rticket' ? String(stamp + offset) : values[key];
        return (
          key +
          '=' +
          encodeURIComponent(value).replace(/[!'()*]/g, function (c) {
            return '%' + c.charCodeAt(0).toString(16).toUpperCase();
          })
        );
      })
      .join('&');
    var b = passport.branch(query, body, Math.floor(stamp / 1000));
    if ((b.iv & 15) === 12) return { query: query, q: b.q, m: b.m };
  }
  throw new Error('unable to select v5 signature branch');
}
function sign(values, body, stamp) {
  return signKeys(values, body, stamp, [
    'aid',
    'app_name',
    'version_code',
    'version_name',
    'manifest_version_code',
    'channel',
    'device_platform',
    'device_type',
    'os_version',
    'update_version_code',
    'iid',
    'cdid',
    'device_id',
    '_rticket'
  ]);
}
function signKeys(values, body, stamp, keys) {
  var tuned = tuneKeys(values, body, stamp, keys),
    ts = Math.floor(stamp / 1000) >>> 0;
  var n = [0, 0, 0, 0].map(function () {
    return crypto.randomBytes(4).readUInt32LE(0);
  });
  return {
    query: tuned.query,
    headers: {
      'X-Khronos': String(ts),
      'X-Helios': helios(ts, n[3]),
      'X-Medusa': medusa(values, ts, tuned.q, tuned.m, n, {
        nonce: processNonce,
        started: started
      }),
      'X-SS-STUB': tuned.m.toString('hex').toUpperCase()
    }
  };
}
function pair(lo, hi) {
  return { lo: lo >>> 0, hi: hi >>> 0 };
}
function pairReadLE(b, o) {
  return pair(b.readUInt32LE(o), b.readUInt32LE(o + 4));
}
function pairWriteLE(b, o, x) {
  b.writeUInt32LE(x.lo >>> 0, o);
  b.writeUInt32LE(x.hi >>> 0, o + 4);
}
function pairXor(a, b) {
  return pair(a.lo ^ b.lo, a.hi ^ b.hi);
}
function pairAdd(a, b) {
  var lo = (a.lo + b.lo) >>> 0;
  return pair(lo, (a.hi + b.hi + (lo < a.lo ? 1 : 0)) >>> 0);
}
function pairRotl(a, n) {
  n &= 63;
  if (!n) return pair(a.lo, a.hi);
  if (n === 32) return pair(a.hi, a.lo);
  if (n < 32) return pair((a.lo << n) | (a.hi >>> (32 - n)), (a.hi << n) | (a.lo >>> (32 - n)));
  n -= 32;
  return pair((a.hi << n) | (a.lo >>> (32 - n)), (a.lo << n) | (a.hi >>> (32 - n)));
}
function pairRotr(a, n) {
  return pairRotl(a, 64 - (n & 63));
}
function helios(ts, nonce) {
  var key = md5(HgBuffer.concat([le32(nonce), HgBuffer.from('8662')]));
  var raw = HgBuffer.from(key.toString('hex'));
  var k = pairReadLE(raw, 0),
    pending = [pairReadLE(raw, 8), pairReadLE(raw, 16), pairReadLE(raw, 24)],
    rounds = [k];
  for (var i = 0; i < 33; i++) {
    var x = pairXor(pairAdd(pairRotr(pending[0], 8), k), pair(i, 0));
    pending = [pending[1], pending[2], x];
    k = pairXor(x, pairRotl(k, 3));
    rounds.push(k);
  }
  var text = HgBuffer.from(String(ts) + '-646637794-8662'),
    pad = 16 - (text.length % 16),
    plain = HgBuffer.concat([text, HgBuffer.alloc(pad, pad)]),
    out = HgBuffer.concat([le32(nonce), HgBuffer.alloc(plain.length)]);
  for (var at = 0; at < plain.length; at += 16) {
    var a = pairReadLE(plain, at),
      b = pairReadLE(plain, at + 8);
    for (i = 0; i < rounds.length; i++) {
      b = pairXor(rounds[i], pairAdd(a, pairRotr(b, 8)));
      a = pairXor(b, pairRotl(a, 3));
    }
    pairWriteLE(out, 4 + at, a);
    pairWriteLE(out, 12 + at, b);
  }
  return out.toString('base64');
}

function xmxor(data, key) {
  var out = HgBuffer.alloc(data.length);
  for (var i = 0; i < data.length; i++) {
    var k = (i * 4) & 28,
      a = key[k],
      b = key[k + 1],
      v = (~(rol8(data[i], 4) + a) ^ b) & 255;
    v = (rol8(v, 3) + b) & 255;
    out[out.length - 1 - i] = ~(v ^ a) & 255;
  }
  var flag = out[out.length - 1] ^ out[out.length - 2],
    old = out[0];
  out[0] = (out[0] + ~flag) & 255;
  out[1] = (out[1] + (out[0] ^ out[out.length - 1] ^ 254)) & 255;
  out[2] = (out[2] + ((flag - old) ^ rol8(out[1], 3) ^ 2)) & 255;
  for (i = 0; i < out.length - 4; i++)
    out[i + 3] = (out[i + 3] + ~(rol8(out[i + 2], 3) ^ out[i + 1] ^ (i + 3))) & 255;
  out[out.length - 1] ^= out[out.length - 2];
  var sum = 0;
  for (i = 1; i < out.length; i++) sum = (sum + out[i]) & 255;
  out[0] = ((out[0] ^ out[1]) + sum) & 255;
  return out;
}

return  { sign: sign, signKeys: signKeys, tune: tune, tuneKeys: tuneKeys, f13: f13, medusa: medusa, helios: helios };

}());

const siteBaseUrl = "https://hongguoduanju.com";
const appBaseUrl = "https://api5-normal-sinfonlineb.fqnovel.com";
const playbackBaseUrl = "https://api5-normal-sinfonlinea.fqnovel.com";
const appVersionCode = "74332";
const appVersionName = "7.4.3.32";
const playbackUserAgent = "com.phoenix.read/" + appVersionCode + " (Linux; U; Android 16; zh_CN; 25053RT47C; Build/BP2A.250605.031.A3; Cronet/TTNetVersion:8d40f833 2026-03-03 QuicVersion:21ac1950 2025-11-18)";
const appUserAgent = "com.phoenix.read/72232 (Linux; U; Android 16; zh_CN; 25053RT47C; Build/BP2A.250605.031.A3)";
const webUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.6 Mobile/15E148 Safari/604.1";
const deviceRegisterUrl = "https://log.snssdk.com/service/2/device_register/";
const mediaReferer = "https://novel.snssdk.com/";
const responseLimit = 20 * 1024 * 1024;
const cencScheme = "hongguo-cenc://";
const playUrlSalts = ["4dd4c2e6b83162090e52b3c7a6733ba41cb2462b829ab58a196b39db57177524f49baf7f08e8d68d26a72e37c1a95a2f1f05a51892aef2949732b62a38aadd58"];
const playUrlHeaderSize = 4;
const playUrlPattern = /^https?:\/\/\S+$/;
const fallbackCodecTypes = ["1", "3"];
const audioScheme = "hongguo-audio://";
const bookPrefix = "book-";
const legacySeriesPrefix = "hg-series-v1:";
const channelGroup = "频道";
const tagPrefix = "tag:";
const tagPattern = /^tag:cate_[0-9]{1,9}$/;
const numericIdPattern = /^[0-9]{1,32}$/;
const rankingMetricPattern = /^[0-9]+(?:\.[0-9]+)?[万亿]?热度$/;
const seasonSuffixPattern = /第\s*([0-9零〇一二两兩三四五六七八九十百]+)\s*([季部])[\p{P}\s]*$/u;
const secondMs = 1000;
const minuteMs = 60 * secondMs;
const danmakuMaxDurationMs = 24 * 60 * minuteMs;
const defaultMaxPages = 50;
const deviceRotations = 3;
const registerPauseMs = 10 * minuteMs;
const appRequestTimeoutMs = 20 * secondMs;
const searchTimeoutMs = 40 * secondMs;
const searchPageTimeoutMs = 12 * secondMs;
const searchSeasonTimeoutMs = 25 * secondMs;
const audioSearchTimeoutMs = 10 * secondMs;
const suggestionTimeoutMs = 5 * secondMs;
const seasonTimeoutMs = 25 * secondMs;
const rankingTimeoutMs = 18 * secondMs;
const searchPageSize = 10;
const searchNameCount = 50;
const suggestionLimit = 10;
const seasonLimit = 200;
const searchSeasonQueries = 32;
const seriesSeasonLimit = 60;
const tagPageSize = 12;
const cellPageSize = 6;
const audioSearchSize = 10;
const doubleColumnShowType = "506";
const searchSeriesTab = "29";
const audioSearchTab = "2";
const tagPanelCategory = "5000";

const paths = {
  videoDetail: "/novel/player/video_detail/v1/",
  videoModel: "/novel/player/video_model/v1/",
  videoTab: "/reading/bookapi/video_tab/multi_video_model/v1/",
  landpage: "/reading/distribution/category/landpage/v/",
  seriesPack: "/reading/distribution/book_pack_fields/inner_feed_detail/v1/",
  searchTab: "/reading/bookapi/search/tab/v/",
  tagLanding: "/reading/bookapi/new_category/landing/v/",
  bookmallTab: "/reading/bookapi/bookmall/tab/v1/",
  bookmallCellChange: "/reading/bookapi/bookmall/cell/change/v1/",
  audioDetail: "/reading/bookapi/detail/v1/",
  audioTone: "/reading/bookapi/audio/toneinfo/",
  audioDirectory: "/reading/bookapi/directory/all_items/v1/",
  audioPlayInfo: "/reading/reader/audio/playinfo/",
  audioSearch: "/reading/bookapi/search/tab/v1/",
};

const genres = [
  { key: "short_play", scene: "default", name: "真人剧" },
  { key: "comic_series", scene: "comic_series", name: "漫剧" },
  { key: "ai_series", scene: "ai_series", name: "AI剧" },
];

const audioCategories = [
  { key: "listen", tab: "5", name: "听书" },
  { key: "novel", tab: "2", name: "小说" },
];

const recommendationFeeds = [
  { key: "home_feed", tabType: "16", bottomTab: "7" },
  { key: "find_drama", tabType: "8", bottomTab: "" },
];

const rankingBoards = {
  "hongguo-hot": { path: "hot-drama", upstreamKey: "hongguo" },
  "hongguo-real": { path: "hot-real-drama", upstreamKey: "real" },
  "hongguo-comic": { path: "hot-comic-drama", upstreamKey: "comic" },
  "hongguo-ai": { path: "hot-ai-drama", upstreamKey: "ai" },
};

function failure(text, flags) {
  const error = new Error(text);
  if (flags) {
    Object.assign(error, flags);
  }
  return error;
}

function message(error) {
  return error !== null && typeof error === "object" && error.message !== undefined ? String(error.message) : String(error);
}

function joinErrors(...errors) {
  return new Error(errors.filter((error) => error).map(message).join("\n"));
}

function isRecord(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function isEmptyRecord(value) {
  return !isRecord(value) || Object.keys(value).length === 0;
}

function numericId(value) {
  return typeof value === "string" && numericIdPattern.test(value);
}

function mapString(row, ...keys) {
  if (!isRecord(row)) {
    return "";
  }
  for (const key of keys) {
    const value = row[key];
    if (typeof value === "string") {
      const trimmed = value.trim();
      if (trimmed !== "") {
        return trimmed;
      }
    } else if (typeof value === "boolean" || typeof value === "number") {
      return String(value);
    }
  }
  return "";
}

function mapStringList(row, ...keys) {
  const found = [];
  const add = (value) => {
    value = value.trim();
    if (value !== "" && !found.includes(value)) {
      found.push(value);
    }
  };
  if (!isRecord(row)) {
    return found;
  }
  for (const key of keys) {
    const value = row[key];
    if (typeof value === "string") {
      value.split(/[,/，、]/).forEach(add);
    } else if (Array.isArray(value)) {
      for (const item of value) {
        if (isRecord(item)) {
          add(mapString(item, "name", "title", "label", "tag"));
        } else if (item !== null && item !== undefined) {
          add(String(item));
        }
      }
    }
  }
  return found;
}

function firstNonEmpty(...values) {
  for (const value of values) {
    if (typeof value === "string" && value.trim() !== "") {
      return value.trim();
    }
  }
  return "";
}

function nested(value, ...keys) {
  let current = isRecord(value) ? value : null;
  for (const key of keys) {
    if (current === null) {
      break;
    }
    current = isRecord(current[key]) ? current[key] : null;
  }
  return current === null ? {} : current;
}

function anyList(value) {
  if (Array.isArray(value)) {
    return value;
  }
  if (isRecord(value)) {
    for (const key of ["list", "items", "data"]) {
      const found = anyList(value[key]);
      if (found.length > 0) {
        return found;
      }
    }
  }
  return [];
}

function parseInteger(text) {
  return typeof text === "string" && /^[+-]?\d+$/.test(text) ? parseInt(text, 10) : NaN;
}

function parseNumber(text) {
  return typeof text === "string" && /^[+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?$/.test(text) ? Number(text) : NaN;
}

function runeCount(text) {
  return Array.from(text).length;
}

function truncate(text, limit) {
  const trimmed = text.trim();
  const characters = Array.from(trimmed);
  return characters.length <= limit ? trimmed : characters.slice(0, limit).join("") + "...";
}

function displayTitle(drama) {
  if (typeof drama.title === "string" && drama.title.trim() !== "") {
    return drama.title;
  }
  if (typeof drama.name === "string" && drama.name.trim() !== "") {
    return drama.name;
  }
  return "短剧";
}

function stableSort(list, less) {
  return list
    .map((value, index) => ({ value, index }))
    .sort((left, right) => (less(left.value, right.value) ? -1 : less(right.value, left.value) ? 1 : left.index - right.index))
    .map((entry) => entry.value);
}

function cacheRead(key) {
  const raw = host.cacheGet(key);
  return raw === null ? null : JSON.parse(raw);
}

function cacheWrite(key, value, ttlMs) {
  host.cacheSet(key, JSON.stringify(value), ttlMs);
}

function parseJson(text) {
  const source = String(text === null || text === undefined ? "" : text);
  try {
    return JSON.parse(host.preserveIntegers(source));
  } catch (error) {
    return JSON.parse(preserveBigIntegers(source));
  }
}

// 兜底：宿主若把「字符串里的长数字」也加引号，JSON 会变非法（实测会在
// "jump_url":"...source=detail\"}]" 处报错）。这里自己扫一遍，只在字符串外
// 给 16 位以上整数加引号，既不误伤字符串，也不丢精度。
function preserveBigIntegers(text) {
  let out = "";
  let inString = false;
  let escaped = false;
  let digits = "";
  const flush = () => {
    if (digits === "") return;
    out += digits.length >= 16 ? '"' + digits + '"' : digits;
    digits = "";
  };
  for (let index = 0; index < text.length; index++) {
    const ch = text.charAt(index);
    if (inString) {
      out += ch;
      if (escaped) escaped = false;
      else if (ch === "\\") escaped = true;
      else if (ch === '"') inString = false;
      continue;
    }
    if (ch === '"') {
      flush();
      inString = true;
      out += ch;
      continue;
    }
    if (ch === "-" || (ch >= "0" && ch <= "9")) {
      digits += ch;
      continue;
    }
    flush();
    out += ch;
  }
  flush();
  return out;
}

function pad2(value) {
  return value < 10 ? "0" + value : String(value);
}

function chinaDate(ms) {
  const date = new Date(ms + 8 * 60 * minuteMs);
  return date.getUTCFullYear() + "-" + pad2(date.getUTCMonth() + 1) + "-" + pad2(date.getUTCDate());
}

function timestampDate(value) {
  let stamp = parseInteger(String(value).trim());
  if (!(stamp > 0)) {
    return "";
  }
  if (stamp > 100000000000) {
    stamp = Math.trunc(stamp / 1000);
  }
  const date = chinaDate(stamp * secondMs);
  const year = parseInt(date.slice(0, 4), 10);
  return year < 2000 || year > 2100 ? "" : date;
}

function validDate(year, month, day) {
  const date = new Date(Date.UTC(year, month - 1, day));
  return date.getUTCFullYear() === year && date.getUTCMonth() === month - 1 && date.getUTCDate() === day;
}

function normalizeDate(text) {
  const matches = String(text).trim().match(/\d{4}-\d{1,2}-\d{1,2}/g) || [];
  for (const match of matches) {
    const [year, month, day] = match.split("-").map((part) => parseInt(part, 10));
    if (year >= 2000 && year <= 2100 && month >= 1 && month <= 12 && day >= 1 && day <= 31) {
      return year + "-" + pad2(month) + "-" + pad2(day);
    }
  }
  return "";
}

function parseTime(text) {
  return typeof text === "string" ? Date.parse(text.replace(/(\.\d{3})\d+/, "$1")) : NaN;
}

function releaseStatusFromRemark(remark) {
  if (remark.includes("未完结") || remark.includes("更新至") || remark.includes("连载")) {
    return "ongoing";
  }
  if (/(?:全\s*\d+\s*集|\d+\s*集全|已完结|大结局)/.test(remark) || remark.includes("完结")) {
    return "finished";
  }
  return "unknown";
}

function nativeScore(score) {
  const trimmed = String(score || "").trim().replace(/^评分/, "").replace(/分$/, "").trim();
  const value = parseNumber(trimmed);
  return value > 0 && value <= 10 ? value.toFixed(1) : "";
}

function parseAddress(raw) {
  try {
    return host.parseUrl(raw);
  } catch (error) {
    return null;
  }
}

function httpAddress(raw) {
  const parsed = parseAddress(String(raw).trim());
  return parsed !== null && (parsed.scheme === "http" || parsed.scheme === "https") && parsed.hostname !== "" && !parsed.userInfo;
}

function coverAddress(...values) {
  for (let value of values) {
    value = typeof value === "string" ? value.trim() : "";
    if (value === "" || value.length > 8192) {
      continue;
    }
    if (value.startsWith("//")) {
      value = "https:" + value;
    }
    if (httpAddress(value)) {
      return value;
    }
  }
  return "";
}

function coverPathFromAny(value) {
  if (typeof value === "string") {
    const trimmed = value.trim();
    if (trimmed === "") {
      return "";
    }
    if (trimmed.startsWith("//")) {
      return "https:" + trimmed;
    }
    if (trimmed.startsWith("/api/ui/image")) {
      const parsed = parseAddress(trimmed);
      const nestedUrl = parsed === null ? "" : queryValue(parsed.query, "url").trim();
      if (nestedUrl !== "") {
        return nestedUrl;
      }
    }
    const parsed = parseAddress(trimmed);
    if (parsed !== null && parsed.scheme !== "") {
      return trimmed;
    }
    return trimmed.replace(/^\/+/, "");
  }
  if (isRecord(value)) {
    for (const key of ["url", "src", "path", "cover", "coverUrl", "cover_url", "image", "pic", "poster"]) {
      const found = coverPathFromAny(value[key]);
      if (found !== "") {
        return found;
      }
    }
  } else if (Array.isArray(value)) {
    for (const entry of value) {
      const found = coverPathFromAny(entry);
      if (found !== "") {
        return found;
      }
    }
  }
  return "";
}

function decodeQueryComponent(text) {
  try {
    return decodeURIComponent(text.replace(/\+/g, " "));
  } catch (error) {
    return null;
  }
}

function queryValue(query, name) {
  for (const part of String(query || "").split("&")) {
    if (part === "") {
      continue;
    }
    const separator = part.indexOf("=");
    const key = decodeQueryComponent(separator < 0 ? part : part.slice(0, separator));
    if (key === name) {
      const value = decodeQueryComponent(separator < 0 ? "" : part.slice(separator + 1));
      return value === null ? "" : value;
    }
  }
  return "";
}

function queryEscape(text) {
  return encodeURIComponent(text)
    .replace(/[!'()*]/g, (character) => "%" + character.charCodeAt(0).toString(16).toUpperCase())
    .replace(/%20/g, "+");
}

function encodeQuery(params) {
  return Object.keys(params)
    .sort()
    .map((key) => queryEscape(key) + "=" + queryEscape(String(params[key])))
    .join("&");
}

function htmlUnescape(text) {
  const named = { amp: "&", lt: "<", gt: ">", quot: '"', apos: "'", nbsp: "\u00a0" };
  return text.replace(/&(#[xX][0-9a-fA-F]+|#[0-9]+|[a-zA-Z]+);/g, (entity, body) => {
    if (body[0] === "#") {
      const code = body[1] === "x" || body[1] === "X" ? parseInt(body.slice(2), 16) : parseInt(body.slice(1), 10);
      return code > 0 && code <= 0x10ffff ? String.fromCodePoint(code) : entity;
    }
    return Object.prototype.hasOwnProperty.call(named, body) ? named[body] : entity;
  });
}

function extractAttr(block, name) {
  const match = new RegExp("\\b" + name.replace(/[.*+?^${}()|[\]\\-]/g, "\\$&") + "\\s*=\\s*[\"']([^\"']+)[\"']", "i").exec(block);
  return match ? htmlUnescape(match[1]).trim() : "";
}

function searchText(text) {
  const normalized = text.normalize("NFKC").replace(/[\s\p{P}]/gu, "").toLowerCase();
  return normalized === "" ? text.trim().toLowerCase() : normalized;
}

function searchKeyword(keyword) {
  keyword = String(keyword).trim().normalize("NFKC");
  if (keyword === "" || runeCount(keyword) > 80 || /\p{Cc}/u.test(keyword)) {
    throw new Error("请输入 1 至 80 个字符的搜索词");
  }
  return keyword;
}

function splitDramaId(id) {
  const trimmed = String(id || "").trim();
  const separator = trimmed.indexOf(":");
  if (separator < 0) {
    return ["", ""];
  }
  return [trimmed.slice(0, separator).trim().toLowerCase(), trimmed.slice(separator + 1).trim()];
}

function concatBytes(...parts) {
  let length = 0;
  for (const part of parts) {
    length += part.length;
  }
  const out = new Uint8Array(length);
  let offset = 0;
  for (const part of parts) {
    for (let index = 0; index < part.length; index++) {
      out[offset++] = part[index];
    }
  }
  return out;
}

function pad16(data) {
  const padding = 16 - (data.length % 16);
  const out = new Uint8Array(data.length + padding);
  for (let index = 0; index < out.length; index++) {
    out[index] = index < data.length ? data[index] : padding;
  }
  return out;
}

function sliceBytes(data, start, end) {
  const out = [];
  for (let index = start; index < end; index++) {
    out.push(data[index]);
  }
  return out;
}

function appendUvarint(out, value) {
  while (value >= 128) {
    out.push((value % 128) | 128);
    value = Math.floor(value / 128);
  }
  out.push(value);
}

function varintField(out, field, value) {
  appendUvarint(out, field * 8);
  appendUvarint(out, value);
}

function bytesField(out, field, value) {
  appendUvarint(out, field * 8 + 2);
  appendUvarint(out, value.length);
  for (let index = 0; index < value.length; index++) {
    out.push(value[index]);
  }
}

function u32le(data, offset) {
  return (data[offset] | (data[offset + 1] << 8) | (data[offset + 2] << 16) | (data[offset + 3] << 24)) >>> 0;
}

function rotl32(value, bits) {
  bits &= 31;
  return bits === 0 ? value >>> 0 : ((value << bits) | (value >>> (32 - bits))) >>> 0;
}

const mask64 = (1n << 64n) - 1n;

function readU64(data, offset) {
  return BigInt(u32le(data, offset)) | (BigInt(u32le(data, offset + 4)) << 32n);
}

function writeU64(data, offset, value) {
  const low = Number(value & 0xffffffffn);
  const high = Number(value >> 32n);
  for (let index = 0; index < 4; index++) {
    data[offset + index] = (low >>> (8 * index)) & 255;
    data[offset + 4 + index] = (high >>> (8 * index)) & 255;
  }
}

function rotl64(value, bits) {
  const shift = ((bits % 64) + 64) % 64;
  return shift === 0 ? value : ((value << BigInt(shift)) | (value >> BigInt(64 - shift))) & mask64;
}

function rotl8(value, bits) {
  return ((value << bits) | (value >>> (8 - bits))) & 255;
}

function reverse8(value) {
  let out = 0;
  for (let bit = 0; bit < 8; bit++) {
    out = (out << 1) | ((value >>> bit) & 1);
  }
  return out;
}

function popCount(value) {
  let count = 0;
  for (; value > 0; value >>>= 1) {
    count += value & 1;
  }
  return count;
}

function sm3(input) {
  const length = input.length;
  const blocks = Math.ceil((length + 9) / 64);
  const data = new Uint8Array(blocks * 64);
  for (let index = 0; index < length; index++) {
    data[index] = input[index];
  }
  data[length] = 0x80;
  const bits = length * 8;
  const high = Math.floor(bits / 0x100000000);
  const low = bits >>> 0;
  for (let index = 0; index < 4; index++) {
    data[data.length - 8 + index] = (high >>> (24 - 8 * index)) & 255;
    data[data.length - 4 + index] = (low >>> (24 - 8 * index)) & 255;
  }
  const state = [0x7380166f, 0x4914b2b9, 0x172442d7, 0xda8a0600, 0xa96f30bc, 0x163138aa, 0xe38dee4d, 0xb0fb0e4e];
  const words = new Array(68);
  for (let offset = 0; offset < data.length; offset += 64) {
    for (let index = 0; index < 16; index++) {
      const at = offset + index * 4;
      words[index] = ((data[at] << 24) | (data[at + 1] << 16) | (data[at + 2] << 8) | data[at + 3]) >>> 0;
    }
    for (let index = 16; index < 68; index++) {
      const value = (words[index - 16] ^ words[index - 9] ^ rotl32(words[index - 3], 15)) >>> 0;
      words[index] = (value ^ rotl32(value, 15) ^ rotl32(value, 23) ^ rotl32(words[index - 13], 7) ^ words[index - 6]) >>> 0;
    }
    let [a, b, c, d, e, f, g, h] = state;
    for (let index = 0; index < 64; index++) {
      const early = index < 16;
      const constant = early ? 0x79cc4519 : 0x7a879d8a;
      const ff = (early ? a ^ b ^ c : (a & b) | (a & c) | (b & c)) >>> 0;
      const gg = (early ? e ^ f ^ g : (e & f) | (~e & g)) >>> 0;
      const rotated = rotl32(a, 12);
      const ss1 = rotl32((rotated + e + rotl32(constant, index)) >>> 0, 7);
      const tt1 = (ff + d + ((ss1 ^ rotated) >>> 0) + ((words[index] ^ words[index + 4]) >>> 0)) >>> 0;
      const tt2 = (gg + h + ss1 + words[index]) >>> 0;
      d = c;
      c = rotl32(b, 9);
      b = a;
      a = tt1;
      h = g;
      g = rotl32(f, 19);
      f = e;
      e = (tt2 ^ rotl32(tt2, 9) ^ rotl32(tt2, 17)) >>> 0;
    }
    [a, b, c, d, e, f, g, h].forEach((value, index) => {
      state[index] = (state[index] ^ value) >>> 0;
    });
  }
  const out = new Uint8Array(32);
  state.forEach((value, index) => {
    for (let shift = 0; shift < 4; shift++) {
      out[index * 4 + shift] = (value >>> (24 - 8 * shift)) & 255;
    }
  });
  return out;
}

let argusMaterial = null;

function argusSetup() {
  if (argusMaterial !== null) {
    return argusMaterial;
  }
  const key = host.hexDecode("ac1adaae95a7af94a5114ab3b3a97dd80050aa0a39314c40528caec95256c28c");
  const derived = sm3(concatBytes(key, [0x3c, 0xcc, 0x56, 0x7b], key));
  const rounds = [];
  for (let index = 0; index < 4; index++) {
    rounds.push(readU64(derived, index * 8));
  }
  for (let index = 4; index < 72; index++) {
    let mixed = rotl64(rounds[index - 1], -3) ^ rounds[index - 3];
    mixed ^= rotl64(mixed, -1);
    rounds.push((~rounds[index - 4] & mask64) ^ mixed ^ ((0x3dc94c3a046d678bn >> BigInt((index - 4) % 62)) & 1n) ^ 3n);
  }
  argusMaterial = { rounds, aesKey: host.md5(sliceBytes(key, 0, 16)), iv: host.md5(sliceBytes(key, 16, 32)) };
  return argusMaterial;
}

function argusSeal(message) {
  const { rounds, aesKey, iv } = argusSetup();
  const data = pad16(message);
  for (let offset = 0; offset < data.length; offset += 16) {
    let left = readU64(data, offset);
    let right = readU64(data, offset + 8);
    for (const round of rounds) {
      const next = left ^ (rotl64(right, 1) & rotl64(right, 8)) ^ rotl64(right, 2) ^ round;
      left = right;
      right = next;
    }
    writeU64(data, offset, left);
    writeU64(data, offset + 8, right);
  }
  const xor = [0xd0, 0x4f, 0xfd, 0xff, 0xd0, 0x4f, 0xfd, 0xff];
  for (let index = 0; index < data.length; index++) {
    data[index] ^= xor[index % 8];
  }
  const reversed = Array.from(concatBytes(xor, data)).reverse();
  const container = pad16(concatBytes([0xa6, 0xe7, 0x83, 0xee, 0x70, 0x01, 0x10, 0x09, 0x18], reversed, [0x56, 0x7b]));
  return host.base64Encode(concatBytes([0x3c, 0xcc], host.aesCbcEncrypt(aesKey, iv, container)));
}

function playerArgus(query, body, timestamp, deviceId, nonce) {
  const bodyHash = body === null ? sm3(new Uint8Array(16)) : sm3(host.md5(body));
  const queryHash = sm3(host.utf8Encode(query));
  const counters = [];
  varintField(counters, 1, 1);
  varintField(counters, 2, 1);
  varintField(counters, 3, 1);
  varintField(counters, 7, 3348294860);
  const environment = [];
  bytesField(environment, 1, host.utf8Encode("25053RT47C"));
  bytesField(environment, 2, host.utf8Encode("16"));
  bytesField(environment, 3, host.utf8Encode("update_64"));
  varintField(environment, 4, 2147483648);
  const message = [];
  varintField(message, 1, 0x20200929 * 2);
  varintField(message, 2, 2);
  varintField(message, 3, u32le(nonce, 6) & 0x7fffffff);
  bytesField(message, 4, host.utf8Encode("8662"));
  bytesField(message, 5, host.utf8Encode(deviceId));
  bytesField(message, 6, host.utf8Encode("1611921764"));
  bytesField(message, 7, host.utf8Encode(appVersionName));
  bytesField(message, 8, host.utf8Encode("v04.07.01-ml-android"));
  varintField(message, 9, 135135744);
  bytesField(message, 10, new Uint8Array(8));
  varintField(message, 11, 0);
  varintField(message, 12, timestamp * 2);
  bytesField(message, 13, sliceBytes(bodyHash, 0, 6));
  bytesField(message, 14, sliceBytes(queryHash, 0, 6));
  bytesField(message, 15, counters);
  bytesField(message, 16, []);
  bytesField(message, 20, host.utf8Encode("none"));
  varintField(message, 21, 738);
  bytesField(message, 23, environment);
  varintField(message, 25, 2);
  return argusSeal(message);
}

function commentArgus(query, timestamp, nonce) {
  const message = [];
  varintField(message, 1, 0x20200929 * 2);
  varintField(message, 2, 2);
  varintField(message, 3, u32le(nonce, 6));
  bytesField(message, 4, host.utf8Encode("3019"));
  bytesField(message, 6, host.utf8Encode("1611921764"));
  bytesField(message, 7, host.utf8Encode("6.8.1.32"));
  bytesField(message, 8, host.utf8Encode("v04.07.01-ml-android"));
  varintField(message, 9, 135135744);
  bytesField(message, 10, new Uint8Array(8));
  varintField(message, 12, timestamp * 2);
  bytesField(message, 13, sliceBytes(sm3(new Uint8Array(16)), 0, 6));
  bytesField(message, 14, sliceBytes(sm3(host.utf8Encode(query)), 0, 6));
  const counters = [8, 2 + (nonce[10] % 49) * 2];
  for (const field of [2, 3, 4]) {
    appendUvarint(counters, field * 8);
    appendUvarint(counters, 1388734);
  }
  bytesField(message, 15, counters);
  bytesField(message, 20, host.utf8Encode("none"));
  varintField(message, 21, 738);
  return argusSeal(message);
}

function ladon(aid, timestamp, prefix, suffix) {
  const digest = host.utf8Encode(host.hexEncode(host.md5(concatBytes(prefix, host.utf8Encode(aid)))));
  let left = readU64(digest, 0);
  let right = readU64(digest, 8);
  const queue = [readU64(digest, 16), readU64(digest, 24)];
  const keys = [];
  for (let index = 0; index < 34; index++) {
    keys.push(left);
    const mixed = ((rotl64(right, -8) + left) & mask64) ^ BigInt(index);
    queue.push(mixed);
    left = mixed ^ rotl64(left, 3);
    right = queue.shift();
  }
  const data = pad16(host.utf8Encode(timestamp + "-1611921764-" + suffix));
  for (let offset = 0; offset < data.length; offset += 16) {
    let blockLeft = readU64(data, offset);
    let blockRight = readU64(data, offset + 8);
    for (const key of keys) {
      blockRight = key ^ ((blockLeft + rotl64(blockRight, -8)) & mask64);
      blockLeft = blockRight ^ rotl64(blockLeft, 3);
    }
    writeU64(data, offset, blockLeft);
    writeU64(data, offset + 8, blockRight);
  }
  return host.base64Encode(concatBytes(prefix, data));
}

function putUint32BE(data, offset, value) {
  for (let index = 0; index < 4; index++) {
    data[offset + index] = (value >>> (24 - 8 * index)) & 255;
  }
}

function signPlayer(rawQuery, body, aid, deviceId, nowMs, nonce) {
  const stamp = Math.floor(nowMs / secondMs) >>> 0;
  const headers = {};
  const queryHash = host.md5(rawQuery);
  const payload = new Array(20).fill(0);
  for (let index = 0; index < 4; index++) {
    payload[index] = queryHash[index];
  }
  if (body !== null) {
    const bodyHash = host.md5(body);
    for (let index = 0; index < 4; index++) {
      payload[4 + index] = bodyHash[index];
    }
    headers["X-SS-STUB"] = host.hexEncode(bodyHash).toUpperCase();
  }
  [0, 6, 11, 28].forEach((value, index) => {
    payload[12 + index] = value;
  });
  putUint32BE(payload, 16, stamp);
  const key = [0x44, 0xb9, 0xb9, 0xd9, 0xa4, 0xae, 0xf9, 0xfc, 0xa4, 0x93, 0xaa, 0x75, 0x7c, 0xa3, 0xc2, 0xc4, 0xa4, 0x96, 0x93, 0x8f];
  for (let index = 0; index < 20; index++) {
    payload[index] ^= key[index];
  }
  for (let index = 0; index < 20; index++) {
    const mixed = rotl8(payload[index], 4) ^ payload[(index + 1) % 20];
    payload[index] = reverse8(mixed) ^ 0xff ^ 20;
  }
  headers["X-Khronos"] = String(stamp);
  headers["X-Gorgon"] = host.hexEncode([0x84, 0x04, 0x40, 0x1c, 0, 0].concat(payload));
  headers["X-SS-Req-Ticket"] = String(nowMs);
  headers["X-Argus"] = playerArgus(rawQuery, body, stamp, deviceId, nonce);
  headers["X-Ladon"] = ladon(aid, stamp, sliceBytes(nonce, 2, 6), aid);
  return headers;
}

function signComment(rawQuery, aid, nowMs, nonce) {
  const stamp = Math.floor(nowMs / secondMs) >>> 0;
  const head2 = ((nonce[0] % 7) + 1) << 5;
  const head3 = 0xe0 | (nonce[1] & 15);
  const seed = new Array(20).fill(0);
  const hash = host.md5(rawQuery);
  for (let index = 0; index < 4; index++) {
    seed[index] = hash[index];
  }
  [0, 1, 7, 4].forEach((value, index) => {
    seed[12 + index] = value;
  });
  putUint32BE(seed, 16, stamp);
  const key = [0x4a, 0, 0x16, head3, 0x47, 0x6c, 0, head2];
  const box = [];
  for (let index = 0; index < 256; index++) {
    box.push(index);
  }
  let j = 0;
  for (let index = 0; index < 256; index++) {
    j = (j + box[index] + key[index & 7]) & 255;
    box[index] = box[j];
  }
  j = 0;
  for (let offset = 0; offset < 20; offset++) {
    const index = (offset + 1) & 255;
    j = (j + box[index]) & 255;
    box[index] = box[j];
    seed[offset] ^= box[(box[index] + box[j]) & 255];
  }
  for (let index = 0; index < 20; index++) {
    seed[index] = reverse8(rotl8(seed[index], 4) ^ seed[(index + 1) % 20]) ^ 0xeb;
  }
  return {
    "X-Gorgon": host.hexEncode([0x84, 4, head2, head3, 0, 0].concat(seed)),
    "X-Khronos": String(stamp),
    "X-SS-Req-Ticket": String(nowMs),
    "X-SS-STUB": "",
    "X-Argus": commentArgus(rawQuery, stamp, nonce),
    "X-Ladon": ladon(aid, stamp, sliceBytes(nonce, 2, 6), "3019"),
  };
}

// Derived from N3urda/hongguoTV Signer/AesV3/V5Constants and drpys 22261ad; SPDX-License-Identifier: GPL-3.0-only.
const playbackV5Magic = host.hexDecode("2d4b4fca49750d433fb5ae2c226dcc56");
const playbackV5SignKey = host.hexDecode("b23c2a470a20d105dc3f8c4438f8272ed46d6c89ffdcdedd5108698d26e9489d");
const playbackV5Sbox = host.hexDecode(
  "53290fe9e51f316f90f74a7e034d367784ab49237cd0135cdc632c322fd3be0e2624a417ecd9151a7ff64f60730a87f9445ec6ada2f865d22b696c4188f24c0d" +
  "f37b75510b939f6bc2fe6883e68bc8c722181ba0bdb08c9871b50c9a16b46eea8eed20ba4b8a14e0fcf1468dbbef05a93e5a9d7dcf06898635c1fd99f5de287a" +
  "80c594daaab19b6279fbd75070cb52eb2555c456e39e7839853874e2f0013ac0b64742d8ca10e4b79c955de8b843ce4ed464a6a72ed508091c92e7b3eedd1e1d" +
  "d12afac321618fa3d65f9167c982f43d66a53c6a1997585b346dbf9672ff37cdbc073b2dae11453304df00815476b2a13fccdb30b957a8acafe1274002485912" +
  "38922563e36406d37a24100b7902a028044e218453c2a399199c9d13dc40c55ba67e502273850ebdc1a2e2188b8f2d9e3cb909b8c46a2a9f4a6dd93007eafa65" +
  "b7b3a881aa908cc74f0ad76bbbb58617c37012ca05a469fd44e62eecf1e4272ce860c0ae5eadf99b20d8f0234174006f3f110d7657d01645d4eff8f71471cbfe" +
  "1cb2f52648727bf3c9de55153e031b4d61757db63dbf7782eeafe9018a8891362fb14759ac32bab03b349aeb5a377c5156be4c8dfbe13a684bda39cf836697c8" +
  "94545fe0f2491acea9fc6252f4ff1e0fe72bd2df6e67a7f635e5bcc6d1a5dd951d89960887a18eb40c785cdb1f80ed42299333ab98cdd67f316cd54346585dcc" +
  "d759fb722789b08807cc0fda293f7e5e1819bb0353517020b31d3d00374952bea2c421e862040a9ec892a05b266b7a0d0cc316f483b81af39715657ffe32ad8d" +
  "e0c13077646035236ee5363e5f900e9a7cf850a81cd9960b6df73317226f99eaa6fff15cec34acb98246639b918ab2851466a7cdfc4ad1b52c2ae95a58d3734e" +
  "47ddd5b7560193f644ef9c408b7dee39b4d6aabf4de761e3252d4c7ba3843187745d55e6a5db05d42b45caed43c0c5d0b64bfa9d94a4a9d8f2f0e1a108dcfd28" +
  "8fd2bc1fc7bd675412138169cb09249875ba3b68cfb11180afae104fc9789571c6dfce02413886796ae21e3c488cc21b9f423a066c2eabf98e2fdeeb5776e4f5" +
  "d09a515ba58cbbab3e37b09fd4f6d9244df80512e84cd7956be301cf64f1429d58577cc241f3a2c655144f81aaf95a4e108da894b38970561ae9002619fbbac9" +
  "1fa922ed202bfc62cb08e0de2a7f3631435f8b47c8a3c563b4db4071ce74c46da6fa696a9e282d1e825d663b93bfd56c48dce1884bb10fccea063929f746443f" +
  "d830a4232e53da21a1f2d1bdfebc3a02c10a1b8ad31d04fd616590d272ac737e98eb33af60528716bee78ec0ee8699031177277d9cff32542c67caf5f4459168" +
  "1335ae0e178f3409a7803db83892dde5b9b7f0c750e24aef077badd678a09b850b84ec1597e4963cb5e675df1c0d6fb618496ecd76c35c798325590c2fb27a5e"
);
const playbackV5HashTable = [
  0xebb64faf, 0x07aadcc2, 0xcf3187bf, 0xe01138ff, 0x6d0bfcff, 0x5a30a3be, 0xb41ad638, 0x34180eb8,
  0xf233eb6f, 0xb1a584cc, 0xccc30dc7, 0x47d1db51, 0xd55653de, 0x70a84fa1, 0x57473c12, 0xf76f0288,
  0x2c077f0a, 0xda0dcad0, 0xfbb86f6c, 0xfdc4cf00, 0x688a020d, 0xe676c6a6, 0x8cd6338b, 0x1a3c8d0e,
  0xcce8b06b, 0x6ad0ed0b, 0xa0522717, 0xdc71ac83, 0x2285db71, 0xd5b4dda6, 0x736f8650, 0x6560306c,
  0x617ce2a6, 0xe423417e, 0x0a40e143, 0x544e4032, 0x88dffb2a, 0x716c1ae0, 0x4c467a88, 0x05b23bb3,
  0xe1d0b866, 0xbaa3dcb8, 0xae3374d3, 0xc3381a50, 0x1702f75b, 0xfe6da368, 0xf0b4cf48, 0x4e0ffbb8,
  0x72aad10d, 0x26c53a3d, 0xf2bce0f6, 0xb4557581, 0x4a257fdd, 0x8c3182a2, 0xab0b3b86, 0x3d5dfb14,
  0x4f103634, 0xd37b52d7, 0x444eff16, 0xeb0a33d1, 0x6ca86f6e, 0x00284ba7, 0x08387cfa, 0x5fb37586
];
let playbackV5Process = null;

function playbackV5Le32(value) {
  return new Uint8Array([value & 255, (value >>> 8) & 255, (value >>> 16) & 255, (value >>> 24) & 255]);
}

function playbackV5IV(queryHashBytes, bodyMd5Bytes, ts) {
  let value = 0x20230928;
  for (const data of [queryHashBytes, bodyMd5Bytes, playbackV5Le32(ts)]) {
    for (let index = 0; index < data.length; index++) {
      value = (index & 1) === 0
        ? (value >>> 4) ^ value ^ (value << 6) ^ data[index]
        : ~((value >>> 7) ^ value ^ (data[index] | (value << 12)));
    }
  }
  return value;
}

function playbackV5Hash(queryHashBytes, bodyMd5Bytes, ts) {
  if (queryHashBytes.length !== 32 || bodyMd5Bytes.length !== 16) {
    throw new Error("V5 hash requires a 32-byte query hash and a 16-byte body hash");
  }
  if ((playbackV5IV(queryHashBytes, bodyMd5Bytes, ts) & 15) !== 12) {
    throw new Error("Unsupported V5 hash branch");
  }
  const iv = 0x9d4a97c2;
  const count = (iv + ts) | 0;
  const table = playbackV5HashTable.map((value) => rotl32(value, -((count + 1) & 255)));
  const shift = (count + 2) & 7;
  const padding = [0xfa, 0x45, 0x61, 0xd7].map((value) => ((value | (value << 8)) >>> shift) & 255);
  const data = concatBytes(queryHashBytes, bodyMd5Bytes, playbackV5Le32(ts), padding, [0, 0, 0, 0, 0, 0, 1, 0xa0]);
  const words = [];
  for (let index = 0; index < data.length; index += 4) {
    words.push((data[index] << 24) | (data[index + 1] << 16) | (data[index + 2] << 8) | data[index + 3]);
  }
  for (let index = 0; index < 112; index++) {
    const x = words[index + 1];
    const y = words[index + 14];
    words.push((words[index] + words[index + 9] +
      (rotl32(x, 14) ^ rotl32(x, 25) ^ (x >>> 3)) +
      (rotl32(y, 13) ^ rotl32(y, 15) ^ (y >>> 10))) | 0);
  }
  const initial = [0x7aba4fc8, 0x67166507, 0x6403fa00, 0x340f512f, 984304912, 3005047866, 2874125293, 2152413264]
    .map((value) => rotl32(value, -count));
  const state = initial.slice();
  for (let index = 0; index < 96; index++) {
    const base = (iv + index) | 0;
    const choose = ((state[4] ^ state[0]) & state[1]) ^ state[4];
    const sigma1 = rotl32(state[1], 26) ^ rotl32(state[1], 21) ^ rotl32(state[1], 7);
    const mixed = (words[base & 127] + choose + sigma1 + table[base & 63] + state[6]) | 0;
    const sigma0 = rotl32(state[3], 30) ^ rotl32(state[3], 19) ^ rotl32(state[3], 10);
    const majority = (state[3] & state[5]) | ((state[3] | state[5]) & state[2]);
    const old = state[7];
    state.unshift(state.pop());
    state[7] = (sigma0 + majority + mixed) | 0;
    state[0] = (old + mixed) | 0;
  }
  const digest = new Uint8Array(32);
  for (let index = 0; index < 8; index++) {
    putUint32BE(digest, index * 4, (state[index] + initial[index]) | 0);
  }
  const folded = new Uint8Array(16);
  for (let index = 0; index < 16; index++) {
    folded[index] = digest[index] ^ digest[index + 16];
  }
  let check = 0x20220420;
  for (let index = 0; index < 12; index++) {
    const even = (index & 1) === 0;
    const temp = (check >>> (even ? 3 : 5)) ^ check;
    check = (even ? folded[index] ^ (check << 7) : ~(folded[index] | (check << 11))) ^ temp;
  }
  return concatBytes(folded, playbackV5Le32(((check | 4) ^ 0x1000000) | 0x20));
}

function playbackV5Carrier(keyBytes, ivBytes, sourceBytes, ts) {
  if (keyBytes.length !== 16 || ivBytes.length !== 16 || sourceBytes.length < 248) {
    throw new Error("V5 carrier requires 16-byte key/IV and at least 248 source bytes");
  }
  const variant = ts & 3;
  const box = sliceBytes(playbackV5Sbox, variant * 256, (variant + 1) * 256);
  const con = [[2, 0, 3, 1], [1, 3, 2, 0], [3, 2, 1, 0], [2, 3, 1, 0]][variant];
  const order = [
    [0, 9, 14, 15, 4, 13, 2, 7, 8, 1, 6, 3, 12, 5, 10, 11],
    [0, 9, 14, 11, 4, 13, 2, 3, 8, 1, 6, 15, 12, 5, 10, 7],
    [0, 9, 14, 3, 4, 13, 2, 15, 8, 1, 6, 11, 12, 5, 10, 7],
    [0, 9, 14, 15, 4, 13, 2, 3, 8, 1, 6, 11, 12, 5, 10, 7]
  ][variant];
  const initial = [0xbbb5de72, 0xd4638d5b, 0x92a5f73b, 0x89f8a1c9][variant];
  const initialBytes = playbackV5Le32(initial);
  const expanded = new Uint8Array(48);
  for (let index = 0; index < 16; index++) {
    expanded[index] = initialBytes[index & 3] ^ keyBytes[index];
  }
  let rounds = 8;
  for (let index = 4; index < 12; index++) {
    const at = 4 * (index - 1);
    let a = expanded[at];
    let b = expanded[at + 1];
    let c = expanded[at + 2];
    let d = expanded[at + 3];
    if ((index & 3) === 0) {
      const next = ((initial >> (rounds & 24)) ^ box[b]) & 255;
      b = box[c];
      c = box[d];
      d = box[a];
      a = next;
    }
    rounds += 2;
    expanded[at + 4] = a ^ expanded[at - 12];
    expanded[at + 5] = b ^ expanded[at - 11];
    expanded[at + 6] = c ^ expanded[at - 10];
    expanded[at + 7] = d ^ expanded[at - 9];
  }
  function xt(value) {
    return ((value << 1) ^ ((value & 128) !== 0 ? 0x1b : 0)) & 255;
  }
  function block(value) {
    let rows = [0, 1, 2, 3].map((index) => sliceBytes(value, index * 4, index * 4 + 4));
    function addCon(offset) {
      for (let i = 0; i < 4; i++) {
        for (let j = 0; j < 4; j++) {
          rows[i][j] ^= expanded[(offset + i) * 4 + con[j]];
        }
      }
    }
    addCon(0);
    for (let round = 1; round <= 2; round++) {
      for (let i = 0; i < 4; i++) {
        for (let j = 0; j < 4; j++) {
          rows[i][j] = box[rows[i][j]];
        }
      }
      const before = rows.map((row) => row.slice());
      rows = con.map((index) => before[index]);
      const flat = concatBytes(...rows);
      for (let index = 0; index < 16; index++) {
        rows[Math.floor(index / 4)][index % 4] = flat[order[index]];
      }
      if (round === 1) {
        rows = rows.map((row) => con.map((index) => row[index]));
        for (let index = 0; index < 4; index++) {
          const mixed = rows[0][index] ^ rows[1][index] ^ rows[2][index] ^ rows[3][index];
          const first = rows[0][index];
          rows[0][index] ^= mixed ^ xt(rows[0][index] ^ rows[1][index]);
          rows[1][index] ^= mixed ^ xt(rows[1][index] ^ rows[2][index]);
          rows[2][index] ^= mixed ^ xt(rows[2][index] ^ rows[3][index]);
          rows[3][index] ^= mixed ^ xt(rows[3][index] ^ first);
        }
      }
      addCon(round * 4);
    }
    for (let i = 0; i < 4; i++) {
      for (let j = 0; j < 4; j++) {
        rows[i][j] ^= expanded[(4 + i) * 4 + j];
      }
    }
    return concatBytes(...rows);
  }
  const wire = [6, 5, 3, 4, 2, 7, 1, 0];
  const compact = [1, 7, 3, 6, 2, 0, 4, 5];
  const plaintext = new Uint8Array(32);
  for (let i = 0; i < 31; i++) {
    for (let j = 0; j < 8; j++) {
      plaintext[i] |= ((sourceBytes[i * 8 + j] >>> wire[j]) & 1) << compact[j];
    }
  }
  plaintext[31] = 1;
  const input = new Uint8Array(16);
  for (let index = 0; index < 16; index++) {
    input[index] = plaintext[index] ^ ivBytes[index];
  }
  const first = block(input);
  for (let index = 0; index < 16; index++) {
    input[index] = plaintext[index + 16] ^ first[index];
  }
  const key = concatBytes(first, block(input));
  const out = concatBytes([key[31]], sourceBytes);
  for (let i = 0; i < 31; i++) {
    for (let j = 0; j < 8; j++) {
      const at = 1 + i * 8 + j;
      out[at] = (out[at] & ~(1 << wire[j])) | (((key[i] >>> compact[j]) & 1) << wire[j]);
    }
  }
  return out;
}

function playbackV5Proto(fields) {
  const out = [];
  for (const [tag, value] of fields) {
    if (typeof value === "number") {
      varintField(out, tag, value < 0 ? -value * 2 - 1 : value * 2);
    } else {
      const bytes = typeof value === "string" ? host.utf8Encode(value) : value;
      if (bytes.length !== 0) {
        bytesField(out, tag, bytes);
      }
    }
  }
  return new Uint8Array(out);
}

function playbackV5Xmxor(data, key) {
  const encoded = new Uint8Array(data.length);
  for (let index = 0; index < data.length; index++) {
    const at = (index * 4) & 28;
    const d0 = key[at];
    const d1 = key[at + 1];
    let mixed = rotl8(data[index], 4) + d0;
    mixed = ~mixed ^ d1;
    mixed = rotl8(mixed & 255, 3);
    mixed = (mixed + d1) & 255;
    mixed ^= d0;
    encoded[data.length - index - 1] = ~mixed & 255;
  }
  const lastIndex = encoded.length - 1;
  const last = encoded[lastIndex] ^ encoded[lastIndex - 1];
  const first = encoded[0];
  encoded[0] = (~last + first) & 255;
  encoded[1] = ((encoded[0] ^ encoded[lastIndex] ^ 254) + encoded[1]) & 255;
  encoded[2] = (encoded[2] + ((last - first) ^ rotl8(encoded[1], 3) ^ 2)) & 255;
  for (let index = 0; index < encoded.length - 4; index++) {
    const mixed = rotl8(encoded[index + 2], 3) ^ encoded[index + 1] ^ (index + 3);
    encoded[index + 3] = (~mixed + encoded[index + 3]) & 255;
  }
  encoded[lastIndex] ^= encoded[lastIndex - 1];
  let sum = 0;
  for (let index = 1; index < encoded.length; index++) {
    sum += encoded[index];
  }
  encoded[0] = ((encoded[0] ^ encoded[1]) + sum) & 255;
  return encoded;
}

function playbackV5Helios(ts) {
  const prefix = host.randomBytes(4);
  const ascii = host.utf8Encode(host.hexEncode(host.md5(concatBytes(prefix, host.utf8Encode("8662")))));
  let left = readU64(ascii, 0);
  let right = readU64(ascii, 8);
  const queue = [readU64(ascii, 16), readU64(ascii, 24)];
  const keys = [];
  for (let index = 0; index < 34; index++) {
    keys.push(left);
    const mixed = ((rotl64(right, -8) + left) & mask64) ^ BigInt(index);
    queue.push(mixed);
    left = mixed ^ rotl64(left, 3);
    right = queue.shift();
  }
  const data = pad16(host.utf8Encode(ts + "-646637794-8662"));
  for (let offset = 0; offset < data.length; offset += 16) {
    let a = readU64(data, offset);
    let b = readU64(data, offset + 8);
    for (const key of keys) {
      b = key ^ ((a + rotl64(b, -8)) & mask64);
      a = b ^ rotl64(a, 3);
    }
    writeU64(data, offset, a);
    writeU64(data, offset + 8, b);
  }
  return host.base64Encode(concatBytes(prefix, data));
}

function playbackV5Medusa(queryHash, f13, ts, who, nowMs) {
  if (playbackV5Process === null) {
    playbackV5Process = {
      nonce: host.base64Encode(host.randomBytes(18)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, ""),
      started: nowMs
    };
  }
  const flags = new Uint8Array(8);
  const deviceInfo = playbackV5Proto([
    [1, 1], [2, 2], [3, "8662"], [4, who.device_id], [5, playbackV5Process.nonce],
    [6, "!noperm!"], [12, "Asia/Shanghai,8"], [13, "zh_CN"], [22, who.os_version],
    [25, playbackV5Process.started], [30, who.device_type], [31, who.device_brand],
    [32, who.device_type], [34, who.device_brand]
  ]);
  const env = playbackV5Proto([
    [6, "v04.10.03.04-bugfix"], [8, who.channel], [12, deviceInfo], [14, who.version_name]
  ]);
  const message = playbackV5Proto([
    [1, playbackV5Magic], [2, 5], [3, u32le(host.randomBytes(4), 0)], [4, "8662"],
    [5, who.device_id], [6, "646637794"], [7, who.version_name], [8, "v04.10.03-ml-android"],
    [9, 0x040a0300], [10, flags], [12, ts], [13, f13], [14, sliceBytes(queryHash, 0, 6)],
    [15, playbackV5Proto([[1, 1], [2, 1], [3, 1], [5, 1]])], [17, ts], [20, "none"],
    [21, 377], [23, env],
    [24, '{"cmr":16777216,"cmr2":16777216,"un_h":11,"vpn":0,"kd":0,"dyn":"","do":1,"tk":true}']
  ]);
  const nonce = u32le(host.randomBytes(4), 0);
  const hash = sm3(concatBytes(playbackV5SignKey, playbackV5Le32(nonce), playbackV5SignKey));
  const high = (nonce >>> 16) & 255;
  const seed = playbackV5Le32(~(((high << 11) | (nonce >>> 24)) ^ (high >>> 5) ^ high));
  const transformed = concatBytes(flags, playbackV5Xmxor(message, hash)).reverse();
  for (let index = 0; index < transformed.length; index++) {
    transformed[index] ^= seed[(~index) & 3];
  }
  const check = 0x18000001 | ((queryHash[0] & 63) << 14) | ((f13[0] & 63) << 8);
  const packed = concatBytes([0xca], host.randomBytes(4), playbackV5Le32(check), transformed, [(nonce >>> 16) & 255, (nonce >>> 24) & 255]);
  const encrypted = playbackV5Carrier(
    host.md5(sliceBytes(playbackV5SignKey, 0, 16)),
    host.md5(sliceBytes(playbackV5SignKey, 16, 32)),
    packed,
    ts
  );
  const prefix = concatBytes(playbackV5Le32(5), playbackV5Magic);
  const stamp = playbackV5Le32(ts);
  for (let index = 0; index < prefix.length; index++) {
    prefix[index] ^= stamp[index & 3];
  }
  return host.base64Encode(concatBytes(prefix, [nonce & 255, (nonce >>> 8) & 255, 0, 1], encrypted));
}

function signPlaybackV5(base, values, bodyBytes, nowMs) {
  const payload = bodyBytes === null || bodyBytes === undefined ? new Uint8Array(0) : bodyBytes;
  const keys = Object.keys(values);
  if (keys.indexOf("_rticket") < 0) {
    keys.push("_rticket");
  }
  const out = V5Signer.signKeys(values, payload, nowMs, keys);
  const ts = String(Math.floor(nowMs / 1000) >>> 0);
  const ticket = queryValue(out.query, "_rticket");
  const headers = {
    "X-Khronos": out.headers["X-Khronos"],
    "X-SS-Req-Ticket": ticket,
    "X-Helios": out.headers["X-Helios"],
    "X-Medusa": out.headers["X-Medusa"],
    "X-Argus": host.base64Encode(playbackV5Le32(Number(ts))),
    "X-Ladon": host.base64Encode(host.randomBytes(4)),
    "X-Gorgon": V5Passport.gorgon(out.query, payload, Number(ts), u32le(host.randomBytes(4), 0)),
    "sdk-version": "2",
    "passport-sdk-version": "5051452",
    "lc": "101",
    "x-vc-bdturing-sdk-version": "4.0.3.cn",
    "x-xs-from-web": "0",
    "x-ss-dp": "8662",
    "x-tt-store-region": "cn-gd",
    "x-tt-store-region-src": "did",
  };
  headers["Accept"] = "application/json; charset=utf-8,application/x-protobuf";
  if (payload.length) {
    headers["Content-Type"] = "application/json; charset=utf-8";
    headers["X-SS-STUB"] = out.headers["X-SS-STUB"];
    headers["x-reading-request"] = ticket + "-" + (u32le(host.randomBytes(4), 0) % 2000000000);
  }
  return { url: base + "?" + out.query, headers };
}

function contentKey(value) {
  if (value.length > 1024) {
    throw new Error("红果媒体密钥数据过长");
  }
  let raw;
  try {
    raw = host.base64Decode(value);
  } catch (error) {
    raw = null;
  }
  if (raw === null || raw.length < 3) {
    throw new Error("红果媒体密钥编码无效");
  }
  const tagLength = (raw[0] ^ raw[1] ^ raw[2]) - 48;
  const contentLength = raw.length - tagLength - 1;
  if (tagLength < 1 || contentLength < 33 || contentLength >= raw.length) {
    throw new Error("红果媒体密钥结构无效");
  }
  const seed = raw[raw.length - tagLength - 2] ^ raw[raw.length - tagLength - 1];
  let tag = "";
  for (let index = 0; index < tagLength; index++) {
    tag += String.fromCharCode(raw[raw.length - tagLength + index] ^ seed);
  }
  if (tag === "app_v2" || tag === "web_v2") {
    throw new Error("红果媒体密钥版本暂不支持");
  }
  const decoded = [];
  let previousEven = 250;
  let previousOdd = 85;
  for (let index = 0; index < contentLength; index++) {
    const current = raw[1 + index];
    let previous = previousEven;
    if (index % 2 === 0) {
      previousEven = current;
    } else {
      previous = previousOdd;
      previousOdd = current;
    }
    decoded.push(((previous ^ current) - 21 - popCount(index)) & 255);
  }
  const paddingCharacter = String.fromCharCode(decoded[0]);
  const padding = /^[0-9a-zA-Z]$/.test(paddingCharacter) ? parseInt(paddingCharacter, 36) : NaN;
  if (Number.isNaN(padding) || contentLength - padding - 1 !== 32) {
    throw new Error("红果媒体密钥内容无效");
  }
  const hex = String.fromCharCode.apply(null, decoded.slice(1, 33));
  let key;
  try {
    key = /^[0-9a-fA-F]{32}$/.test(hex) ? host.hexDecode(hex) : null;
  } catch (error) {
    key = null;
  }
  if (key === null || key.length !== 16) {
    throw new Error("红果媒体密钥不是有效的 AES-128 密钥");
  }
  return host.base64Encode(key);
}

function decodeBase64Text(value) {
  try {
    return host.utf8Decode(host.base64Decode(value)).trim();
  } catch (error) {
    return null;
  }
}

function mediaAddresses(info) {
  const addresses = [];
  const add = (value) => {
    if (typeof value === "string") {
      let address = value.trim();
      if (address.length > 8192) {
        return;
      }
      if (!httpAddress(address)) {
        address = decodeBase64Text(address);
        if (address === null) {
          return;
        }
      }
      if (httpAddress(address) && !addresses.includes(address)) {
        addresses.push(address);
      }
    } else if (Array.isArray(value)) {
      value.forEach(add);
    }
  };
  if (isRecord(info)) {
    for (const key of ["main_url", "backup_url", "backup_url_1", "backup_url_2", "backup_urls", "url_list"]) {
      add(info[key]);
    }
  }
  return addresses;
}

function randomHex(size) {
  return host.hexEncode(host.randomBytes(size));
}

function uuidLike() {
  const raw = randomHex(16);
  return raw.slice(0, 8) + "-" + raw.slice(8, 12) + "-" + raw.slice(12, 16) + "-" + raw.slice(16, 20) + "-" + raw.slice(20);
}

function newDeviceId() {
  let value = 0n;
  for (const byte of host.randomBytes(8)) {
    value = (value << 8n) | BigInt(byte);
  }
  return (1000000000000000000n + (value % 8000000000000000000n)).toString();
}

function emptyCursor() {
  return { offset: 0, sessionId: "", lastId: "", pageSignature: "", initialized: false, exhausted: false, updatedAt: "0001-01-01T00:00:00Z" };
}

function freshState() {
  return {
    version: 1,
    deviceId: newDeviceId(),
    installId: newDeviceId(),
    helperDeviceId: newDeviceId(),
    helperInstallId: newDeviceId(),
    feeds: {},
  };
}

function readState() {
  return cacheRead("state");
}

function writeState(state) {
  cacheWrite("state", state, 0);
  return state;
}

function currentState() {
  return readState() || host.exclusive(() => readState() || writeState(freshState()));
}

function updateState(change) {
  return host.exclusive(() => {
    const state = readState() || freshState();
    change(state);
    return writeState(state);
  });
}

function deviceOf(state, helper) {
  if (helper) {
    return [state.helperDeviceId || "", state.helperInstallId || "", state.helperRegistered === true];
  }
  return [state.deviceId || "", state.installId || "", state.registered === true];
}

function appQuery(deviceId, installId) {
  return {
    aid: "8662", app_name: "novelread", version_code: appVersionCode, version_name: appVersionName,
    manifest_version_code: appVersionCode, update_version_code: appVersionCode, channel: "update_64",
    device_platform: "android", os: "android", ssmix: "a", device_type: "25053RT47C",
    device_brand: "Redmi", language: "zh", os_api: "36", os_version: "16",
    resolution: "1280*2772", dpi: "520", ac: "wifi", device_id: deviceId, iid: installId,
  };
}

function registerDevice() {
  const header = {
    display_name: "红果免费短剧", aid: 8662, app_version: appVersionName, version_code: Number(appVersionCode),
    manifest_version_code: Number(appVersionCode), update_version_code: Number(appVersionCode), channel: "update_64", package: "com.phoenix.read",
    app_language: "zh", os: "Android", os_version: "16", os_api: 36, device_model: "25053RT47C",
    device_brand: "Redmi", device_manufacturer: "Xiaomi", cpu_abi: "arm64-v8a", density_dpi: 520,
    display_density: "xxhdpi", resolution: "2772x1280", language: "zh", timezone: 8, access: "wifi",
    openudid: randomHex(8), clientudid: uuidLike(), cdid: uuidLike(),
    region: "CN", tz_name: "Asia/Shanghai", tz_offset: 28800, sim_region: "cn", device_platform: "android",
    not_request_sender: 0, is_system_app: 0, sdk_flavor: "china", rom: "OS2.0", rom_version: "BP2A.250605.031.A3",
  };
  const body = JSON.stringify({ magic_tag: "ss_app_log", header, _gen_time: Date.now() });
  const query = appQuery("", "");
  delete query.device_id;
  delete query.iid;
  query.req_id = uuidLike();
  const ticket = host.reserve({ url: deviceRegisterUrl });
  query._rticket = String(Date.now());
  const response = host.fetch({
    method: "POST", url: deviceRegisterUrl + "?" + encodeQuery(query), body, ticket,
    limit: 64 * 1024, timeoutMs: appRequestTimeoutMs, followRedirects: true, anyStatus: true,
    headers: { "User-Agent": appUserAgent, Accept: "application/json", "Content-Type": "application/json; charset=utf-8" },
  });
  if (response.status >= 500) {
    throw new Error("红果设备注册 HTTP " + response.status);
  }
  let result;
  try {
    result = parseJson(response.body);
  } catch (error) {
    result = undefined;
  }
  if (result === undefined) {
    throw new Error("红果设备注册收到的不是接口数据（HTTP " + response.status + "）");
  }
  if (response.status !== 200) {
    throw failure("红果设备注册 HTTP " + response.status, { rejection: true });
  }
  const deviceId = mapString(result, "device_id_str", "device_id");
  const installId = mapString(result, "install_id_str", "install_id");
  if (!numericId(deviceId) || !numericId(installId) || deviceId === "0" || installId === "0") {
    throw failure("红果设备注册未返回设备号", { rejection: true });
  }
  return { deviceId, installId };
}

function ensureDevice(helper, rejected) {
  const settled = (state) => {
    const [current, , registered] = deviceOf(state, helper);
    return rejected === "" ? registered : rejected !== current;
  };
  if (settled(currentState())) {
    return;
  }
  host.exclusive(() => {
    const state = readState() || freshState();
    if (settled(state)) {
      return;
    }
    const paused = host.cacheGet("registerPause");
    if (paused !== null) {
      throw new Error("红果设备注册暂不可用：" + paused);
    }
    let registered;
    try {
      registered = registerDevice();
    } catch (error) {
      if (error.rejection) {
        host.cacheSet("registerPause", message(error), registerPauseMs);
      }
      throw error;
    }
    if (helper) {
      state.helperDeviceId = registered.deviceId;
      state.helperInstallId = registered.installId;
      state.helperRegistered = true;
    } else {
      state.deviceId = registered.deviceId;
      state.installId = registered.installId;
      state.registered = true;
    }
    writeState(state);
  });
}

function remainingMs(deadline) {
  return deadline === undefined ? Infinity : deadline - Date.now();
}

function timeoutError() {
  return failure("红果请求超时", { timeout: true });
}

function playbackQuery(deviceId, installId) {
  return {
    aid: "8662", app_name: "novelread", version_code: "72232", version_name: "7.2.2.32",
    manifest_version_code: "72232", update_version_code: appVersionCode, channel: "update_64",
    device_platform: "android", os: "android", ssmix: "a", device_type: "25053RT47C",
    device_brand: "Redmi", language: "zh", os_api: "36", os_version: "16",
    resolution: "1280*2772", dpi: "520", ac: "wifi",
    device_id: deviceId, iid: installId,
  };
}

function appRequest(method, path, extra, payload, options) {
  options = options || {};
  const comment = options.comment === true;
  const helper = options.helper === true;
  const deadline = options.deadline;
  const playback = path === paths.videoModel;
  const signedV5 = playback || path === paths.videoTab || (!comment && path !== paths.bookmallTab);
  const signed = !comment && path !== paths.bookmallTab;
  let lane = "";
  let registerError = null;
  if (signed) {
    try {
      ensureDevice(helper, "");
    } catch (error) {
      registerError = error;
    }
  }
  let [deviceId, installId] = deviceOf(currentState(), helper);
  if (helper) {
    if (deviceId === "" || !signed) {
      throw new Error("红果辅助设备不可用");
    }
    lane = "hongguo-helper";
  }
  const query = Object.assign(playback ? playbackQuery(deviceId, installId) : appQuery(deviceId, installId), extra || {});
  const body = payload === null || payload === undefined ? null : typeof payload === "string" ? payload : JSON.stringify(payload);
  const attempts = Math.min(Math.max(host.retries(), 1), 3);
  let lastError = null;
  let rotations = 0;
  for (let attempt = 0; attempt < attempts; attempt++) {
    if (attempt > 0) {
      if (remainingMs(deadline) <= attempt * secondMs) {
        throw lastError || timeoutError();
      }
      host.sleep(attempt * secondMs);
    }
    if (remainingMs(deadline) <= 0) {
      throw lastError || timeoutError();
    }
    const address = (playback ? playbackBaseUrl : appBaseUrl) + path;
    const nonce = comment ? host.randomBytes(11) : null;
    let ticket;
    try {
      ticket = host.reserve({ url: address, lane, background: options.background === true });
    } catch (error) {
      lastError = error;
      if (error.backoff) {
        throw error;
      }
      continue;
    }
    const now = Date.now();
    query._rticket = String(now);
    const rawQuery = encodeQuery(query);
    let requestUrl = address + "?" + rawQuery;
    const headers = signedV5
      ? { "User-Agent": playbackUserAgent, Accept: "application/json" }
      : { "User-Agent": appUserAgent, Accept: "application/json", "X-XS-From-Web": "0", "Sdk-Version": "2" };
    if (signedV5) {
      const prepared = signPlaybackV5(address, query, body === null ? null : host.utf8Encode(body), now);
      requestUrl = prepared.url;
      Object.assign(headers, prepared.headers);
    } else if (comment) {
      headers["Comment-Source"] = "601";
      headers["Server-Channel"] = "1000";
      Object.assign(headers, signComment(rawQuery, query.aid, now, nonce));
    } else if (signed) {
      Object.assign(headers, signPlayer(rawQuery, body, query.aid, query.device_id, now, host.randomBytes(11)));
    }
    if (body !== null) {
      headers["Content-Type"] = "application/json; charset=utf-8";
    }
    let response;
    try {
      response = host.fetch({
        method, url: requestUrl, headers, body: body === null ? "" : body, ticket,
        limit: responseLimit, timeoutMs: Math.min(appRequestTimeoutMs, remainingMs(deadline)),
        followRedirects: true, anyStatus: true, background: options.background === true,
      });
    } catch (error) {
      if (error.oversized) {
        throw new Error("红果 App 接口未返回有效数据");
      }
      lastError = error;
      if (error.backoff) {
        throw error;
      }
      continue;
    }
    if (response.status !== 200) {
      lastError = new Error("红果 App 接口 HTTP " + response.status);
      if (response.status >= 400 && response.status < 500) {
        throw lastError;
      }
      continue;
    }
    if (response.body.length === 0) {
      lastError = new Error("红果 App 接口未返回有效数据");
      if (signed && rotations < deviceRotations) {
        try {
          ensureDevice(helper, deviceId);
          registerError = null;
          rotations++;
          [deviceId, installId] = deviceOf(currentState(), helper);
          query.device_id = deviceId;
          query.iid = installId;
          attempt--;
        } catch (error) {
          registerError = error;
        }
      }
      if (registerError !== null) {
        lastError = new Error("红果 App 接口未返回有效数据（设备注册失败：" + message(registerError) + "）");
      }
      continue;
    }
    let result;
    try {
      result = parseJson(response.body);
    } catch (error) {
      result = null;
    }
    if (!isRecord(result)) {
      throw new Error("红果 App 接口返回格式异常");
    }
    const code = firstNonEmpty(mapString(result, "code", "Code", "status_code"), mapString(nested(result, "BaseResp"), "StatusCode"));
    if (code !== "" && code !== "0") {
      throw new Error("红果 App 接口暂不可用（" + truncate(code, 20) + "）");
    }
    return result;
  }
  throw lastError || new Error("红果 App 接口未返回有效数据");
}

function fetchSiteText(address, noCache) {
  return host.fetchText({ url: address, referer: siteBaseUrl + "/", noCache: noCache === true }).body;
}

function leadingJson(text, start) {
  const end = text.indexOf("</script>", start);
  if (end > start) {
    try {
      const value = parseJson(text.slice(start, end).replace(/[\s;]+$/, ""));
      return isRecord(value) ? value : null;
    } catch (error) {}
  }
  let depth = 0;
  let inString = false;
  let escaped = false;
  for (let index = start; index < text.length; index++) {
    const code = text.charCodeAt(index);
    if (inString) {
      if (escaped) {
        escaped = false;
      } else if (code === 92) {
        escaped = true;
      } else if (code === 34) {
        inString = false;
      }
      continue;
    }
    if (code === 34) {
      inString = true;
    } else if (code === 123 || code === 91) {
      depth++;
    } else if (code === 125 || code === 93) {
      depth--;
      if (depth === 0) {
        try {
          const value = parseJson(text.slice(start, index + 1));
          return isRecord(value) ? value : null;
        } catch (error) {
          return null;
        }
      }
    } else if (depth === 0 && code > 32) {
      return null;
    }
  }
  return null;
}

function parseRouterData(raw) {
  const match = /(?:window\.)?_ROUTER_DATA\s*=\s*/.exec(raw);
  return match ? leadingJson(raw, match.index + match[0].length) : null;
}

function routerLoaderMap(data, ...names) {
  const loader = nested(data, "loaderData");
  for (const name of names) {
    if (!isEmptyRecord(loader[name])) {
      return loader[name];
    }
  }
  for (const key of Object.keys(loader)) {
    for (const name of names) {
      const prefix = name.replace(/\$$/, "");
      if (prefix !== "" && key.startsWith(prefix) && !isEmptyRecord(loader[key])) {
        return loader[key];
      }
    }
  }
  return null;
}

function heat(row) {
  const hot = nested(row, "hot_score_data");
  const score = firstNonEmpty(mapString(hot, "score"), mapString(row, "hot_score"));
  if (score !== "") {
    const value = parseNumber(score);
    if (value >= 0 && Number.isFinite(value)) {
      return score;
    }
  }
  return mapString(hot, "text");
}

function onlineDate(row, now) {
  const date = timestampDate(mapString(row, "first_visible_time"));
  if (date !== "") {
    return date;
  }
  for (const value of anyList(row.sub_title_list)) {
    const label = mapString(nested(value), "content");
    if (label === "今日上新") {
      return chinaDate(now);
    }
    if (label === "昨日上新") {
      return chinaDate(now - 24 * 60 * minuteMs);
    }
    if (label.endsWith("上新")) {
      const found = normalizeDate(label);
      if (found !== "") {
        const [year, month, day] = found.split("-").map((part) => parseInt(part, 10));
        if (validDate(year, month, day)) {
          return found;
        }
      }
    }
  }
  return "";
}

function dramaFromRow(value, category) {
  if (!isRecord(value)) {
    return null;
  }
  const row = isEmptyRecord(value.video_data) ? value : value.video_data;
  const sourceId = firstNonEmpty(
    mapString(row, "series_id_str", "series_id"),
    mapString(value, "series_id_str", "series_id"),
    mapString(row, "keyword"),
    mapString(value, "keyword"),
  );
  if (!numericId(sourceId)) {
    return null;
  }
  const title = firstNonEmpty(mapString(row, "series_title", "series_name", "title"), mapString(value, "series_name", "name"), sourceId);
  const cover = firstNonEmpty(mapString(row, "series_cover", "cover"), mapString(value, "series_cover"));
  const intro = firstNonEmpty(mapString(row, "series_intro", "video_desc"), mapString(value, "series_intro"));
  const count = firstNonEmpty(mapString(row, "episode_cnt"), mapString(value, "episode_cnt"));
  let remark = firstNonEmpty(mapString(row, "episode_right_text"), mapString(value, "episode_right_text"));
  let releaseStatus = releaseStatusFromRemark(remark);
  const status = mapString(row, "series_status");
  if (status === "1") {
    releaseStatus = "finished";
  } else if (status === "0") {
    releaseStatus = "ongoing";
  }
  if (remark === "" && count !== "") {
    remark = "共" + count + "集";
  }
  const tags = mapStringList(row, "tags");
  for (const item of anyList(row.category_list)) {
    const name = mapString(item, "name");
    if (name !== "" && !tags.includes(name)) {
      tags.push(name);
    }
  }
  try {
    const schema = JSON.parse(mapString(row, "category_schema"));
    if (Array.isArray(schema)) {
      for (const item of schema) {
        if (isRecord(item) && typeof item.name === "string" && item.name !== "" && !tags.includes(item.name)) {
          tags.push(item.name);
        }
      }
    }
  } catch (error) {}
  let genre = mapString(row, "category_name", "categoryName", "category");
  if (genre === "" && tags.length > 0) {
    genre = tags[0];
  }
  return {
    id: host.dramaId(sourceId), source: host.source, sourceId, title, name: title, desc: intro, intro,
    cover, coverUrl: cover, categoryName: firstNonEmpty(genre, category), channelName: "红果", remark,
    totalEpisode: count, episodeCount: count, tags, releaseStatus, score: mapString(row, "score"),
    views: mapString(row, "series_play_cnt", "play_cnt"), heat: heat(row), onlineDate: onlineDate(row, Date.now()),
  };
}

function valueEmpty(value) {
  if (value === null || value === undefined) {
    return true;
  }
  const text = String(value).trim();
  return text === "" || text === "0";
}

function blank(value) {
  return typeof value !== "string" || value.trim() === "";
}

function mergeDramaMetadata(base, extra) {
  const merged = Object.assign({}, base);
  if ((merged.vip === null || merged.vip === undefined) && extra.vip !== null && extra.vip !== undefined) {
    merged.vip = extra.vip;
  }
  for (const key of ["id", "source", "sourceId", "title", "name", "desc", "intro", "channelName", "score", "views", "heat", "onlineDate"]) {
    if (blank(merged[key])) {
      merged[key] = extra[key];
    }
  }
  for (const key of ["cover", "coverUrl"]) {
    if (coverPathFromAny(merged[key]) === "") {
      merged[key] = extra[key];
    }
  }
  for (const key of ["totalEpisode", "episodeCount"]) {
    if (valueEmpty(merged[key])) {
      merged[key] = extra[key];
    }
  }
  if (blank(merged.categoryName) || (merged.categoryName === "首页" && !blank(extra.categoryName))) {
    merged.categoryName = extra.categoryName;
  }
  if (blank(merged.remark) || merged.remark === "在线观看") {
    merged.remark = extra.remark;
  }
  if (!Array.isArray(merged.tags) || merged.tags.length === 0) {
    merged.tags = extra.tags;
  }
  if (!merged.releaseStatus || merged.releaseStatus === "unknown") {
    merged.releaseStatus = extra.releaseStatus;
  }
  return merged;
}

function validCategory(category) {
  return genres.some((genre) => genre.key === category) || audioCategories.some((item) => item.key === category) || tagPattern.test(category);
}

function categories(force) {
  // 5 个内容频道（真人剧/漫剧/AI剧/听书/小说）同组；题材组来自站点 selector 行
  const base = genres.map((genre) => ({ id: genre.key, name: genre.name, group: channelGroup }))
    .concat(audioCategories.map((item) => ({ id: item.key, name: item.name, group: channelGroup })));
  let tags;
  try {
    tags = fetchTagCategories();
  } catch (error) {
    return { items: base, incomplete: true };
  }
  return base.concat(tags);
}

function catalogHasMore(state) {
  return genres.some((genre) => !state || !(state.feeds[genre.key] && state.feeds[genre.key].exhausted));
}

function catalogPage(page, category) {
  if (audioCategories.some((item) => item.key === category)) {
    return audioCatalogPage(page, category);
  }
  if (category.startsWith(tagPrefix)) {
    return tagPage(category, page);
  }
  let items = [];
  let error = null;
  try {
    const result = appCatalog(category);
    items = result.items;
    if (result.failures !== "") {
      error = new Error(result.failures);
    }
  } catch (thrown) {
    error = thrown;
  }
  const state = currentState();
  let hasMore = catalogHasMore(state);
  if (category !== "") {
    const cursor = state.feeds["category:" + category];
    hasMore = !(cursor && cursor.exhausted);
  }
  if (items.length === 0 && error !== null && (category === "" || category === "short_play")) {
    const web = fetchWebCategory("real-drama?page=" + page, "真人剧");
    return { items: web.items, hasMore: page < web.pages };
  }
  if (error !== null && items.length === 0) {
    throw error;
  }
  return { items, hasMore, warning: error === null ? "" : message(error) };
}

function fetchWebCategory(route, category) {
  const body = fetchSiteText(siteBaseUrl + "/category/" + route);
  const page = routerLoaderMap(parseRouterData(body), "category_page", "category_$");
  if (page === null || page.isSuccess === false) {
    throw new Error("红果分类数据不可用，可能是页面结构或访问权限变化");
  }
  const items = anyList(page.recommendList).map((item) => dramaFromRow(item, category)).filter((drama) => drama !== null);
  const pages = parseInteger(mapString(nested(page, "pagination"), "totalPages"));
  return { items, pages: Number.isNaN(pages) ? 0 : pages };
}

function catalogPayload(scene, genre, offset, sessionId, sort, filterIds) {
  return {
    req_scene: scene, offset, limit: 54, req_type: "only_content", need_selector_panel: false,
    client_req_type: offset > 0 ? 2 : 3, session_id: sessionId, filter_ids: filterIds,
    select_items: {
      genre: [genre], sort, gender: [], category_dim_theme: [], category_dim_role: [], category_dim_epoch: [],
      online_time: [], creation_status: [],
    },
  };
}

function appCatalog(category) {
  let selected = genres;
  if (category !== "") {
    selected = genres.filter((genre) => genre.key === category);
    if (selected.length === 0) {
      throw new Error("红果分类无效");
    }
  }
  const feedKey = (key) => (category !== "" ? "category:" + key : key);
  const context = host.catalogContext();
  const state = currentState();
  let pageLimit = host.maxPages();
  if (pageLimit < 1) {
    pageLimit = defaultMaxPages;
  }
  pageLimit = Math.min(pageLimit, 200);
  const headLimit = Math.min(pageLimit, 3);
  if (!context.background) {
    pageLimit = Math.min(pageLimit, Math.max(1, Math.floor(3 / selected.length)));
  }
  const roundLimit = Math.max(pageLimit, headLimit);
  const scans = selected.map((genre) => {
    const cursor = Object.assign(emptyCursor(), state.feeds[feedKey(genre.key)] || {});
    if (!context.more && cursor.initialized) {
      return { cursor: emptyCursor(), tail: cursor, head: true, done: false, pages: 0 };
    }
    return { cursor, tail: emptyCursor(), head: false, done: cursor.exhausted, pages: 0 };
  });
  const seen = new Map();
  let dramas = [];
  const failures = [];
  for (let round = 0; round < roundLimit; round++) {
    let active = false;
    selected.forEach((genre, index) => {
      const scan = scans[index];
      if (scan.done || (!scan.head && scan.pages >= pageLimit)) {
        return;
      }
      active = true;
      const cursor = Object.assign({}, scan.cursor);
      const age = Date.now() - parseTime(cursor.updatedAt);
      if (!(age >= 0 && age <= 30 * minuteMs)) {
        cursor.sessionId = "";
      }
      const payload = catalogPayload(genre.scene, genre.key, cursor.offset, cursor.sessionId, ["online_time"], "");
      let items = [];
      let nextCursor = null;
      let pageError = null;
      let newItems = 0;
      for (let attempt = 0; attempt < 2; attempt++) {
        let result = null;
        let error = null;
        try {
          result = appRequest("POST", paths.landpage, null, payload);
        } catch (thrown) {
          error = thrown;
        }
        const retryable = error === null || cursor.sessionId !== "";
        items = [];
        if (error === null) {
          const parsed = parseCatalogPage(result, cursor, genre.name);
          items = parsed.items;
          nextCursor = parsed.cursor;
          error = parsed.error;
        }
        newItems = 0;
        for (const drama of items) {
          if (!host.isKnown(drama.id)) {
            newItems++;
          }
          if (seen.has(drama.id)) {
            const position = seen.get(drama.id);
            dramas[position] = mergeDramaMetadata(drama, dramas[position]);
          } else {
            seen.set(drama.id, dramas.length);
            dramas.push(drama);
          }
        }
        pageError = error;
        if (error === null) {
          break;
        }
        host.reportProgress(items);
        if (attempt > 0 || !retryable || error.backoff) {
          break;
        }
        payload.session_id = "";
      }
      if (pageError !== null) {
        failures.push(genre.name + ": " + message(pageError));
        scan.done = true;
        return;
      }
      scan.pages++;
      scan.cursor = nextCursor;
      scan.done = nextCursor.exhausted;
      let checkpoint = nextCursor;
      if (scan.head && newItems === 0 && !nextCursor.exhausted) {
        scan.done = true;
        if (scan.tail.exhausted || scan.tail.offset >= nextCursor.offset) {
          checkpoint = scan.tail;
        }
      }
      if (scan.head && (scan.done || scan.pages >= headLimit)) {
        scan.done = true;
      }
      updateState((saved) => {
        saved.feeds[feedKey(genre.key)] = checkpoint;
      });
      host.reportProgress(items);
    });
    if (!active) {
      break;
    }
  }
  dramas = stableSort(dramas, (left, right) => displayTitle(left) < displayTitle(right));
  return { items: dramas, failures: failures.join("\n") };
}

function parseCatalogPage(result, cursor, category) {
  const data = nested(result, "data");
  const rows = data.video_data;
  if (!Array.isArray(rows)) {
    return { items: [], cursor, error: new Error("App 分类数据格式异常") };
  }
  const items = [];
  const ids = [];
  for (const row of rows) {
    const drama = dramaFromRow(row, category);
    if (drama !== null) {
      items.push(drama);
      if (!ids.includes(drama.id)) {
        ids.push(drama.id);
      }
    }
  }
  const fail = (text) => ({ items, cursor, error: new Error(text) });
  if (rows.length > 0 && items.length === 0) {
    return fail("App 分类未返回可识别的剧集");
  }
  let next = parseInteger(mapString(data, "next_offset"));
  const hasMore = data.has_more;
  if (typeof hasMore !== "boolean" || (hasMore && Number.isNaN(next))) {
    return fail("App 分页标记无效，已保留上次位置");
  }
  if (Number.isNaN(next)) {
    next = cursor.offset + rows.length;
  }
  let lastId = "";
  let signature = "";
  if (items.length > 0) {
    lastId = items[items.length - 1].id;
    signature = host.hexEncode(host.sha256(ids.slice().sort().join("\n")));
  }
  if (hasMore && (items.length === 0 || next <= cursor.offset || next > 1000000 || signature === cursor.pageSignature)) {
    return fail("App 分页未前进，已保留上次位置");
  }
  if (!hasMore && (next < cursor.offset || next > 1000000)) {
    next = cursor.offset;
  }
  const session = mapString(data, "session_id");
  if (session.length > 4096 || /[\r\n\x00]/.test(session)) {
    return fail("App 分页会话无效，已保留上次位置");
  }
  const updated = Object.assign({}, cursor, {
    exhausted: !hasMore, initialized: true, offset: next, sessionId: session, lastId, pageSignature: signature,
    updatedAt: new Date().toISOString(),
  });
  return { items, cursor: updated, error: null };
}

function tagQuery(offset, session) {
  const query = {
    genre_type: "130", query_gender: "1", category_type: "5", page_version: "2", source: "detail",
    limit: String(tagPageSize), offset: String(offset), client_req_type: offset > 0 ? "2" : "3",
  };
  if (session !== "") {
    query.session_id = session;
  }
  return query;
}

// 站点把题材分成若干 selector 行（row_name = 热门/情节/主题/背景/角色），
// 每行都是一组可点筛选，正好用作发现页的二级分组，不自己编分组名。
function fetchTagCategories() {
  const query = Object.assign(tagQuery(0, ""), {
    category_id: tagPanelCategory, selected_item_from_front_page: tagPanelCategory,
    is_merged_landing_page: "true", category_new_page_715: "1",
  });
  const result = appRequest("GET", paths.tagLanding, query, null);
  const found = [];
  const seen = new Set();
  for (const row of anyList(nested(result, "data", "selector").rows)) {
    if (mapString(row, "type") !== "dialog_bottom") {
      continue;
    }
    const group = mapString(row, "row_name");
    for (const item of anyList(isRecord(row) ? row.items : null)) {
      const id = tagPrefix + mapString(item, "selector_item_id");
      const name = mapString(item, "show_name");
      if (name === "" || seen.has(id) || !tagPattern.test(id)) {
        continue;
      }
      seen.add(id);
      found.push(group === "" ? { id, name } : { id, name, group });
    }
  }
  if (found.length === 0) {
    throw new Error("红果题材列表为空");
  }
  return found;
}

function tagPage(category, page) {
  let cursor = cacheRead("tagCursor:" + category) || { page: 0, offset: 0, session: "" };
  if (cursor.page !== page - 1) {
    cursor = { page: page - 1, offset: (page - 1) * tagPageSize, session: "" };
  }
  const query = Object.assign(tagQuery(cursor.offset, cursor.session), {
    category_id: "0", selected_items: category.slice(tagPrefix.length), selected_order: "new_sort_hot",
  });
  const result = appRequest("GET", paths.tagLanding, query, null);
  const data = nested(result, "data");
  const rows = anyList(data.video_info);
  const dramas = rows.map((row) => dramaFromRow(row, "真人剧")).filter((drama) => drama !== null);
  if (rows.length > 0 && dramas.length === 0) {
    throw new Error("红果题材未返回可识别的剧集");
  }
  let more = data.has_more === true;
  let next = parseInteger(mapString(data, "offset"));
  if (Number.isNaN(next) || next <= cursor.offset) {
    next = cursor.offset + rows.length;
    more = more && rows.length > 0;
  }
  cacheWrite("tagCursor:" + category, { page, offset: next, session: mapString(data, "session_id") }, 30 * minuteMs);
  return { items: dramas, hasMore: more };
}

function chapterOf(seriesId, videoId, index) {
  return {
    id: host.chapterId(seriesId, videoId), source: host.source, title: "第" + index + "集",
    videoUrl: cencScheme + videoId, currentEpisode: index,
  };
}

function parseAppDetail(result, seriesId) {
  const detail = nested(result, "data", "video_data");
  if (mapString(detail, "series_id_str", "series_id") !== seriesId) {
    throw new Error("红果 App 未返回所请求的剧集");
  }
  const drama = dramaFromRow(detail, "短剧");
  const seenVideos = new Set();
  const seenEpisodes = new Set();
  let chapters = [];
  for (const video of anyList(detail.video_list)) {
    const videoId = mapString(video, "vid");
    const index = parseInteger(mapString(video, "vid_index"));
    if (Number.isNaN(index) || index < 1 || !numericId(videoId)) {
      throw new Error("红果 App 分集编号或视频 ID 无效");
    }
    const identifier = mapString(video, "series_id");
    if (identifier !== "" && identifier !== seriesId) {
      throw new Error("红果 App 返回了其他剧集的分集");
    }
    if (seenVideos.has(videoId) || seenEpisodes.has(index)) {
      throw new Error("红果 App 返回了重复分集");
    }
    seenVideos.add(videoId);
    seenEpisodes.add(index);
    const chapter = chapterOf(seriesId, videoId, index);
    if (typeof video.vertical === "boolean") {
      chapter.vertical = video.vertical;
    }
    chapters.push(chapter);
  }
  chapters = stableSort(chapters, (left, right) => left.currentEpisode < right.currentEpisode);
  const total = parseInteger(mapString(detail, "episode_cnt"));
  if (chapters.length === 0 || total > chapters.length) {
    throw new Error("红果 App 未返回完整分集，已尝试其他详情入口");
  }
  chapters.forEach((chapter, index) => {
    if (chapter.currentEpisode !== index + 1) {
      throw new Error("红果 App 分集列表不连续");
    }
  });
  return { drama, chapters };
}

function appDetail(seriesId) {
  if (!numericId(seriesId)) {
    throw new Error("红果剧集 ID 无效");
  }
  const cached = cacheRead("detail:" + seriesId);
  if (cached !== null) {
    return cached;
  }
  const result = appRequest("POST", paths.videoDetail, null, { series_id: seriesId });
  const entry = parseAppDetail(result, seriesId);
  cacheWrite("detail:" + seriesId, entry, 5 * minuteMs);
  return entry;
}

function webChapters(sourceId) {
  const body = fetchSiteText(siteBaseUrl + "/detail?series_id=" + queryEscape(sourceId));
  const page = routerLoaderMap(parseRouterData(body), "detail_page", "detail_");
  const detail = nested(page, "seriesDetail");
  if (isEmptyRecord(detail)) {
    throw new Error("hongguo detail is empty");
  }
  const title = firstNonEmpty(mapString(detail, "series_name", "series_title", "name"), sourceId);
  const chapters = [];
  anyList(detail.vid_list).forEach((value, index) => {
    const videoId = value === null || value === undefined ? "" : String(value).trim();
    if (videoId !== "") {
      chapters.push(chapterOf(sourceId, videoId, index + 1));
    }
  });
  if (chapters.length === 0) {
    throw new Error("红果详情没有返回剧集 ID");
  }
  return { title, chapters };
}

function detail(sourceId) {
  if (sourceId.startsWith(bookPrefix)) {
    return audioDetail(sourceId.slice(bookPrefix.length));
  }
  const trimmed = sourceId.trim();
  const seriesId = trimmed.startsWith(legacySeriesPrefix) ? trimmed.slice(legacySeriesPrefix.length) : trimmed;
  if (seriesId === "") {
    throw new Error("empty hongguo sourceID");
  }
  let title;
  let chapters;
  try {
    const entry = appDetail(seriesId);
    title = displayTitle(entry.drama || {});
    chapters = entry.chapters;
  } catch (appError) {
    try {
      const web = webChapters(seriesId);
      title = web.title;
      chapters = web.chapters;
    } catch (webError) {
      throw new Error("App 详情失败: " + message(appError) + "；网页详情失败: " + message(webError));
    }
  }
  let drama = { id: host.dramaId(sourceId), title, source: host.source };
  const fresh = cacheRead("detail:" + splitDramaId(drama.id)[1]);
  if (fresh !== null && fresh.drama) {
    drama = mergeDramaMetadata(fresh.drama, drama);
  }
  return { drama, chapters };
}

function resolveMedia(task) {
  const chapter = task.chapter;
  if (chapter.videoUrl.startsWith(audioScheme)) {
    return resolveAudioMedia(task);
  }
  if (chapter.videoUrl.startsWith(cencScheme)) {
    return resolveVideoMedia(task);
  }
  return host.finishMedia({ url: chapter.videoUrl, referer: firstNonEmpty(chapter.referer, siteBaseUrl + "/") });
}

function resolveVideoMedia(task) {
  const [source, seriesId] = splitDramaId(task.dramaId);
  if (source !== host.source || seriesId === "") {
    throw new Error("红果章节缺少剧 ID，请刷新剧库后重新加入队列");
  }
  const videoId = task.chapter.videoUrl.slice(cencScheme.length);
  if (!numericId(videoId) || !numericId(seriesId)) {
    throw new Error("红果章节 ID 无效，请重新获取章节");
  }
  let nativeError;
  try {
    return appMedia(videoId);
  } catch (error) {
    nativeError = error;
  }
  try {
    return webMedia(seriesId, videoId);
  } catch (pageError) {
    throw new Error("红果 App 取流失败：" + message(nativeError) + "；网页取流失败：" + message(pageError));
  }
}

function appMedia(videoId) {
  if (!numericId(videoId)) {
    throw new Error("红果视频 ID 无效");
  }
  let lastError;
  for (const helper of [false, true]) {
    try {
      return fetchAppMedia(videoId, helper);
    } catch (error) {
      if (!error.noCompatibleMedia) {
        throw error;
      }
      lastError = error;
    }
  }
  const [rejected] = deviceOf(currentState(), true);
  try {
    ensureDevice(true, rejected);
  } catch (rotateError) {
    throw new Error(message(lastError) + "；更换辅助设备也没有成功：" + message(rotateError));
  }
  return fetchAppMedia(videoId, true);
}

function fetchAppMedia(videoId, helper) {
  let tabError;
  try {
    return fetchTabMedia(videoId, helper);
  } catch (error) {
    if (error.noCompatibleMedia) {
      throw error;
    }
    tabError = error;
  }
  try {
    return fetchPlayerMedia(videoId, helper);
  } catch (error) {
    if (error.noCompatibleMedia) {
      throw error;
    }
    throw new Error(message(tabError) + "；播放器接口：" + message(error));
  }
}

function fetchTabMedia(videoId, helper) {
  const query = {
    video_id: videoId, video_id_type: "0", device_level: "1", need_all_video_definition: "1", need_mp4_align: "0",
    use_os_player: "0", video_platform: "1024", source: "0", from_video_id: "",
  };
  const result = appRequest("GET", paths.videoTab, query, null, { helper });
  const root = nested(result, "data");
  const data = nested(nested(root, "video_model_data"), videoId);
  if (isEmptyRecord(data)) {
    throw new Error("红果 App 未返回所请求的分集播放信息");
  }
  return mediaFromModel(appVideoModel(data));
}

function fetchPlayerMedia(videoId, helper) {
  const payload = {
    biz_param: {
      detail_page_version: 0, device_level: 1, disable_digg_stat: false, disable_video_relate_book: false,
      need_all_video_definition: true, need_mp4_align: false, use_os_player: false, use_server_dns: false, video_platform: 1024,
    },
    video_id: videoId, video_id_type: "0", dr_scene: "player",
  };
  const result = appRequest("POST", paths.videoModel, null, payload, { helper });
  const entries = nested(result, "data");
  // 新版接口直接把播放信息放在 data 里；旧版是以 videoId / "1004" 为键的字典
  const directModel = isRecord(entries.video_model) || typeof entries.video_model === "string" || anyList(entries.video_list).length > 0;
  const data = directModel
    ? entries
    : nested(isRecord(entries["1004"]) ? entries["1004"] : entries, videoId);
  if (isEmptyRecord(data)) {
    throw new Error("红果 App 未返回所请求的分集播放信息");
  }
  return mediaFromModel(appVideoModel(data));
}

function mediaFromModel(model) {
  try {
    return selectAppMedia(model);
  } catch (error) {
    if (!error.noCompatibleMedia) {
      throw error;
    }
    return fallbackMedia(model, error);
  }
}

function appVideoModel(data) {
  let model = isRecord(data.video_model) ? data.video_model : null;
  if (typeof data.video_model === "string" && data.video_model !== "") {
    let encoded = data.video_model;
    // 站点有时直接给 JSON 文本，有时给 base64(JSON)。只有解出来确实是 JSON 才替换，
    // 否则 base64 解码会把 "{...}" 解成乱码，后面就报「播放信息格式异常」。
    const decoded = decodeBase64Text(encoded);
    if (decoded !== null && /^[\s]*[\[{]/.test(decoded)) {
      encoded = decoded;
    }
    try {
      model = parseJson(encoded);
    } catch (error) {
      model = undefined;
    }
    if (!isRecord(model) && model !== null) {
      throw new Error("红果 App 播放信息格式异常");
    }
  }
  if (isEmptyRecord(model) && anyList(data.video_list).length > 0) {
    model = { video_list: data.video_list, video_duration: data.video_duration, duration: data.duration };
  }
  return model || {};
}

function selectAppMedia(model) {
  let variants = anyList(model.video_list);
  if (isRecord(model.video_list) && variants.length === 0) {
    variants = Object.keys(model.video_list).sort().map((key) => model.video_list[key]);
  }
  const duration = parseNumber(mapString(model, "video_duration", "duration"));
  const durationMs = Number.isFinite(duration) ? Math.trunc(duration * secondMs) : 0;
  let keyError = null;
  let unsupported = 0;
  let unaddressed = 0;
  let choices = [];
  for (const variant of variants) {
    const meta = nested(variant, "video_meta");
    const codec = mapString(meta, "codec_type").toLowerCase();
    if (codec === "bytevc2" || mapString(variant, "gear_des_key").toLowerCase().includes("bytevc2")) {
      unsupported++;
      continue;
    }
    const addresses = mediaAddresses(variant);
    if (addresses.length === 0) {
      unaddressed++;
      continue;
    }
    const media = { referer: mediaReferer, durationMs };
    const encryption = nested(variant, "encrypt_info");
    const spade = mapString(encryption, "spade_a");
    if (spade !== "" || encryption.encrypt === true || mapString(encryption, "encryption_method") === "cenc-aes-ctr") {
      try {
        media.cencKey = contentKey(spade);
      } catch (error) {
        keyError = error;
        continue;
      }
    }
    let height = parseInteger(mapString(meta, "vheight"));
    if (Number.isNaN(height)) {
      height = 0;
    }
    const definitionMatch = mapString(meta, "definition").match(/[0-9]+/);
    const definition = definitionMatch ? parseInteger(definitionMatch[0]) : NaN;
    const width = parseInteger(mapString(meta, "vwidth"));
    if (definition > 0) {
      height = definition;
    } else if (width > 0 && (height === 0 || width < height)) {
      height = width;
    }
    media.quality = height;
    const score = height * 10 + (codec === "h264" || codec === "avc1" ? 1 : 0);
    for (const address of addresses) {
      choices.push({ media: Object.assign({}, media, { url: address }), score });
    }
  }
  if (choices.length > 0) {
    choices = stableSort(choices, (left, right) => left.score > right.score);
    // 同一清晰度有多个 CDN 镜像（例如 v5-xxx / v26-xxx），只留第一条，
    // 避免清晰度菜单里出现两个 1080P；多线路交给宿主按线路失败回退。
    const picked = [];
    const usedQuality = {};
    for (const choice of choices) {
      const quality = Number(choice.media.quality) || 0;
      if (usedQuality[quality]) continue;
      usedQuality[quality] = true;
      picked.push(Object.assign({}, choice.media, { qualityLabel: qualityLabelOf(quality) }));
    }
    return Object.assign({}, picked[0], { variants: picked });
  }
  if (keyError !== null) {
    throw new Error("红果 App 媒体密钥不可用: " + message(keyError));
  }
  const noMedia = (detail) => failure("红果 App 未返回兼容的媒体：" + detail, { noCompatibleMedia: true });
  if (variants.length === 0) {
    throw noMedia("没有返回任何线路");
  }
  if (unsupported === 0) {
    throw noMedia("返回的线路都没有播放地址");
  }
  if (unaddressed === 0) {
    throw noMedia("已跳过不支持的编码");
  }
  throw noMedia("已跳过不支持的编码，其余线路没有播放地址");
}

function qualityLabelOf(quality) {
  const height = Number(quality) || 0;
  return height > 0 ? height + "P" : "";
}

function decodePlayUrl(encoded, seed) {
  if (encoded === "" || seed === "") {
    return encoded;
  }
  let key;
  let raw;
  try {
    key = host.base64Decode(seed);
    raw = host.base64Decode(encoded);
  } catch (error) {
    return encoded;
  }
  if (raw.length < 20 || raw[0] !== 0xa8 || raw[1] !== 0x00 || (raw.length - playUrlHeaderSize) % 16 !== 0) {
    return encoded;
  }
  if (typeof host.sha512 !== "function") {
    throw new Error("红果备用线路需要更新 App");
  }
  for (const salt of playUrlSalts) {
    const address = decryptPlayUrl(raw, key, salt);
    if (address !== "") {
      return address;
    }
  }
  throw failure("红果备用线路编码版本 " + (raw[2] | (raw[3] << 8)) + " 暂不支持", { unsupportedPlayUrl: true });
}

function decryptPlayUrl(raw, seed, salt) {
  try {
    const digest = host.sha512(concatBytes(host.sha512(seed), host.hexDecode(salt)));
    const plain = host.aesCbcDecrypt(digest.subarray(0, 16), digest.subarray(16, 32), raw.subarray(playUrlHeaderSize));
    const pad = plain[plain.length - 1];
    if (pad < 1 || pad > 16 || pad > plain.length) {
      return "";
    }
    for (let index = plain.length - pad; index < plain.length; index++) {
      if (plain[index] !== pad) {
        return "";
      }
    }
    const address = host.utf8Decode(plain.subarray(0, plain.length - pad));
    return playUrlPattern.test(address) ? address : "";
  } catch (error) {
    return "";
  }
}

function fallbackEntries(data) {
  const list = data.video_list;
  if (Array.isArray(list)) {
    return list;
  }
  if (isRecord(list)) {
    return Object.keys(list).map((key) => list[key]);
  }
  return [];
}

function fallbackVariants(data) {
  const seed = mapString(data, "key_seed");
  const variants = [];
  let versionError = null;
  let decoded = 0;
  for (const entry of fallbackEntries(data)) {
    if (!isRecord(entry)) {
      continue;
    }
    const variant = {
      gear_des_key: mapString(entry, "gear_des_key"),
      video_meta: {
        codec_type: mapString(entry, "codec_type"),
        definition: mapString(entry, "definition"),
        vwidth: mapString(entry, "vwidth"),
        vheight: mapString(entry, "vheight"),
      },
    };
    for (const key of ["main_url", "backup_url_1", "backup_url_2"]) {
      let address;
      try {
        address = decodePlayUrl(mapString(entry, key), seed);
      } catch (error) {
        if (!error.unsupportedPlayUrl) {
          throw error;
        }
        versionError = error;
        continue;
      }
      if (address !== "") {
        variant[key] = address;
        decoded++;
      }
    }
    const spade = mapString(entry, "spade_a");
    const method = mapString(entry, "encryption_method");
    if (spade !== "" || method !== "" || entry.encrypt === true) {
      variant.encrypt_info = { spade_a: spade, encryption_method: method, encrypt: entry.encrypt === true };
    }
    variants.push(variant);
  }
  if (versionError !== null && decoded === 0) {
    throw versionError;
  }
  return variants;
}

function fetchFallbackPlay(endpoint, codecType) {
  const pattern = /([?&])codec_type=[^&]*/;
  const address = pattern.test(endpoint)
    ? endpoint.replace(pattern, "$1codec_type=" + codecType)
    : endpoint + (endpoint.includes("?") ? "&" : "?") + "codec_type=" + codecType;
  let response;
  try {
    response = host.fetch({
      method: "GET", url: address, limit: responseLimit, timeoutMs: appRequestTimeoutMs,
      followRedirects: true, anyStatus: true,
      headers: { "User-Agent": playbackUserAgent, Accept: "application/json" },
    });
  } catch (error) {
    throw new Error("红果备用线路请求失败：" + message(error));
  }
  if (response.status !== 200) {
    throw new Error("红果备用线路 HTTP " + response.status);
  }
  let result;
  try {
    result = parseJson(response.body);
  } catch (error) {
    result = null;
  }
  const data = nested(result, "video_info", "data");
  if (isEmptyRecord(data)) {
    throw new Error("红果备用线路未返回有效数据");
  }
  return data;
}

function fallbackMedia(model, original) {
  const endpoint = mapString(nested(model, "fallback_api"), "fallback_api");
  if (endpoint === "") {
    throw original;
  }
  let lastError = null;
  for (const codecType of fallbackCodecTypes) {
    try {
      const data = fetchFallbackPlay(endpoint, codecType);
      return selectAppMedia({ video_list: fallbackVariants(data), video_duration: mapString(data, "video_duration") });
    } catch (error) {
      if (!error.noCompatibleMedia) {
        throw new Error(message(original) + "；备用线路：" + message(error));
      }
      lastError = error;
    }
  }
  throw failure(message(original) + "；备用线路：" + message(lastError), { noCompatibleMedia: true });
}

function webMedia(seriesId, videoId) {
  const body = fetchSiteText(siteBaseUrl + "/player/" + encodeURIComponent(seriesId) + "/" + encodeURIComponent(videoId));
  const page = routerLoaderMap(parseRouterData(body), "player_", "player_page");
  if (mapString(page, "vid") !== videoId || mapString(page, "series_id") !== seriesId) {
    throw new Error("红果未返回所请求的剧集，可能仅允许网页试看；请在站点确认该集的访问权限");
  }
  const info = nested(page, "video_player_info");
  const addresses = mediaAddresses(info);
  if (addresses.length === 0) {
    throw new Error("红果该集未提供公开播放地址，可能需要登录或 App 授权；不会将试看集冒充该集下载");
  }
  const duration = parseNumber(mapString(info, "duration"));
  const durationMs = Number.isFinite(duration) ? Math.trunc(duration * secondMs) : 0;
  const referer = siteBaseUrl + "/";
  return {
    url: addresses[0], referer, durationMs,
    variants: addresses.map((address) => ({ url: address, referer, durationMs })),
  };
}

function fetchSuggestionRecords(query, count, deadline) {
  const timeout = Math.min(suggestionTimeoutMs, remainingMs(deadline));
  if (timeout <= 0) {
    throw timeoutError();
  }
  let response;
  try {
    response = host.fetch({
      method: "GET",
      url: siteBaseUrl + "/incent_resource/suggestion?" + encodeQuery({ app_id: "8662", query, count: String(count) }),
      limit: 256 * 1024, timeoutMs: timeout, followRedirects: true,
      headers: { "User-Agent": webUserAgent, Referer: siteBaseUrl + "/", Accept: "application/json", "Accept-Language": "zh-CN,zh;q=0.9" },
    });
  } catch (error) {
    if (error.oversized) {
      throw new Error("红果搜索联想响应过大");
    }
    throw error;
  }
  let result;
  try {
    result = parseJson(response.body);
  } catch (error) {
    result = null;
  }
  if (!isRecord(result)) {
    throw new Error("红果搜索联想未返回有效数据");
  }
  const items = Array.isArray(result.suggest_list) ? result.suggest_list : nested(result, "data").suggest_list;
  if (!Array.isArray(items)) {
    throw new Error("红果搜索联想未返回有效数据");
  }
  return items.filter(isRecord);
}

function fetchSearchNames(keyword, deadline) {
  const dramas = [];
  for (const record of fetchSuggestionRecords(keyword, searchNameCount, deadline)) {
    const videoData = isRecord(record.video_data) ? record.video_data : null;
    if (record.word_type !== "short_play_name" || !numericId(mapString(videoData, "series_id_str", "series_id"))) {
      continue;
    }
    const drama = dramaFromRow({ video_data: videoData, name: record.name, keyword: record.keyword }, "短剧");
    if (drama !== null && displayTitle(drama) !== drama.sourceId) {
      dramas.push(drama);
    }
  }
  return dramas;
}

function fetchSearchPage(keyword, page, deadline) {
  const offset = String((page - 1) * searchPageSize);
  const query = { query: keyword, offset, count: String(searchPageSize), tab_type: searchSeriesTab };
  if (page > 1) {
    query.passback = offset;
    const searchId = host.cacheGet("searchId:" + keyword);
    if (searchId !== null) {
      query.search_id = searchId;
    }
  }
  const result = appRequest("GET", paths.searchTab, query, null, { deadline });
  let tab = null;
  for (const item of anyList(result.search_tabs)) {
    if (mapString(item, "tab_type") === searchSeriesTab) {
      tab = item;
    }
  }
  if (tab === null) {
    throw new Error("红果搜索未返回有效结果");
  }
  const searchId = mapString(tab, "search_id");
  if (page === 1 && searchId !== "") {
    host.cacheSet("searchId:" + keyword, searchId, 30 * minuteMs);
  }
  const cells = anyList(tab.data);
  const items = [];
  const seen = new Set();
  for (const cell of cells) {
    for (const video of anyList(isRecord(cell) ? cell.video_data : null)) {
      const drama = dramaFromRow({ video_data: video }, "短剧");
      if (drama !== null && !seen.has(drama.id)) {
        seen.add(drama.id);
        items.push(drama);
      }
    }
  }
  if (cells.length > 0 && items.length === 0) {
    throw new Error("红果搜索结果中没有可识别的剧集");
  }
  return { items, hasMore: tab.has_more === true };
}

function mergeSearchDramas(dramas, batch) {
  const positions = new Map();
  dramas.forEach((drama, index) => positions.set(drama.id, index));
  for (const drama of batch) {
    if (!drama.id) {
      continue;
    }
    if (positions.has(drama.id)) {
      const index = positions.get(drama.id);
      dramas[index] = mergeDramaMetadata(dramas[index], drama);
    } else {
      positions.set(drama.id, dramas.length);
      dramas.push(drama);
    }
  }
  return dramas;
}

function titleSearchRank(title, query) {
  const words = query.normalize("NFKC").split(/[\s\p{P}]+/u).filter((word) => word !== "");
  query = searchText(query);
  title = searchText(title);
  if (title === query) {
    return 0;
  }
  if (title.startsWith(query)) {
    return 1;
  }
  if (title.includes(query)) {
    return 2;
  }
  const matches = words.filter((word) => title.includes(searchText(word))).length;
  return words.length > 0 && matches === words.length ? 3 : 4;
}

function parseSeason(title) {
  title = title.trim().normalize("NFKC");
  const match = seasonSuffixPattern.exec(title);
  if (!match) {
    return null;
  }
  const base = title.slice(0, match.index).replace(/[\s\p{P}]+$/u, "");
  const label = match[1];
  const unit = match[2];
  let number;
  if (/^[0-9]+$/.test(label)) {
    number = parseInt(label, 10);
  } else {
    const digits = { 零: 0, 〇: 0, 一: 1, 二: 2, 两: 2, 兩: 2, 三: 3, 四: 4, 五: 5, 六: 6, 七: 7, 八: 8, 九: 9 };
    number = 0;
    if (!/[十百]/.test(label)) {
      for (const character of label) {
        if (!(character in digits)) {
          return null;
        }
        number = number * 10 + digits[character];
        if (number > seasonLimit) {
          return null;
        }
      }
    } else {
      let digit = 0;
      let previous = 1000;
      for (const character of label) {
        if (character in digits) {
          digit = digit * 10 + digits[character];
          continue;
        }
        const value = character === "百" ? 100 : 10;
        if (value >= previous || digit > 9) {
          return null;
        }
        number += Math.max(digit, 1) * value;
        digit = 0;
        previous = value;
      }
      number += digit;
    }
  }
  if (base === "" || number < 1 || number > seasonLimit) {
    return null;
  }
  return { base, number, unit, label };
}

function chineseSeason(number) {
  const digits = Array.from("零一二三四五六七八九");
  if (number < 10) {
    return digits[number];
  }
  if (number < 100) {
    let prefix = number >= 20 ? digits[Math.floor(number / 10)] : "";
    prefix += "十";
    if (number % 10 !== 0) {
      prefix += digits[number % 10];
    }
    return prefix;
  }
  let prefix = digits[Math.floor(number / 100)] + "百";
  const rest = number % 100;
  if (rest === 0) {
    return prefix;
  }
  if (rest < 10) {
    prefix += "零";
  } else if (rest < 20) {
    prefix += "一";
  }
  return prefix + chineseSeason(rest);
}

function addToSeries(series, drama) {
  const parsed = parseSeason(displayTitle(drama));
  let season = parsed === null ? 0 : parsed.number;
  if (season === 0 && searchText(displayTitle(drama)) === series.key) {
    season = 1;
  } else if (season === 0 || parsed.unit !== series.unit || searchText(parsed.base) !== series.key) {
    return false;
  }
  series.known.add(season);
  series.maximum = Math.max(series.maximum, season);
  if (parsed !== null && parsed.label !== "") {
    series.labels.set(season, parsed.label);
  }
  return true;
}

function seriesGroups(keyword, dramas) {
  if (parseSeason(keyword) !== null) {
    return [];
  }
  const query = searchText(keyword);
  const groups = [];
  const byKey = new Map();
  for (const drama of dramas) {
    const parsed = parseSeason(displayTitle(drama));
    if (parsed === null) {
      continue;
    }
    const key = searchText(parsed.base);
    if (!key.includes(query)) {
      continue;
    }
    const groupKey = key + ":" + parsed.unit;
    if (!byKey.has(groupKey)) {
      const series = { title: parsed.base, key, unit: parsed.unit, maximum: 0, known: new Set(), labels: new Map() };
      byKey.set(groupKey, series);
      groups.push(series);
    }
  }
  let incomplete = [];
  for (const group of groups) {
    for (const drama of dramas) {
      addToSeries(group, drama);
    }
    if (group.known.size >= 2 && group.known.size < group.maximum) {
      incomplete.push(group);
    }
  }
  incomplete = stableSort(incomplete, (left, right) => {
    const leftRank = titleSearchRank(left.title, query);
    const rightRank = titleSearchRank(right.title, query);
    return leftRank !== rightRank ? leftRank < rightRank : left.known.size > right.known.size;
  });
  return incomplete;
}

function nextSeriesQuery(series, attempted) {
  for (let season = 1; season <= series.maximum; season++) {
    if (series.known.has(season)) {
      continue;
    }
    let nearest = 0;
    let distance = seasonLimit + 1;
    for (let known = 1; known <= series.maximum; known++) {
      const delta = Math.abs(known - season);
      if (series.labels.get(known) && delta < distance) {
        nearest = known;
        distance = delta;
      }
    }
    let labels = [chineseSeason(season), String(season)];
    if (/^[+-]?\d+$/.test(series.labels.get(nearest) || "")) {
      labels = [labels[1], labels[0]];
    }
    const queries = season === 1 ? [series.title] : [];
    for (const label of labels) {
      queries.push(series.title + "第" + label + series.unit);
    }
    for (const query of queries) {
      let valid = true;
      try {
        searchKeyword(query);
      } catch (error) {
        valid = false;
      }
      if (valid && !attempted.has(query)) {
        return query;
      }
    }
  }
  return "";
}

function completeSearchSeasons(keyword, entry, deadline) {
  const groups = seriesGroups(keyword, entry.items);
  if (groups.length === 0) {
    return false;
  }
  const budget = Math.min(searchSeasonTimeoutMs, remainingMs(deadline) - 100);
  if (budget <= 0) {
    return true;
  }
  const seasonDeadline = Date.now() + budget;
  const attempted = new Set([keyword]);
  let requests = 0;
  for (const group of groups) {
    while (requests < searchSeasonQueries) {
      const query = nextSeriesQuery(group, attempted);
      if (query === "") {
        break;
      }
      attempted.add(query);
      requests++;
      let names;
      try {
        names = fetchSearchNames(query, seasonDeadline);
      } catch (error) {
        return true;
      }
      const matches = names.filter((drama) => addToSeries(group, drama));
      if (matches.length > 0) {
        entry.items = mergeSearchDramas(entry.items, matches);
      }
    }
  }
  return groups.some((group) => group.known.size < group.maximum);
}

function fetchVideoSearch(keyword) {
  const deadline = Date.now() + searchTimeoutMs;
  let names = [];
  let namesError = null;
  try {
    names = fetchSearchNames(keyword, deadline);
  } catch (error) {
    namesError = error;
  }
  if (remainingMs(deadline) <= 0) {
    if (names.length > 0) {
      return { items: names, hasMore: false, warning: "搜索已到时限，已保留名称匹配结果，可重试" };
    }
    throw namesError || timeoutError();
  }
  let page = { items: [], hasMore: false };
  let pageError = null;
  try {
    page = fetchSearchPage(keyword, 1, Math.min(deadline, Date.now() + searchPageTimeoutMs));
  } catch (error) {
    pageError = error;
  }
  if ((pageError !== null && namesError !== null) || (page.items.length + names.length === 0 && (pageError !== null || namesError !== null))) {
    throw joinErrors(pageError, namesError);
  }
  const entry = { items: mergeSearchDramas(mergeSearchDramas([], page.items), names), hasMore: page.hasMore, warning: "" };
  const seasonsLimited = completeSearchSeasons(keyword, entry, deadline) || remainingMs(deadline) <= 0;
  entry.items = stableSort(entry.items, (left, right) => {
    const leftTitle = displayTitle(left);
    const rightTitle = displayTitle(right);
    const leftRank = titleSearchRank(leftTitle, keyword);
    const rightRank = titleSearchRank(rightTitle, keyword);
    if (leftRank !== rightRank) {
      return leftRank < rightRank;
    }
    const leftSeason = parseSeason(leftTitle);
    const rightSeason = parseSeason(rightTitle);
    if (leftSeason !== null && rightSeason !== null && leftSeason.unit === rightSeason.unit && searchText(leftSeason.base) === searchText(rightSeason.base)) {
      return leftSeason.number < rightSeason.number;
    }
    return false;
  });
  if (pageError !== null) {
    entry.warning = "红果综合搜索暂不可用，已保留名称匹配结果，可重试";
  } else if (namesError !== null) {
    entry.warning = "红果名称检索暂不可用，结果可能缺少部分剧集，可重试";
  }
  if (seasonsLimited) {
    entry.warning += (entry.warning !== "" ? "；" : "") + "部分季数暂未补齐，已保留当前结果，可重试";
  }
  return entry;
}

function searchVideo(page, keyword) {
  if (page > 1) {
    return Object.assign(fetchSearchPage(keyword, page), { warning: "" });
  }
  const cached = cacheRead("search:" + keyword);
  if (cached !== null) {
    return cached;
  }
  const entry = fetchVideoSearch(keyword);
  if (entry.warning === "") {
    cacheWrite("search:" + keyword, entry, 5 * minuteMs);
  }
  return entry;
}

function search(page, query) {
  page = Math.max(page, 1);
  if (String(query === null || query === undefined ? "" : query).trim() === "") {
    return { items: [], hasMore: false };
  }
  const keyword = searchKeyword(query);
  let audio = null;
  let audioError = null;
  try {
    audio = searchAudio(page, query, Date.now() + audioSearchTimeoutMs);
  } catch (error) {
    audioError = error;
  }
  let video = null;
  let videoError = null;
  try {
    video = searchVideo(page, keyword);
  } catch (error) {
    videoError = error;
  }
  if (video === null && audio === null) {
    throw videoError;
  }
  const warnings = [];
  if (video !== null && video.warning !== "") {
    warnings.push(video.warning);
  }
  if (videoError !== null) {
    warnings.push("红果短剧搜索暂不可用：" + message(videoError));
  }
  if (audioError !== null) {
    warnings.push("红果听书搜索暂不可用：" + message(audioError));
  }
  return {
    items: (video === null ? [] : video.items).concat(audio === null ? [] : audio.items),
    hasMore: (video !== null && video.hasMore) || (audio !== null && audio.hasMore),
    warning: warnings.join("；"),
  };
}

function suggestions(query) {
  const keyword = searchKeyword(query);
  const cached = cacheRead("suggest:" + keyword);
  if (cached !== null) {
    return cached;
  }
  const names = [];
  const seen = new Set();
  for (const item of fetchSuggestionRecords(keyword, suggestionLimit, Date.now() + suggestionTimeoutMs)) {
    let name;
    try {
      name = searchKeyword(typeof item.name === "string" ? item.name : "");
    } catch (error) {
      continue;
    }
    const key = name.toLowerCase();
    if (seen.has(key)) {
      continue;
    }
    seen.add(key);
    names.push(name);
    if (names.length === suggestionLimit) {
      break;
    }
  }
  cacheWrite("suggest:" + keyword, names, 2 * minuteMs);
  return names;
}

function searchScore(dramaId, title) {
  let keyword;
  try {
    keyword = searchKeyword(title);
  } catch (error) {
    return "";
  }
  try {
    const page = fetchSearchPage(keyword, 1, Date.now() + searchPageTimeoutMs);
    const found = page.items.find((drama) => drama.id === dramaId);
    return found ? found.score : "";
  } catch (error) {
    return "";
  }
}

function seasonPackBody(ids, fields) {
  return '{"book_pack_channel":"inner_feed_detail","req_ids":[' + ids.join(",") + '],"req_fields":' + JSON.stringify(fields) + "}";
}

function seasonDrama(sourceId, deadline) {
  let entry;
  try {
    entry = appDetail(sourceId);
  } catch (error) {
    return null;
  }
  const drama = Object.assign({}, entry.drama);
  if (!drama.onlineDate && remainingMs(deadline) > 0) {
    try {
      drama.onlineDate = parseSortDetail(fetchSiteText(siteBaseUrl + "/detail?series_id=" + queryEscape(sourceId)), sourceId).onlineDate;
    } catch (error) {}
  }
  return drama;
}

function seasonPack(ids) {
  let result;
  try {
    result = appRequest("POST", paths.seriesPack, null, seasonPackBody(ids, [
      "series_id", "series_title", "series_cover", "series_intro", "episode_cnt", "series_status", "category_schema", "series_play_cnt", "publish_time",
    ]));
  } catch (error) {
    return {};
  }
  const dramas = {};
  for (const id of ids) {
    const row = nested(result, "data", id);
    const base = nested(row, "base_info");
    if (mapString(base, "series_id") !== id || mapString(base, "series_title") === "") {
      continue;
    }
    const fields = Object.assign({}, base, { series_play_cnt: nested(row, "stat_info").series_play_cnt });
    const drama = dramaFromRow(fields, "短剧");
    if (drama !== null) {
      drama.onlineDate = timestampDate(mapString(base, "publish_time"));
      dramas[id] = drama;
    }
  }
  return dramas;
}

function seasons(sourceId) {
  if (sourceId.startsWith(bookPrefix)) {
    return [];
  }
  if (!numericId(sourceId) || BigInt(sourceId) > 9223372036854775807n) {
    throw new Error("红果剧集 ID 无效");
  }
  const cached = cacheRead("seasons:" + sourceId);
  if (cached !== null) {
    return cached;
  }
  const deadline = Date.now() + seasonTimeoutMs;
  const result = appRequest("POST", paths.seriesPack, null, seasonPackBody([sourceId], [
    "album_id", "album_title", "album_serial_count", "series_in_album_order", "album_series_ids",
  ]), { deadline });
  const ids = [];
  for (const value of anyList(nested(result, "data", sourceId, "album_info").album_series_ids)) {
    const id = typeof value === "number" && Number.isInteger(value) ? String(value) : value;
    if (numericId(id)) {
      ids.push(id);
    }
  }
  if (ids.length < 2 || ids.length > seriesSeasonLimit) {
    return [];
  }
  const packed = seasonPack(ids);
  const found = [];
  ids.forEach((id, index) => {
    let drama = packed[id] || null;
    if (drama === null && remainingMs(deadline) > 0) {
      drama = seasonDrama(id, deadline);
    }
    if (drama !== null) {
      found.push({ number: index + 1, drama });
    }
  });
  if (found.length < 2) {
    return [];
  }
  if (found.length === ids.length) {
    for (const season of found) {
      cacheWrite("seasons:" + season.drama.sourceId, found, 30 * minuteMs);
    }
  }
  return found;
}

function recommendationError() {
  return new Error("推荐分类或分页参数无效，请重新获取");
}

function validateRecommendation(query) {
  const known = genres.some((genre) => genre.key === query.genre) || recommendationFeeds.some((feed) => feed.key === query.genre);
  if (!known || query.offset < 0 || query.offset > 1000000 || query.sessionId.length > 4096 || /[\r\n\x00]/.test(query.sessionId) || query.seen.length > 540 ||
    (query.cellId !== "" && !numericId(query.cellId)) || (query.showType !== "" && !numericId(query.showType))) {
    throw recommendationError();
  }
  for (const id of query.seen) {
    if (!numericId(id.replace(/^hongguo:/, ""))) {
      throw new Error("推荐分页含无效剧集 ID");
    }
  }
}

function recommendationQuery(genre, cursor, seen) {
  const query = { genre, offset: 0, sessionId: "", cellId: "", showType: "", seen: [] };
  if (cursor !== null && cursor !== undefined) {
    if (!isRecord(cursor)) {
      throw recommendationError();
    }
    query.genre = "";
    for (const key of ["genre", "sessionId", "cellId", "showType"]) {
      if (cursor[key] !== undefined && cursor[key] !== null) {
        if (typeof cursor[key] !== "string") {
          throw recommendationError();
        }
        query[key] = cursor[key];
      }
    }
    if (cursor.offset !== undefined && cursor.offset !== null) {
      if (!Number.isInteger(cursor.offset)) {
        throw recommendationError();
      }
      query.offset = cursor.offset;
    }
    if (cursor.seen !== undefined && cursor.seen !== null) {
      if (!Array.isArray(cursor.seen) || cursor.seen.some((id) => typeof id !== "string")) {
        throw recommendationError();
      }
      query.seen = cursor.seen;
    }
    if (query.genre !== genre) {
      throw recommendationError();
    }
  }
  if (Array.isArray(seen)) {
    query.seen = seen;
  }
  validateRecommendation(query);
  return query;
}

function validRecommendation(genre, cursor) {
  recommendationQuery(genre, cursor, null);
  return null;
}

function recommendations(genre, cursor, seen) {
  const query = recommendationQuery(genre, cursor, seen);
  const page = fetchRecommendations(query);
  return {
    items: page.items,
    cursor: { genre, offset: page.nextOffset, sessionId: page.sessionId || query.sessionId, cellId: page.cellId || "", showType: page.showType || "", seen: null },
    hasMore: page.hasMore,
  };
}

function fetchRecommendations(query) {
  const feed = recommendationFeeds.find((item) => item.key === query.genre);
  if (feed) {
    return feedRecommendations(query, feed.tabType, feed.bottomTab);
  }
  const genre = genres.find((item) => item.key === query.genre);
  const seen = new Set();
  const filterIds = [];
  for (const raw of query.seen) {
    const id = raw.replace(/^hongguo:/, "");
    if (!seen.has(id)) {
      filterIds.push(id);
      seen.add(id);
    }
  }
  const payload = catalogPayload(genre.scene, query.genre, query.offset, query.sessionId, [], filterIds.join(","));
  const result = appRequest("POST", paths.landpage, null, payload);
  const data = nested(result, "data");
  const rows = data.video_data;
  const hasMore = data.has_more;
  const next = parseInteger(mapString(data, "next_offset"));
  if (!Array.isArray(rows) || typeof hasMore !== "boolean" || (hasMore && Number.isNaN(next))) {
    throw new Error("红果推荐数据格式异常，已保留上次位置");
  }
  const items = [];
  let validRows = 0;
  for (const row of rows) {
    const drama = dramaFromRow(row, genre.name);
    if (drama === null) {
      continue;
    }
    validRows++;
    if (!seen.has(drama.sourceId)) {
      seen.add(drama.sourceId);
      items.push(drama);
    }
  }
  if (rows.length > 0 && validRows === 0) {
    throw new Error("红果推荐未返回可识别的剧集");
  }
  if (hasMore && (next <= query.offset || next > 1000000 || items.length === 0)) {
    throw new Error("红果推荐分页未前进，可重试或重新获取");
  }
  let nextOffset = Number.isNaN(next) ? 0 : next;
  if (!hasMore && (nextOffset < query.offset || nextOffset > 1000000)) {
    nextOffset = query.offset;
  }
  const sessionId = mapString(data, "session_id");
  if (sessionId.length > 4096 || /[\r\n\x00]/.test(sessionId)) {
    throw new Error("红果推荐分页标记无效");
  }
  return { items, nextOffset, hasMore, sessionId, cellId: "", showType: "" };
}

function fetchCellPage(page, tabType, offset, helper) {
  const extra = {
    cell_id: page.cellId, change_type: "0", offset: String(offset), limit: "10", session_id: page.sessionId,
    tab_type: tabType, client_req_type: "2", show_type: page.showType,
  };
  const result = appRequest("GET", paths.bookmallCellChange, extra, null, { helper });
  const data = nested(result, "data");
  const hasMore = data.has_more;
  const next = parseInteger(mapString(data, "next_offset"));
  if (typeof hasMore !== "boolean" || (hasMore && (Number.isNaN(next) || next <= offset))) {
    throw new Error("红果推荐数据格式异常，已保留上次位置");
  }
  return { cards: anyList(nested(data, "cell_view").cell_data), next, hasMore, session: mapString(data, "session_id") };
}

function feedRecommendations(query, tabType, bottomTab) {
  const seen = new Set(query.seen.map((id) => id.replace(/^hongguo:/, "")));
  const page = { items: [], nextOffset: query.offset, sessionId: query.sessionId, cellId: query.cellId, showType: query.showType, hasMore: true };
  let validRows = 0;
  for (let attempt = 0; attempt < 3 && page.items.length === 0 && page.hasMore; attempt++) {
    let cards = [];
    if (page.cellId !== "") {
      const helperOffset = page.nextOffset + cellPageSize;
      const before = Object.assign({}, page);
      const primary = fetchCellPage(before, tabType, before.nextOffset, false);
      cards = primary.cards;
      page.hasMore = primary.hasMore;
      page.sessionId = firstNonEmpty(primary.session, page.sessionId);
      if (primary.hasMore) {
        page.nextOffset = primary.next;
      }
      if (primary.hasMore && primary.next === helperOffset) {
        let helperPage = null;
        try {
          helperPage = fetchCellPage(before, tabType, helperOffset, true);
        } catch (error) {}
        if (helperPage !== null) {
          cards = cards.concat(helperPage.cards);
          page.hasMore = helperPage.hasMore;
          if (helperPage.hasMore) {
            page.nextOffset = helperPage.next;
          }
        }
      }
    } else {
      const extra = { tab_type: tabType, offset: String(page.nextOffset), client_req_type: "1" };
      if (bottomTab !== "") {
        extra.bottom_tab_type = bottomTab;
        extra.landing_bottom_tab_type = bottomTab;
      }
      if (page.sessionId !== "") {
        extra.session_id = page.sessionId;
        extra.client_req_type = "2";
      }
      const result = appRequest("GET", paths.bookmallTab, extra, null);
      let tab = null;
      for (const item of anyList(nested(result, "data").tab_item)) {
        if (mapString(item, "tab_type") === tabType) {
          tab = item;
        }
      }
      if (tab === null) {
        throw new Error("红果推荐数据格式异常，已保留上次位置");
      }
      if (page.sessionId === "") {
        page.sessionId = mapString(tab, "session_id");
      }
      page.nextOffset++;
      for (const cell of anyList(tab.cell_data)) {
        cards = cards.concat(anyList(isRecord(cell) ? cell.cell_data : null));
        const id = mapString(cell, "cell_id");
        const offset = parseInteger(mapString(cell, "next_offset"));
        if (offset > 0 && mapString(cell, "show_type") === doubleColumnShowType && numericId(id)) {
          page.cellId = id;
          page.showType = doubleColumnShowType;
          page.nextOffset = offset;
        }
      }
    }
    for (const card of cards) {
      for (const video of anyList(isRecord(card) ? card.video_data : null)) {
        const row = isRecord(video) && !isEmptyRecord(video.video_detail) ? video.video_detail : video;
        const drama = dramaFromRow(row, "");
        if (drama === null) {
          continue;
        }
        validRows++;
        if (!seen.has(drama.sourceId)) {
          seen.add(drama.sourceId);
          page.items.push(drama);
        }
      }
    }
  }
  if (page.sessionId.length > 4096 || /[\r\n\x00]/.test(page.sessionId)) {
    throw new Error("红果推荐分页标记无效");
  }
  if (!page.hasMore) {
    return page;
  }
  if (validRows === 0) {
    throw new Error("红果推荐未返回可识别的剧集");
  }
  if (page.items.length === 0 || page.nextOffset > 1000000) {
    throw new Error("红果推荐分页未前进，可重试或重新获取");
  }
  return page;
}

function danmakuIds(task) {
  const [source, seriesId] = splitDramaId(task.dramaId);
  const chapter = task.chapter || {};
  if (source !== host.source || chapter.source !== host.source || typeof chapter.videoUrl !== "string" || !chapter.videoUrl.startsWith(cencScheme)) {
    return null;
  }
  const videoId = chapter.videoUrl.slice(cencScheme.length);
  return numericId(seriesId) && numericId(videoId) ? { series: seriesId, video: videoId } : null;
}

function danmaku(seriesId, videoId, start, duration) {
  if (!numericId(seriesId) || !numericId(videoId) || start < 0 || duration <= start || duration > danmakuMaxDurationMs) {
    throw new Error("弹幕请求参数无效");
  }
  const key = "danmaku:" + seriesId + ":" + videoId + ":" + start + ":" + duration;
  const cached = cacheRead(key);
  if (cached !== null) {
    if (cached.error) {
      throw new Error(cached.error);
    }
    return cached.page;
  }
  const body = {
    comment_source: 601, server_channel: 1000, group_id: videoId, group_type: 30,
    comment_type: 20, sort: 1, count: 90, cursor: "", aid: 8662, compliance_status: 0,
    business_param: { book_id: seriesId, start_offset_time: start, playlet_item_duration: duration, need_danmaku_guide_type: [1, 3, 4, 2] },
  };
  let page;
  try {
    const result = appRequest("POST", "/novel/commentapi/comment/list/" + videoId + "/v1/", null, body, { comment: true, background: true });
    page = parseDanmaku(result, videoId, start, duration);
  } catch (error) {
    cacheWrite(key, { error: message(error) }, 15 * secondMs);
    throw error;
  }
  cacheWrite(key, { page }, 5 * minuteMs);
  return page;
}

function parseDanmaku(result, videoId, start, duration) {
  const data = nested(result, "data");
  const rows = data.data_list;
  const next = parseInteger(mapString(nested(data, "extra"), "next_query_danmaku_list_time"));
  if (!Array.isArray(rows) || Number.isNaN(next) || next <= start || next > danmakuMaxDurationMs) {
    throw new Error("红果弹幕时间段格式无效");
  }
  const page = { episodeId: videoId, items: [], startMs: start, nextMs: Math.min(next, duration), total: 0 };
  const rawCursor = mapString(nested(data, "common_list_info"), "cursor");
  if (rawCursor.length <= 8192) {
    try {
      const cursor = JSON.parse(rawCursor);
      if (isRecord(cursor) && Number.isInteger(cursor.danmaku_count) && cursor.danmaku_count >= 0) {
        page.total = cursor.danmaku_count;
      }
    } catch (error) {}
  }
  const seen = new Set();
  for (const row of rows) {
    const comment = nested(row, "comment");
    const common = nested(comment, "common");
    if (mapString(common, "group_id") !== videoId || mapString(common, "status") !== "1") {
      continue;
    }
    const position = parseInteger(mapString(nested(comment, "expand"), "offset_time"));
    let text = mapString(nested(common, "content"), "text").replace(/[\p{Cc}\u2028\u2029]/gu, " ").trim();
    const id = mapString(comment, "comment_id");
    if (Number.isNaN(position) || position < start || position >= page.nextMs || text === "" || id === "" || id.length > 120 || seen.has(id)) {
      continue;
    }
    const characters = Array.from(text);
    if (characters.length > 180) {
      text = characters.slice(0, 180).join("") + "…";
    }
    seen.add(id);
    page.items.push({ id, text, timeMs: position });
    if (page.items.length === 90) {
      break;
    }
  }
  page.items = stableSort(page.items, (left, right) => left.timeMs < right.timeMs);
  return page;
}

function devices(register) {
  if (register) {
    host.cacheSet("registerPause", null, 0);
    for (const helper of [false, true]) {
      ensureDevice(helper, "");
    }
  }
  const state = currentState();
  return deviceOf(state, false)[2] && deviceOf(state, true)[2];
}

function rankingIncomplete() {
  return failure("红果榜单数据尚未完整返回，请稍后重试", { incomplete: true });
}

function rankingFormat() {
  return new Error("红果榜单格式或分页已变化，请稍后重试");
}

function siteHost(parsed) {
  return parsed.host === "" || parsed.hostname === "hongguoduanju.com" || parsed.hostname === "www.hongguoduanju.com";
}

function rankingUrlPage(address, board) {
  const parsed = parseAddress(address);
  if (parsed === null || parsed.userInfo || parsed.path.replace(/\/+$/, "") !== "/rank/" + board.path || !siteHost(parsed)) {
    return 0;
  }
  const value = queryValue(parsed.query, "page");
  if (value === "") {
    return 1;
  }
  const page = parseInteger(value);
  return page >= 1 && page <= 500 ? page : 0;
}

function rankingDramaId(address) {
  const parsed = parseAddress(address);
  if (parsed === null || parsed.userInfo || parsed.path !== "/detail" || !siteHost(parsed)) {
    return "";
  }
  const id = queryValue(parsed.query, "series_id");
  return numericId(id) ? id : "";
}

function stringField(value) {
  return value === undefined || value === null ? "" : typeof value === "string" ? value : undefined;
}

function integerField(value) {
  return value === undefined || value === null ? 0 : Number.isInteger(value) ? value : undefined;
}

function rankingContent(value) {
  const empty = { success: false, rows: null, page: 0, totalPages: 0 };
  if (value === null || value === undefined) {
    return empty;
  }
  if (!isRecord(value)) {
    return null;
  }
  if (value.isSuccess !== undefined && value.isSuccess !== null && typeof value.isSuccess !== "boolean") {
    return null;
  }
  const content = { success: value.isSuccess === true, rows: null, page: 0, totalPages: 0 };
  if (value.rankList !== undefined && value.rankList !== null) {
    if (!Array.isArray(value.rankList)) {
      return null;
    }
    content.rows = [];
    for (const raw of value.rankList) {
      const row = raw === null ? {} : raw;
      if (!isRecord(row)) {
        return null;
      }
      const parsed = {
        id: stringField(row.id), seriesId: stringField(row.seriesId), rank: integerField(row.rank), title: stringField(row.title),
        heat: stringField(row.heatText), score: stringField(row.scoreText), description: stringField(row.description),
        episodeCount: integerField(row.episodeCount), cover: row.cover, tags: null,
      };
      if (Object.keys(parsed).some((key) => parsed[key] === undefined && key !== "cover")) {
        return null;
      }
      if (row.tags !== undefined && row.tags !== null) {
        if (!Array.isArray(row.tags) || row.tags.some((tag) => tag !== null && typeof tag !== "string")) {
          return null;
        }
        parsed.tags = row.tags.map((tag) => (tag === null ? "" : tag));
      }
      content.rows.push(parsed);
    }
  }
  if (value.pagination !== undefined && value.pagination !== null) {
    if (!isRecord(value.pagination)) {
      return null;
    }
    content.page = integerField(value.pagination.pageNum);
    content.totalPages = integerField(value.pagination.totalPages);
    if (content.page === undefined || content.totalPages === undefined) {
      return null;
    }
  }
  return content;
}

function scriptTags(body) {
  return body.match(/<script\b[^>]*>/gi) || [];
}

function parseMergeLoader(body, loaderKey) {
  for (const tag of scriptTags(body)) {
    if (extractAttr(tag, "data-fn-name") !== "mergeLoaderData" || extractAttr(tag, "data-script-src") !== "modern-run-window-fn") {
      continue;
    }
    let args;
    try {
      args = JSON.parse(extractAttr(tag, "data-fn-args"));
    } catch (error) {
      continue;
    }
    if (!Array.isArray(args) || args.length !== 2 || args[0] !== loaderKey || !Array.isArray(args[1]) || args[1].some((field) => field !== null && !isRecord(field))) {
      continue;
    }
    for (const field of args[1]) {
      if (!isRecord(field) || field.key !== "content" || field.routerDataFnName !== "p") {
        continue;
      }
      const fieldArgs = field.routerDataFnArgs;
      if (!Array.isArray(fieldArgs) || fieldArgs.length !== 1 || typeof fieldArgs[0] !== "string") {
        return { content: rankingContent(null), found: true };
      }
      let content;
      try {
        content = rankingContent(parseJson(fieldArgs[0]));
      } catch (error) {
        content = null;
      }
      return { content: content || rankingContent(null), found: true };
    }
  }
  return { content: null, found: false };
}

function parseRanking(body, board, page) {
  const loaderKey = "rank_" + board.path + "/page";
  const loader = nested(parseRouterData(body), "loaderData", loaderKey);
  if (!isEmptyRecord(loader) && (mapString(loader, "rankKey") !== board.upstreamKey || mapString(loader, "pageNum") !== String(page))) {
    throw rankingFormat();
  }
  let content = null;
  if (!isEmptyRecord(loader.content)) {
    content = rankingContent(loader.content);
    if (content === null) {
      throw rankingFormat();
    }
  } else {
    const merged = parseMergeLoader(body, loaderKey);
    if (merged.found) {
      content = merged.content;
    } else {
      for (const tag of scriptTags(body)) {
        if (extractAttr(tag, "data-fn-name") !== "r" || extractAttr(tag, "data-script-src") !== "modern-run-router-data-fn") {
          continue;
        }
        let args;
        try {
          args = parseJson(extractAttr(tag, "data-fn-args"));
        } catch (error) {
          continue;
        }
        if (!Array.isArray(args) || args.length !== 3 || args[0] !== loaderKey || args[1] !== "content") {
          continue;
        }
        content = rankingContent(args[2]);
        if (content === null) {
          throw rankingFormat();
        }
        break;
      }
    }
  }
  if (content === null || !content.success || content.rows === null) {
    return parseRankingDocument(body, board, page, loader);
  }
  if (content.page !== page || content.totalPages < page || content.totalPages > 500) {
    throw rankingFormat();
  }
  const result = { items: [], totalPages: content.totalPages, hasMore: page < content.totalPages, updatedText: mapString(loader, "updatedText") };
  const seen = new Set();
  let previous = (page - 1) * 20;
  for (const row of content.rows) {
    const id = firstNonEmpty(row.seriesId, row.id);
    if (!numericId(id) || (row.id !== "" && row.seriesId !== "" && row.id !== row.seriesId) || row.title.trim() === "" || row.rank <= previous || row.rank > page * 20 || seen.has(id)) {
      throw rankingFormat();
    }
    seen.add(id);
    previous = row.rank;
    const drama = {
      id: host.dramaId(id), source: host.source, sourceId: id, title: row.title, name: row.title, desc: row.description, intro: row.description,
      tags: row.tags, heat: row.heat, score: row.score.replace(/^评分/, ""), channelName: "红果",
    };
    const cover = coverAddress(coverPathFromAny(row.cover));
    if (cover !== "") {
      drama.cover = cover;
      drama.coverUrl = cover;
    }
    if (row.tags !== null && row.tags.length > 0) {
      drama.categoryName = row.tags[0];
    }
    if (row.episodeCount > 0) {
      drama.totalEpisode = row.episodeCount;
      drama.episodeCount = row.episodeCount;
    }
    result.items.push({ rank: row.rank, drama, metric: row.heat });
  }
  if (result.items.length === 0 && result.hasMore) {
    throw rankingFormat();
  }
  return result;
}

function htmlTree(body) {
  const root = host.parseHtml(body);
  const pending = [root];
  while (pending.length > 0) {
    const node = pending.pop();
    for (const child of node.children || []) {
      child.parent = node;
      pending.push(child);
    }
  }
  return root;
}

function htmlNodes(root, match) {
  const found = [];
  const pending = [root];
  while (pending.length > 0) {
    const node = pending.pop();
    if (match(node)) {
      found.push(node);
    }
    const children = node.children || [];
    for (let index = children.length - 1; index >= 0; index--) {
      pending.push(children[index]);
    }
  }
  return found;
}

function isTextNode(node) {
  return node.tag === undefined && typeof node.text === "string";
}

function htmlAttr(node, name) {
  return node && node.attrs && typeof node.attrs[name] === "string" ? node.attrs[name] : "";
}

function htmlText(root) {
  const parts = [];
  for (const node of htmlNodes(root, isTextNode)) {
    if (node.parent && (node.parent.tag === "script" || node.parent.tag === "style")) {
      continue;
    }
    parts.push(node.text);
  }
  return parts.join(" ").split(/\s+/).filter((part) => part !== "").join(" ");
}

function rankingJsonLd(body, board, page) {
  const pattern = /<script\b[^>]*type=["']application\/ld\+json["'][^>]*>([\s\S]*?)<\/script>/gi;
  let match;
  while ((match = pattern.exec(body)) !== null) {
    let value;
    try {
      value = JSON.parse(match[1]);
    } catch (error) {
      continue;
    }
    if (!isRecord(value) || value["@type"] !== "ItemList" || typeof value.url !== "string" || !Array.isArray(value.itemListElement)) {
      continue;
    }
    const rows = value.itemListElement;
    if (rows.some((row) => !isRecord(row) || integerField(row.position) === undefined || stringField(row.name) === undefined || stringField(row.url) === undefined)) {
      continue;
    }
    if (rankingUrlPage(value.url, board) !== page || rows.length === 0 || rows.length > 20) {
      continue;
    }
    return rows.map((row) => {
      const id = rankingDramaId(stringField(row.url));
      const title = stringField(row.name).trim();
      return { rank: integerField(row.position), drama: { id: host.dramaId(id), source: host.source, sourceId: id, title, name: title, channelName: "红果" } };
    });
  }
  return null;
}

function rankingArticle(article) {
  const label = htmlAttr(article, "aria-labelledby");
  const id = label.slice("rank-title-".length);
  if (!numericId(id)) {
    return null;
  }
  const headings = htmlNodes(article, (node) => (node.tag === "h2" || node.tag === "h3") && htmlAttr(node, "id") === label);
  if (headings.length !== 1 || !headings[0].parent || rankingDramaId(htmlAttr(headings[0].parent, "href")) !== id) {
    return null;
  }
  const title = htmlText(headings[0]);
  if (title === "" || runeCount(title) > 200) {
    return null;
  }
  const drama = { id: host.dramaId(id), source: host.source, sourceId: id, title, name: title, channelName: "红果" };
  let rank = 0;
  for (const link of htmlNodes(article, (node) => node.tag === "a" && htmlAttr(node, "aria-label").startsWith("查看"))) {
    if (rankingDramaId(htmlAttr(link, "href")) !== id) {
      return null;
    }
    const value = parseInteger(htmlText(link));
    if (value > 0 && (rank === 0 || rank === value)) {
      rank = value;
    }
    for (const image of htmlNodes(link, (node) => node.tag === "img")) {
      const cover = coverAddress(htmlAttr(image, "src"));
      if (cover !== "") {
        drama.cover = cover;
        drama.coverUrl = cover;
        break;
      }
    }
  }
  for (const node of htmlNodes(article, isTextNode)) {
    const text = node.text.trim();
    if (rankingMetricPattern.test(text)) {
      drama.heat = text;
    }
    if (text.startsWith("评分")) {
      drama.score = text.slice(2).trim();
    }
  }
  for (const paragraph of htmlNodes(article, (node) => node.tag === "p")) {
    const children = paragraph.children || [];
    const tags = [];
    for (const child of children) {
      if (child.tag === "span" && child.children && child.children.length === 1 && isTextNode(child.children[0])) {
        const value = htmlText(child);
        if (value !== "" && runeCount(value) <= 20 && !value.includes("热度")) {
          tags.push(value);
        }
      }
    }
    if (tags.length > 0) {
      drama.tags = tags;
      drama.categoryName = tags[0];
    } else if (children.length === 1 && isTextNode(children[0])) {
      drama.desc = htmlText(paragraph);
      drama.intro = drama.desc;
    }
  }
  return rank > 0 ? { rank, drama, metric: drama.heat || "" } : null;
}

function parseRankingDocument(body, board, page, loader) {
  if (body.length > 4 * 1024 * 1024) {
    throw rankingFormat();
  }
  let document;
  try {
    document = htmlTree(body);
  } catch (error) {
    throw rankingIncomplete();
  }
  let identified = !isEmptyRecord(loader);
  for (const node of htmlNodes(document, (item) => item.tag === "link" && htmlAttr(item, "rel") === "canonical")) {
    if (rankingUrlPage(htmlAttr(node, "href"), board) !== page) {
      throw rankingFormat();
    }
    identified = true;
  }
  if (!identified) {
    throw rankingIncomplete();
  }
  const pagination = htmlNodes(document, (node) => node.tag === "nav" && htmlAttr(node, "aria-label") === "榜单分页");
  if (pagination.length !== 1) {
    throw rankingIncomplete();
  }
  const current = htmlNodes(pagination[0], (node) => htmlAttr(node, "aria-current") === "page");
  if (current.length !== 1 || htmlText(current[0]) !== String(page)) {
    throw rankingFormat();
  }
  const result = { items: [], hasMore: false, totalPages: 0, updatedText: mapString(loader, "updatedText") };
  let maximumPage = page;
  for (const link of htmlNodes(pagination[0], (node) => node.tag === "a")) {
    const actual = rankingUrlPage(htmlAttr(link, "href"), board);
    if (actual === 0) {
      throw rankingFormat();
    }
    maximumPage = Math.max(maximumPage, actual);
    if (htmlAttr(link, "rel") === "next") {
      if (actual !== page + 1) {
        throw rankingFormat();
      }
      result.hasMore = true;
    }
  }
  if (!result.hasMore) {
    if (maximumPage !== page) {
      throw rankingFormat();
    }
    result.totalPages = page;
  }
  const linked = rankingJsonLd(body, board, page);
  if (linked !== null) {
    result.items = linked;
  } else {
    for (const list of htmlNodes(document, (node) => node.tag === "ol" && htmlAttr(node, "aria-label") !== "")) {
      const articles = htmlNodes(list, (node) => node.tag === "article" && htmlAttr(node, "aria-labelledby").startsWith("rank-title-"));
      if (articles.length === 0) {
        continue;
      }
      if (result.items.length !== 0 || articles.length > 20) {
        throw rankingFormat();
      }
      for (const article of articles) {
        const item = rankingArticle(article);
        if (item === null) {
          throw rankingIncomplete();
        }
        result.items.push(item);
      }
    }
  }
  if (result.items.length === 0) {
    throw rankingIncomplete();
  }
  const seen = new Set();
  let previous = (page - 1) * 20;
  for (const item of result.items) {
    if (!numericId(item.drama.sourceId) || item.drama.title === "" || item.rank <= previous || item.rank > page * 20 || seen.has(item.drama.sourceId)) {
      throw rankingFormat();
    }
    seen.add(item.drama.sourceId);
    previous = item.rank;
  }
  if (result.hasMore && result.items.length !== 20) {
    throw rankingIncomplete();
  }
  return result;
}

function rankingPage(boardId, page) {
  const board = rankingBoards[boardId];
  if (!board) {
    throw new Error("未知的红果榜单");
  }
  const deadline = Date.now() + rankingTimeoutMs;
  let lastError = null;
  for (let attempt = 0; attempt < 3; attempt++) {
    if (attempt > 0) {
      const wait = attempt * attempt * 300;
      if (remainingMs(deadline) <= wait) {
        throw lastError;
      }
      host.sleep(wait);
    }
    const address = siteBaseUrl + "/rank/" + board.path + (page > 1 ? "?page=" + page : "");
    const body = fetchSiteText(address, attempt > 0);
    try {
      return parseRanking(body, board, page);
    } catch (error) {
      if (!error.incomplete) {
        throw error;
      }
      lastError = error;
    }
  }
  throw lastError;
}

function parseSortDetail(body, id) {
  const row = nested(routerLoaderMap(parseRouterData(body), "detail_page", "detail_"), "seriesDetail");
  if (mapString(row, "series_id", "series_id_str") !== id || mapString(row, "series_name", "series_title") === "") {
    throw new Error("红果网页详情与请求剧集不符");
  }
  const patch = dramaFromRow(row, "") || {};
  patch.title = mapString(row, "series_name", "series_title");
  patch.name = patch.title;
  patch.onlineDate = timestampDate(mapString(row, "first_visible_time"));
  const cover = coverAddress(mapString(row, "series_cover", "cover"));
  if (cover !== "") {
    patch.cover = cover;
    patch.coverUrl = cover;
  }
  return patch;
}

function coverAddressFor(drama, id) {
  if (!numericId(id)) {
    throw new Error("无效的红果剧集 ID");
  }
  const result = appRequest("POST", paths.videoDetail, null, { series_id: id });
  const row = nested(result, "data", "video_data");
  if (mapString(row, "series_id_str", "series_id") !== id) {
    throw new Error("红果详情与请求剧集不符");
  }
  return coverAddress(mapString(row, "series_cover", "cover"));
}

function needsExtraMetadata(drama) {
  if (String(drama.sourceId || "").startsWith(bookPrefix)) {
    return false;
  }
  return !drama.onlineDate || !drama.score;
}

function extraMetadata(drama, id) {
  if (!numericId(id)) {
    throw new Error("红果剧集 ID 无效");
  }
  let patch = null;
  if (!drama.onlineDate) {
    const raw = parseSortDetail(fetchSiteText(siteBaseUrl + "/detail?series_id=" + queryEscape(id)), id);
    if (raw.id === drama.id) {
      patch = raw;
    }
  }
  if (!drama.score && !(patch !== null && nativeScore(patch.score) !== "")) {
    const score = searchScore(drama.id, drama.title);
    if (score !== "") {
      patch = patch || { id: drama.id };
      patch.score = score;
    }
  }
  return patch;
}

function catalogState() {
  return currentState();
}

function restoredCursor(raw) {
  if (!isRecord(raw)) {
    return null;
  }
  const cursor = emptyCursor();
  for (const key of ["sessionId", "lastId", "pageSignature", "updatedAt"]) {
    if (raw[key] !== undefined && raw[key] !== null) {
      if (typeof raw[key] !== "string") {
        return null;
      }
      cursor[key] = raw[key];
    }
  }
  for (const key of ["initialized", "exhausted"]) {
    if (raw[key] !== undefined && raw[key] !== null) {
      if (typeof raw[key] !== "boolean") {
        return null;
      }
      cursor[key] = raw[key];
    }
  }
  if (raw.offset !== undefined && raw.offset !== null) {
    if (!Number.isInteger(raw.offset)) {
      return null;
    }
    cursor.offset = raw.offset;
  }
  return cursor;
}

function restoreCatalogState(raw) {
  if (!isRecord(raw) || raw.version !== 1 || !numericId(raw.deviceId) || !numericId(raw.installId)) {
    return null;
  }
  const state = {
    version: 1, deviceId: raw.deviceId, installId: raw.installId, registered: raw.registered === true,
    helperDeviceId: typeof raw.helperDeviceId === "string" ? raw.helperDeviceId : "",
    helperInstallId: typeof raw.helperInstallId === "string" ? raw.helperInstallId : "",
    helperRegistered: raw.helperRegistered === true, feeds: {},
  };
  if (!numericId(state.helperDeviceId) || !numericId(state.helperInstallId)) {
    state.helperDeviceId = newDeviceId();
    state.helperInstallId = newDeviceId();
    state.helperRegistered = false;
  }
  for (const name of Object.keys(isRecord(raw.feeds) ? raw.feeds : {})) {
    const known = genres.some((genre) => name === genre.key || name === "category:" + genre.key);
    const cursor = restoredCursor(raw.feeds[name]);
    if (!known || cursor === null || !cursor.initialized || cursor.offset < 0 || cursor.offset > 1000000 || cursor.sessionId.length > 4096 ||
      cursor.lastId.length > 256 || cursor.pageSignature.length > 64) {
      continue;
    }
    state.feeds[name] = cursor;
  }
  host.exclusive(() => {
    const current = readState();
    if (current === null || Object.keys(current.feeds || {}).length === 0) {
      writeState(state);
    }
  });
  return null;
}

function audioTab(category) {
  const found = audioCategories.find((item) => item.key === category);
  return found ? found.tab : audioCategories[0].tab;
}

function audioBooks(value) {
  const books = [];
  const walk = (node, depth) => {
    if (depth > 8) {
      return;
    }
    if (Array.isArray(node)) {
      node.forEach((item) => walk(item, depth + 1));
    } else if (isRecord(node)) {
      if (Array.isArray(node.book_data)) {
        books.push(...node.book_data.filter(isRecord));
      }
      for (const key of Object.keys(node)) {
        if (key !== "book_data" && (Array.isArray(node[key]) || isRecord(node[key]))) {
          walk(node[key], depth + 1);
        }
      }
    }
  };
  walk(value, 0);
  return books;
}

function audioDrama(book, category) {
  const bookId = mapString(book, "book_id", "bookId");
  if (!numericId(bookId)) {
    return null;
  }
  const sourceId = bookPrefix + bookId;
  const title = mapString(book, "book_name", "bookName", "original_book_name") || bookId;
  const cover = firstNonEmpty(mapString(book, "audio_thumb_url_hd", "audio_thumb_url"), mapString(book, "thumb_url", "horiz_thumb_url"));
  const intro = mapString(book, "abstract", "book_abstract");
  const genre = mapString(book, "category", "genre_name");
  const count = mapString(book, "chapter_number", "serial_count", "chapterNumber");
  const tags = [];
  const kind = mapString(book, "genre");
  if (kind === "4") {
    tags.push("真人录音");
  } else if (kind === "0" || kind === "6") {
    tags.push("AI 朗读");
  }
  tags.push(...mapStringList(book, "tags"));
  return {
    id: host.dramaId(sourceId), source: host.source, sourceId, title, name: title, desc: intro, intro,
    cover, coverUrl: cover, categoryName: firstNonEmpty(genre, category), channelName: "红果听书",
    remark: count !== "" ? "共" + count + "章" : "", badge: count !== "" ? category + " · 共 " + count + " 章" : category,
    totalEpisode: count, episodeCount: count, tags,
  };
}

function audioFeed(tab, first) {
  const extra = { tab_type: tab, offset: "0", client_req_type: first ? "1" : "2" };
  const result = appRequest("GET", paths.bookmallTab, extra, null);
  for (const item of anyList(nested(result, "data").tab_item)) {
    if (mapString(item, "tab_type") === tab) {
      return audioBooks(item);
    }
  }
  throw new Error("红果听书频道数据格式异常");
}

function audioCatalogPage(page, category) {
  page = Math.max(page, 1);
  const attempts = page > 1 ? 3 : 1;
  const items = [];
  const seen = new Set();
  for (let attempt = 0; attempt < attempts && items.length === 0; attempt++) {
    for (const book of audioFeed(audioTab(category), page === 1)) {
      const drama = audioDrama(book, "听书");
      if (drama === null || seen.has(drama.id) || (page > 1 && host.isKnown(drama.id))) {
        continue;
      }
      seen.add(drama.id);
      items.push(drama);
    }
  }
  return { items, hasMore: items.length > 0 && page < 200 };
}

function searchAudio(page, query, deadline) {
  const offset = String((page - 1) * audioSearchSize);
  const extra = { query, offset, count: String(audioSearchSize), tab_type: audioSearchTab };
  if (page > 1) {
    extra.passback = offset;
    const searchId = host.cacheGet("audioSearchId:" + query);
    if (searchId !== null) {
      extra.search_id = searchId;
    }
  }
  const result = appRequest("GET", paths.audioSearch, extra, null, { deadline });
  let tab = null;
  for (const item of anyList(result.search_tabs)) {
    if (mapString(item, "tab_type") === audioSearchTab) {
      tab = item;
    }
  }
  if (tab === null) {
    throw new Error("红果听书搜索未返回有效结果");
  }
  const searchId = mapString(tab, "search_id");
  if (page === 1 && searchId !== "") {
    host.cacheSet("audioSearchId:" + query, searchId, 30 * minuteMs);
  }
  const items = [];
  const seen = new Set();
  for (const cell of anyList(tab.data)) {
    for (const book of anyList(isRecord(cell) ? cell.book_data : null)) {
      const drama = audioDrama(book, "听书");
      if (drama !== null && !seen.has(drama.sourceId)) {
        seen.add(drama.sourceId);
        items.push(drama);
      }
    }
  }
  return { items, hasMore: tab.has_more === true };
}

function audioTone(bookId) {
  const result = appRequest("GET", paths.audioTone, { book_id: bookId }, null);
  for (const item of anyList(nested(result, "data").tts_tones)) {
    const id = parseInteger(mapString(item, "id", "tone_id"));
    if (id > 0) {
      return id;
    }
  }
  return 0;
}

function audioEntry(bookId) {
  if (!numericId(bookId)) {
    throw new Error("红果听书 ID 无效");
  }
  const cached = cacheRead("book:" + bookId);
  if (cached !== null) {
    return cached;
  }
  const result = appRequest("GET", paths.audioDetail, { book_id: bookId }, null);
  const detailData = nested(result, "data");
  if (mapString(detailData, "book_id") !== bookId) {
    throw new Error("红果听书未返回所请求的书籍");
  }
  const drama = audioDrama(detailData, "听书");
  if (drama === null) {
    throw new Error("红果听书详情无效");
  }
  const directory = appRequest("GET", paths.audioDirectory, { book_id: bookId }, null);
  let items = anyList(nested(directory, "data").item_data_list);
  if (items.length === 0) {
    items = anyList(nested(directory, "data").item_list);
  }
  const chapters = [];
  items.forEach((item, index) => {
    const itemId = mapString(item, "item_id", "chapter_id");
    if (!numericId(itemId)) {
      return;
    }
    chapters.push({
      id: host.chapterId(drama.sourceId, itemId), source: host.source, title: mapString(item, "title") || "第" + (index + 1) + "章",
      videoUrl: audioScheme + itemId, currentEpisode: index + 1, mediaType: "audio",
    });
  });
  if (chapters.length === 0) {
    throw new Error("红果听书未返回章节");
  }
  if (drama.totalEpisode === "") {
    drama.totalEpisode = chapters.length;
    drama.episodeCount = chapters.length;
  }
  let tone = 0;
  try {
    tone = audioTone(bookId);
  } catch (error) {}
  const entry = { drama, chapters, tone };
  cacheWrite("book:" + bookId, entry, 5 * minuteMs);
  return entry;
}

function audioDetail(bookId) {
  const entry = audioEntry(bookId);
  return { drama: entry.drama, chapters: entry.chapters };
}

function resolveAudioMedia(task) {
  const [source, sourceId] = splitDramaId(task.dramaId);
  const bookId = sourceId.startsWith(bookPrefix) ? sourceId.slice(bookPrefix.length) : "";
  if (source !== host.source || !numericId(bookId)) {
    throw new Error("红果听书任务无效");
  }
  const chapterId = task.chapter.videoUrl.slice(audioScheme.length);
  if (!numericId(chapterId)) {
    throw new Error("红果听书章节无效");
  }
  const cached = cacheRead("book:" + bookId);
  let tone = cached !== null ? cached.tone : 0;
  if (cached === null) {
    try {
      tone = audioTone(bookId);
    } catch (error) {}
  }
  const extra = { book_id: bookId, item_ids: chapterId, req_type: "0" };
  if (tone > 0) {
    extra.tone_id = String(tone);
  }
  const result = appRequest("GET", paths.audioPlayInfo, extra, null);
  for (const item of anyList(result.data)) {
    const address = mapString(item, "main_url", "backup_url");
    if (address === "") {
      continue;
    }
    const seconds = parseNumber(mapString(item, "duration"));
    const media = { url: address, referer: mediaReferer, durationMs: seconds > 0 ? Math.trunc(seconds * secondMs) : 0 };
    const keyText = mapString(item, "encryption_key");
    if (keyText !== "" || mapString(item, "is_encrypt") === "true") {
      media.cencKey = contentKey(keyText);
    }
    return media;
  }
  throw new Error("红果听书未返回播放地址");
}

module.exports = {
  categories: categories,
  validCategory: validCategory,
  catalogPage: catalogPage,
  search: search,
  detail: detail,
  resolveMedia: resolveMedia,
  suggestions: suggestions,
  validRecommendation: validRecommendation,
  recommendations: recommendations,
  danmakuIds: danmakuIds,
  danmaku: danmaku,
  devices: devices,
  rankingPage: rankingPage,
  seasons: seasons,
  coverAddress: coverAddressFor,
  needsExtraMetadata: needsExtraMetadata,
  extraMetadata: extraMetadata,
  catalogState: catalogState,
  restoreCatalogState: restoreCatalogState,
};
