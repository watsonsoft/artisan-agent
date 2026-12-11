// Page-script check (#268): load each served HTML page's scripts in node and
// report any syntax or top-level runtime error. No browser: a stub document
// and window answer every property and call. Called by scripts/page-check.sh.
//
// Usage: node page-scripts.js FILE...   (HTML paths; prints one JSON object)
// Prints {"pages": [{"file", "scripts", "error"?}]}; exit 0 always.
'use strict';
const fs = require('fs');
const path = require('path');
const vm = require('vm');

// A stub that stands in for any browser object: every property is another
// stub, every call returns one.
function stub() {
  const f = function () {};
  return new Proxy(f, {
    get(_, k) {
      if (k === Symbol.toPrimitive) return () => '';
      // A stub is a thenable that never settles, so .then() chains run and await waits.
      // 'then' is a stub too, so a .then() chain runs and an await never settles.
      if (k === Symbol.iterator) return function* () {};
      return stub();
    },
    set() { return true; },
    apply() { return stub(); },
    construct() { return stub(); },
  });
}

function scriptsOf(html) {
  const out = [];
  const re = /<script\b([^>]*)>([\s\S]*?)<\/script\s*>/gi;
  let m;
  while ((m = re.exec(html))) {
    const attrs = m[1];
    const type = (/\btype\s*=\s*["']?([^"'\s>]+)/i.exec(attrs) || [])[1];
    if (type && !/^(text|application)\/(x-)?(javascript|ecmascript)$/i.test(type)) continue; // json, templates, modules
    const src = (/\bsrc\s*=\s*["']([^"']+)["']/i.exec(attrs) || /\bsrc\s*=\s*([^\s>]+)/i.exec(attrs) || [])[1];
    out.push({ src, code: m[2] });
  }
  return out;
}

function checkPage(file) {
  const page = { file, scripts: 0 };
  let html;
  try { html = fs.readFileSync(file, 'utf8'); } catch (e) { page.error = 'cannot read: ' + e.message; return page; }
  // Every global the page reads that is not defined is a stub, as the browser
  // supplies them; the page's own top-level declarations live in the context.
  const target = {};
  const sandbox = new Proxy(target, {
    has: (t, k) => typeof k === 'string' || k in t,
    get: (t, k) => (k in t ? t[k] : (typeof k === 'string' && !/^(undefined|NaN|Infinity)$/.test(k) ? stub() : undefined)),
    set: (t, k, v) => { t[k] = v; return true; },
  });
  let ctx;
  try { ctx = vm.createContext(sandbox); } catch (e) { page.error = 'could not build a context: ' + e.message; return page; }
  const queue = [];
  for (const s of scriptsOf(html)) {
    if (s.src) {
      if (/^([a-z]+:)?\/\//i.test(s.src)) continue; // remote: not loaded
      const p = path.resolve(path.dirname(file), s.src.split(/[?#]/)[0]);
      let code;
      try { code = fs.readFileSync(p, 'utf8'); } catch (e) { continue; }
      queue.push({ name: p, code });
    } else if (s.code.trim()) {
      queue.push({ name: file, code: s.code });
    }
  }
  for (const s of queue) {
    page.scripts++;
    try {
      new vm.Script(s.code, { filename: s.name }).runInContext(ctx, { timeout: 2000 });
    } catch (e) {
      const where = (e.stack || '').split('\n').find((l) => l.indexOf(s.name + ':') === 0) || '';
      page.error = `${s.name}: ${e && e.name ? e.name + ': ' : ''}${e && e.message ? e.message : e}` + (where ? ` (${where})` : '');
      return page;
    }
  }
  return page;
}

process.stdout.write(JSON.stringify({ pages: process.argv.slice(2).map(checkPage) }) + '\n');
