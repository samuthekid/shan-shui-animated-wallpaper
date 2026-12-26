// generator.js - runs inside JavaScriptCore (see Sources/Engine.swift). There is no DOM and no SVG here.
// One JSContext serves all screens. Each screen is a "world" (addWorld) with its own state.
// It loads the generator scripts of upstream index.html and puts polygons into the array `ink` (see Sources/Ink.swift
// for the format). poly() of upstream is replaced, so no SVG string is ever built, and blob, stroke, texture and the noise
// run in Swift. The only other thing upstream draws is one <text> sign on a few houses. It is dropped.
var window = this, self = this;
var console = { log() {}, warn() {}, error() {} };
var document = { addEventListener() {}, getElementById() { return null; } };
window.location = { href: "" };
window.btoa = s => s;  // upstream Prng.hash only needs some deterministic string

var SS = (() => {
  const random = Math.random;  // of JavaScript. Upstream puts its own in place, which is 7 times slower here
  const TW = 512;       // width of one planning slice (upstream MEM.cwid)
  const PERIOD = 409600;  // upstream placement noise repeats after this many units in x (4096 / 0.01, see mountplanner)
  const s = { r: 0 };
  const worlds = new Map();  // id -> { n, off, planTo, farTo, density }
  let W = null;      // the world that is being built
  let at = 0;        // the end of what is in ink. 0: nothing is drawn now.
  let cx = 0;        // origin of that chunk, local units
  const colors = new Map();

  function col(v) {
    let c = colors.get(v);
    if (c === undefined) {
      if (v === "white") c = 4294967295;
      else {
        const m = String(v).match(/[\d.]+/g);  // "rgba(100,100,100,0.5)" -> 100 100 100 0.5. "none" -> null.
        c = m && m.length >= 3 ? ((+m[0] * 256 + +m[1]) * 256 + +m[2]) * 256 + Math.round((m.length > 3 ? +m[3] : 1) * 255) : 0;
      }
      if (colors.size > 5000) colors.clear();
      colors.set(v, c);
    }
    return c;
  }

  // Same arguments as poly() of upstream. A polygon is filled, then stroked, like an SVG polyline.
  // x goes out as (x - world offset - chunk origin): small numbers, whatever the offset is.
  function polyOut(plist, args) {
    if (!at) return "";
    const a = args || {};
    const fil = a.fil != undefined ? a.fil : "rgba(0,0,0,0)";
    const str = a.str != undefined ? a.str : fil;
    const wid = a.wid != undefined ? a.wid : 0;
    const f = col(fil), k = wid > 0 ? col(str) : 0;
    if ((f & 255) === 0 && (k & 255) === 0) return "";  // nothing to see
    const xof = (a.xof || 0) - W.off - cx, yof = a.yof || 0;
    let i = at + 4;
    if (i + 2 * plist.length > ink.length) return "";
    for (const p of plist) {
      const x = p[0] + xof, y = p[1] + yof;
      if (isFinite(x) && isFinite(y)) {  // upstream writes -1000 for NaN, we skip the point
        ink[i++] = x;
        ink[i++] = y;
      }
    }
    if (i < at + 8) return "";  // less than two points
    ink[at] = f;
    ink[at + 1] = k;
    ink[at + 2] = wid;
    ink[at + 3] = (i - at - 4) / 2;
    at = i;
    return "";
  }

  // blob() of upstream. The caller that wants the points back gets the original.
  let blob0;
  function blobOut(x, y, a = {}) {
    if (a.ret) return blob0(x, y, a);
    const f = col(a.col ?? "rgba(200,200,200,0.9)"), fun = a.fun;
    if (fun) for (let i = 0; i < 21; i++) tmp[i] = fun(i / 20 * 2);
    const n0 = Math.random() * 10;
    if (at && (f & 255)) at = nativeBlob(at, f, x - W.off - cx, y, a.len ?? 20, a.wid ?? 5, a.ang ?? 0, a.noi ?? 0.5, n0, fun ? 1 : 0);
    return "";
  }

  const LINE = 4096;  // the points in tmp start here, after the values of a function
  function strokeOut(pts, a = {}) {
    const n = pts.length, fun = a.fun;
    if (n == 0) return "";
    const n0 = Math.random() * 10;
    if (fun) for (let i = 1; i < n - 1; i++) tmp[i] = fun(i / n);
    let k = LINE;
    for (const p of pts) {
      tmp[k++] = p[0];
      tmp[k++] = p[1];
    }
    line(LINE, n, a.col ?? "rgba(200,200,200,0.9)", a.out ?? 1, a.xof ?? 0, a.yof ?? 0, a.wid ?? 2, a.noi ?? 0.5, n0, fun ? 1 : 0);
    return "";
  }

  function line(from, n, color, out, xof, yof, wid, noi, n0, custom) {
    const f = col(color);
    if (at && (f & 255)) at = nativeStroke(at, f, out, from, n, xof - W.off - cx, yof, wid, noi, n0, custom);
  }

  // texture() of upstream, with the same order of random numbers: first the points of all lines, then the lines.
  // Points stay near the mountain (xof is added at the end), so they are exact.
  let texture0;
  function textureOut(rows, a = {}) {
    if (a.ret) return texture0(rows, a);
    const xof = a.xof ?? 0, yof = a.yof ?? 0, tex = a.tex ?? 400, wid = a.wid ?? 1.5, len = a.len ?? 0.2, sha = a.sha ?? 0;
    const noi = a.noi ?? (x => 30 / x);
    const color = a.col ?? (() => "rgba(100,100,100," + (Math.random() * 0.3).toFixed(3) + ")");
    const dis = a.dis ?? (() => Math.random() > 0.5 ? 1 / 3 * Math.random() : 1 * 2 / 3 + 1 / 3 * Math.random());
    const h = rows.length, w = rows[0].length;
    let k = LINE;
    for (const row of rows)
      for (let j = 0; j < w; j++) {
        tmp[k++] = row[j][0];
        tmp[k++] = row[j][1];
      }
    const starts = [k];
    for (let i = 0; i < tex; i++) {
      const mid = (dis() * w) | 0, half = Math.floor(Math.random() * (w * len));
      const layer = i / tex * (h - 1);
      k = nativeTextureLine(LINE, w, layer, Math.min(Math.max(mid - half, 0), w), Math.min(Math.max(mid + half, 0), w), noi(layer + 1), k);
      starts.push(k);
    }
    const draw = (j, color, wid) => {
      const n = (starts[j + 1] - starts[j]) / 2;
      if (n) line(starts[j], n, color, 1, xof, yof, wid, 0.5, Math.random() * 10, 0);
    };
    if (sha) for (let j = 0; j < tex; j += 2) draw(j, "rgba(100,100,100,0.1)", sha);
    for (let j = sha; j < tex; j += 1 + sha) draw(j, color(j / tex), wid);
    return "";
  }

  // x is the world x of the chunk
  function emit(layer, x, y, draw) {
    cx = Math.round(x - W.off);
    const start = at;
    ink[at] = -1;
    ink[at + 1] = layer == "N" ? 1 : 0;
    ink[at + 2] = cx;
    ink[at + 3] = y;
    at += 4;
    draw();
    if (at == start + 4) at = start;  // nothing drawn
  }

  // The same builders as upstream chunkloader().
  function build(p) {
    if (p.tag == "mount") {
      emit("N", p.x, p.y, () => Mount.mountain(p.x, p.y, Math.random() * 20));
      emit("N", p.x, p.y - 10000, () => water(p.x, p.y, 0));  // water lines go below everything
    }
    if (p.tag == "flatmount")
      emit("N", p.x, p.y, () => Mount.flatMount(p.x, p.y, 2 * Math.random() * Math.PI, {
        wid: 600 + Math.random() * 400, hei: 100, cho: 0.5 + Math.random() * 0.2,
      }));
    if (p.tag == "boat")
      emit("N", p.x, p.y, () => Arch.boat01(p.x, p.y, Math.random(), {
        sca: p.y / 800, fli: randChoice([true, false]),
      }));
  }

  // returns "ok" when upstream loaded, else the error message.
  s.load = (html, seed) => {
    try {
      const head = html.slice(0, html.indexOf("<body"));  // the scripts before <body> are the generator. UI and downloader are skipped.
      for (const m of head.matchAll(/<script([^>]*)>([\s\S]*?)<\/script>/g))
        if (!/id="(downloader|UI)"/.test(m[1])) (0, eval)(m[2]);  // indirect eval: global scope
      Math.seed(seed);  // upstream seeded itself from the clock at load. Seed again, before the first Noise call.
      poly = polyOut;
      Noise.noise = nativeNoise;
      blob0 = blob;
      blob = blobOut;
      stroke = strokeOut;
      texture0 = texture;
      texture = textureOut;
      Math.random = random;
      s.r = Math.random();
      return "ok";
    } catch (e) {
      return "load: " + e;
    }
  };

  // A world is one screen. Each world reads another part of the one infinite landscape of upstream:
  // its local x = 0 is at world x = off. The placement of mountains comes from Perlin noise that has the period
  // PERIOD in x, so off mod PERIOD is chosen different for every world (golden ratio steps, random start per launch).
  // off itself is a few million, so that two worlds never overlap in x. Items are planned at world x, and the chunks
  // go out in local x (x - off).
  s.addWorld = (id, density) => {
    const used = new Set([...worlds.values()].map(w => w.n));
    let n = 0;
    while (used.has(n)) n++;
    const phase = ((n * 0.6180339887 + s.r) % 1) * PERIOD;
    worlds.set(id, { n, off: Math.floor((n + 1) * 10 * PERIOD + phase), planTo: -1024, farTo: -1500, density });
  };
  s.removeWorld = id => { worlds.delete(id); };
  s.setDensity = (id, d) => { const w = worlds.get(id); if (w) w.density = d; };

  // The end of a slice. Its polygons are in ink.
  function done(edge) {
    ink[0] = at;
    ink[1] = edge;
    at = 0;
    return true;
  }

  // Plans the next slice of a world and builds what the planner found.
  // Density: below 1 each item is kept with probability density. Above 1 each mountain
  // gets an extra neighbour with probability density - 1. Upstream look = 1.
  s.nearSlice = id => {
    W = worlds.get(id);
    if (!W) return false;
    const a = W.planTo + W.off;
    W.planTo += TW;
    MEM.planmtx = [];  // mountplanner only reads counts it wrote itself in this slice
    const d = W.density, keep = Math.min(1, d);
    at = 2;
    for (const p of mountplanner(a, W.planTo + W.off)) {
      if (p.tag == "distmount" || Math.random() >= keep) continue;  // the far layer makes its own hills
      const start = at;
      try {
        build(p);
        if (p.tag == "mount" && Math.random() < d - 1)
          build({ tag: "mount", x: p.x + (Math.random() - 0.5) * 400, y: Math.min(p.y + Math.random() * 80, 700) });
      } catch (e) {
        at = start;  // a failed item is lost, the rest stays
      }
    }
    return done(W.planTo);
  };

  // The next far hill range of a world, in far coordinates: one per 1000 units, like upstream.
  s.farNext = id => {
    W = worlds.get(id);
    if (!W) return false;
    const x = W.farTo + W.off, y = 280 - Math.random() * 50;
    W.farTo += 1000;
    at = 2;
    try {
      emit("F", x, y, () => Mount.distMount(x, y, Math.random() * 100, {
        hei: 150, len: randChoice([500, 1000, 1500]),
      }));
    } catch (e) {
      at = 2;
    }
    return done(W.farTo);
  };

  return s;
})();
