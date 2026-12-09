// opera-cdp's tab safety net, run by `osascript -l JavaScript` against Opera's own
// scripting dictionary (Chromium's: windows, tabs, URL, mode). That works whether or not
// the CDP port is open, which matters because `on`, `exec` and the VPN guard relaunch an
// Opera that has no port.
//
//   snapshot <file>   write the page URLs of every NORMAL window (private windows are
//                     skipped: never recorded, never reopened) as [[url…]…], front-most
//                     window first. Prints the tab count, never a URL.
//   count             print the current page-tab count (normal windows)
//   reconcile <file>  after a relaunch: reopen every snapshot URL that did not come back,
//                     in its original window when one survived (the current window holding
//                     most of its restored tabs), else in a new window. Back-most window
//                     first, so the front-most ends up in front. Prints counts as JSON.
//
// A "page" is an http(s) or file URL; Opera's own pages (start page, settings) are not
// tabs worth restoring. Duplicates are matched as a multiset: two copies of one URL
// need two restored tabs.
ObjC.import("Foundation");

function pageUrls(win) {
  return win.tabs.url().filter((u) => /^(https?|file):/.test(u));
}

function normalWindows(app) {
  return app.windows().filter((w) => {
    try {
      return w.mode() === "normal";
    } catch (e) {
      return true;
    }
  });
}

function readFile(path) {
  return $.NSString.stringWithContentsOfFileEncodingError(path, $.NSUTF8StringEncoding, null).js;
}

function writeFile(path, text) {
  return $(text).writeToFileAtomicallyEncodingError(path, true, $.NSUTF8StringEncoding, null);
}

function run(argv) {
  const app = Application("Opera");
  const verb = argv[0];
  if (verb === "count") {
    return String(normalWindows(app).reduce((n, w) => n + pageUrls(w).length, 0));
  }
  if (verb === "snapshot") {
    const snap = normalWindows(app).map(pageUrls);
    if (!writeFile(argv[1], JSON.stringify(snap))) throw new Error("cannot write the snapshot");
    return String(snap.reduce((n, w) => n + w.length, 0));
  }
  if (verb === "reconcile") {
    const snap = JSON.parse(readFile(argv[1]));
    const wins = normalWindows(app);
    const cur = wins.map(pageUrls);
    const pool = new Map();
    for (const urls of cur) for (const u of urls) pool.set(u, (pool.get(u) || 0) + 1);
    let total = 0;
    let restored = 0;
    let reopened = 0;
    let failed = 0;
    const plan = snap.map((urls) => {
      const present = [];
      const missing = [];
      for (const u of urls) {
        total += 1;
        const n = pool.get(u) || 0;
        if (n > 0) {
          pool.set(u, n - 1);
          restored += 1;
          present.push(u);
        } else {
          missing.push(u);
        }
      }
      return { present, missing };
    });
    // Windows that came back with no page tab (Opera's bare start page) are reused before
    // a new window is made, so a non-restoring relaunch does not leave empty windows.
    const spare = wins.filter((_w, i) => cur[i].length === 0);
    for (const p of plan.slice().reverse()) {
      if (p.missing.length === 0) continue;
      let target = null;
      let best = 0;
      cur.forEach((urls, i) => {
        const n = p.present.filter((u) => urls.includes(u)).length;
        if (n > best) {
          best = n;
          target = wins[i];
        }
      });
      try {
        if (target === null && spare.length > 0) target = spare.shift();
        if (target === null) {
          // Opera's `make new window` CREATES the window yet THROWS "AppleEvent handler
          // failed" (-10000), and windows.byId() of it throws too (measured on the
          // operator's Opera 2026-12-09, runs 3a/3b: 3/3 failed). So: ignore the throw,
          // let the window appear, then take the fresh front window from windows() (an
          // element of that array takes `make new tab … at`; measured OK) and check it
          // is the new, empty one.
          try {
            app.Window().make();
          } catch (e) {
            // the window is created anyway
          }
          delay(0.5);
          const front = app.windows()[0];
          if (pageUrls(front).length !== 0) throw new Error("no new empty window");
          target = front;
        }
        for (const u of p.missing) {
          // `make new tab … with properties {URL}`: Opera's dictionary rejects JXA's
          // tabs.push(Tab) form (measured 2026-12-09: push 0/4, make 4/4).
          try {
            app.make({ new: "tab", at: target, withProperties: { url: u } });
            reopened += 1;
          } catch (e) {
            failed += 1;
          }
        }
      } catch (e) {
        failed += p.missing.length;
      }
    }
    return JSON.stringify({ total, restored, reopened, failed });
  }
  throw new Error("usage: snapshot <file> | count | reconcile <file>");
}
