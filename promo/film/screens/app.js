// The real app on the knight's laptop: Mission Control, rebuilt from Sources/BrahmaApp (BrahmaTheme, TopBar, Sidebar, CompanyRail,
// MissionControlView, ResultsStrip, PreviewPane, ActivityFeedView) with the same fonts, sizes, colours and wording.
// app_check.mjs draws it in the state of a screenshot of the running app and measures the difference.
// Left out: the "map view coming soon" chip and the demo-home warnings. Everything is in points; laptop.html scales it.
"use strict";
// ---------------------------------------------------------------- time and small tools; capture.mjs hands in CLOCK (from clock.py), SYMBOLS, SRC, FONTS and LOGO
/** First picture that shows a beat as landed, in the app's own time. */
const hit = b => Math.round(1 + b * 60 / CLOCK.bpm * CLOCK.fps);
const clamp = (x, a = 0, b = 1) => Math.min(Math.max(x, a), b), prog = (f, a, b) => clamp((f - a) / (b - a)), out = (t, n = 3) => 1 - (1 - clamp(t)) ** n;
/** Repeatable noise in 0..1 for an integer pair. */
const rnd = (i, s = 0) => { let h = (i * 374761393 + s * 668265263 + 1274126177) | 0; h = Math.imul(h ^ h >>> 13, 1274126177); h ^= h >>> 16; h = Math.imul(h, 2246822519); return ((h ^ h >>> 13) >>> 0) / 2 ** 32; };
const num = n => Math.round(n).toLocaleString("en-US");
// Pictures become canvases at once: Chrome keeps shrunken decodes of an <img>, so a frame would depend on the frames before it.
const _img = {}, load = src => _img[src] ||= new Promise((ok, no) => { const im = new Image(); im.onload = () => { const c = document.createElement("canvas"); c.width = im.width; c.height = im.height; c.getContext("2d").drawImage(im, 0, 0); ok(c); }; im.onerror = () => no(new Error("missing " + src)); im.src = src; });
const ready = new FontFace("Inter", `url("${FONTS}/inter/Inter.ttf")`, { weight: "100 900" }).load().then(f => document.fonts.add(f));
/** Page entry: capture.mjs calls window.render(frame). */
function start(prepare, draw) { let p; window.render = async f => { await ready; await (p ||= prepare()); await draw(f); }; }

// ---------------------------------------------------------------- colours, symbols, labels, buttons
const C = { bg0: "#0E1217", bg1: "#141A21", bg2: "#1A2129", bg3: "#212A33", bg4: "#2A3540", line: "#2F3A45", strong: "#3D4A57", t0: "#E6EBF0", t1: "#A7B3BF", t2: "#6E7C89",
  accent: "#2D72D2", running: "#32A467", ready: "#4C90F0", blocked: "#E76A6E", sleeping: "#6E7C89", warning: "#EC9A3C", violet: "#C774E8" };
const esc = s => String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;"), SYM = {};
/** A system symbol at `size` points, in a box `box` points wide. */
const icon = (n, size, color, box = 0) => { const [w, h, s] = SYMBOLS[n], k = size / s; return `<span class="ib" style="${box ? `width:${box}px` : ""}"><i style="width:${w * k}px;height:${h * k}px;background:${color};-webkit-mask-image:url(${SYM[n]})"></i></span>`; };
const dot = (c, d = 6) => `<b class="dot" style="width:${d}px;height:${d}px;background:${c}"></b>`;
const caps = (s, c = C.t2) => `<span class="caps" style="color:${c}">${esc(s)}</span>`;
const mono = (s, c = C.t1, fill = C.bg4) => `<span class="mc" style="color:${c};background:${fill}">${esc(s)}</span>`;
const chip = (s, c, up = true) => `<span class="sc" style="color:${c};border-color:${c};background:${c}26">${dot(c, 5)}<em${up ? "" : ' class="low"'}>${esc(s)}</em></span>`;
const button = (s, sym, cls = "") => `<span class="bt ${cls}">${sym ? icon(sym, cls === "wide" ? 11 : 9, "currentColor") : ""}${esc(s)}</span>`;
const seg = (opts, on) => `<span class="seg">${opts.map((o, i) => `<b class="${i === on ? "on" : ""}">${o}</b>`).join("")}</span>`;

// ---------------------------------------------------------------- the parts of the window
const rail = (s) => `<div id="rail">${s.companies.map((c, i) => `<div class="tile ${i === s.on ? "on" : ""}" style="top:${8 + i * 46}px">${i === s.on ? '<u></u>' : ""}<div>${c.tile}<b class="live"></b>${c.badge ? `<b class="badge">${c.badge}</b>` : ""}</div></div>`).join("")}<div class="more">${icon("plus.rail", 12, C.t1)}</div></div>`;
const NAV = [["Mission Control", "square.grid.2x2"], ["Activity", "list.bullet.rectangle"], ["Agents", "person.3"], "Work", ["Backlog", "list.bullet.indent"], ["Board", "rectangle.split.3x1"], ["Releases", "shippingbox"], ["Merge queue", "arrow.triangle.merge"],
  ["Handbook", "book.closed"], ["Resources", "paperclip"], ["Budget", "gauge"], ["Inbox", "tray"], ["Grants", "key", 1], ["Digest", "doc.text", 1], "Settings", ["Company", "slider.horizontal.3"], ["Backups", "externaldrive"], ["What needs your approval", "checkmark.shield"], "Channels"];
const count = n => n ? mono(n, "#fff", C.accent) : "";
const sidebar = s => `<div id="side">${NAV.map((r, i) => typeof r === "string" ? `<div class="sh">${caps(r)}</div>`
  : `<div class="row ${i ? "" : "on"}">${r[2] ? '<span style="width:12px"></span>' : ""}${icon(r[1], 10, i ? C.t2 : C.accent, 18)}<span class="g">${r[0]}</span>${count(s.counts[r[0]])}</div>`).join("")}
  <div class="row new"><span class="gl">#</span><span class="g">general</span></div><div class="sh"><span class="caps g" style="color:${C.t2}">Direct messages</span><span class="pl">${icon("plus", 10, C.t1)}</span></div>
  ${s.dms.map(([g, n, k]) => `<div class="row ${k ? "new" : ""}"><span class="gl">${g}</span><span class="g">${n}</span>${count(k)}</div>`).join("")}</div>`;
const meter = u => u ? `<span class="use"><s>5H</s> ${u[0]}% ${"▮".repeat(u[1])}<s>${"▯".repeat(5 - u[1])}</s></span><span class="use"><s>·</s></span><span class="use"><s>7D</s> ${u[2]}%</span><span class="use"><s>·</s></span><span class="use"><s>RESETS</s></span><span class="use">${u[3]}</span>` : `<span class="use"><s>USAGE</s></span><span class="use"><s>NO DATA</s></span>`;
const STATES = ["running", "ready", "blocked", "sleeping"];
const topbar = s => `<div id="top"><div class="lights ${s.idle ? "idle" : ""}"><b></b><b></b><b></b></div>
  <div class="r1"><span class="co">${esc(s.name)}</span>${seg(["LOW", "BALANCED", "MAX"], 2)}<span class="cc">${STATES.map(k => { const n = s.agents.filter(a => a[2] === k).length; return `<span>${dot(C[k])}<b style="color:${n ? C[k] : C.t2}">${n}</b>${caps(k, C.t1)}</span>`; }).join("")}</span>
  <span class="sp"></span><span class="find">${icon("magnifyingglass", 10, C.t2)}<em>Search messages</em></span><span class="slide">${icon("slider.horizontal.3", 11, C.t1)}</span>${button("Pause company", "pause.fill")}${button("STOP EVERYTHING", "stop.fill", "stop")}</div>
  <div class="r2"><span class="spr" style="color:${s.sprint ? C.t1 : C.t2}">${esc(s.sprint || "No active sprint")}</span><span class="au">${caps("Autonomy")}${seg(["EVERYTHING", "IMPORTANT", "AUTO"], 2)}</span><span class="sp"></span>${s.why ? `<span class="why">${icon("questionmark.circle.fill", 10, C.warning)}<em>WHY: ${esc(s.why)}</em></span>` : ""}<span class="mt">${meter(s.usage)}</span></div></div>`;
const results = s => `<div class="rh"><span class="pt">RESULTS</span><span class="sp"></span>${button("What next?")}${button("Show the timeline")}</div>
  <div class="tiles">${s.tiles.map(([t, v, l = []], i) => `<div class="ti">${caps(t)}<strong>${esc(v)}</strong>${l.map(x => `<small>${esc(x)}</small>`).join("")}${i ? "" : `<span class="ex">${icon("square.and.arrow.up", 9, C.t1)}</span>`}</div>`).join("")}</div>`;
const panel = (cls, title, acc, body, style = "") => `<div class="panel ${cls}" style="${style}"><div class="ph"><span class="pt">${title}</span><span class="sp"></span>${acc}</div><div class="pb">${body}</div></div>`;
const preview = (s, w) => {
  const p = s.preview, web = p.kind === "web";
  return panel("pv", "PREVIEW", web ? mono("RUNNING", C.running) : mono(p.ref, C.t2),
    `<div class="show"><div>${icon("magnifyingglass", 11, C.t2)}<em>Search or ask…&nbsp; ENG-142 · blocked · by @cto · this week · or a question</em></div></div>
     <div class="tabs">${p.tabs.map(([n, c], i) => `<span class="${i ? "" : "on"}">${dot(c)}${n}</span>`).join("")}</div>
     <div class="ah">${web ? `${button("Restart", "arrow.clockwise", "wide")}${button("Open in Browser", "safari", "wide")}<span class="path">/</span>${mono("VIEWPORT · DESKTOP", C.t0, "none")}`
       : `<span class="pick">${icon("chevron.down", 12, C.t0)}${p.ref}</span>${chip("Video", C.t2)}${chip("By " + p.by, p.by === "you" ? C.accent : C.t1)}<span class="sp"></span>${button("Reveal in Finder", "folder", "wide")}`}</div>` +
    (web ? `<div class="built">${icon("exclamationmark.triangle.fill", 9, C.warning)}<em>AGENT-BUILT CONTENT · ${p.by}</em></div><div class="lp">Live page — not gated for runtime-built text</div><div class="page">${p.page}</div><div class="amber"></div>`
         : `<div class="stage"><canvas id="film"></canvas></div><div class="foot">${mono(p.size, C.t2, C.bg3)}${mono(p.length, C.t2, C.bg3)}<span class="sp"></span>${mono("PHONE FRAME", C.t1, C.bg3)}</div>`), `width:${w}px`);
};
const agents = s => panel("map", "AGENT MAP", s.soon ? mono("MAP VIEW COMING SOON") : "", `<div class="grid"><div class="cards" style="grid-template-columns:repeat(${s.columns},1fr)">${s.agents.map(([h, r, st]) => `<div class="card" style="border-color:${C[st]}B3"><div><b style="border-color:${C[st]}"></b>@${h}</div><p>${r}</p>${chip(st, C[st], false)}</div>`).join("")}</div></div>`, "flex:1");
const KIND = { message: ["bubble.left", C.ready], start: ["play.circle", C.running], end: ["flag.checkered", C.t1], tool: ["wrench.and.screwdriver", C.t2], state: ["arrow.triangle.swap", C.violet], work: ["checklist", C.accent], preview: ["play.rectangle", C.running], release: ["shippingbox", C.running], merge: ["arrow.triangle.merge", C.running], error: ["exclamationmark.triangle", C.blocked] };
const activity = s => panel("act", "ACTIVITY", `<span class="pop ${s.idle ? "idle" : ""}">All<b>${icon("chevron.up.chevron.down", 8, s.idle ? "#B9BEC4" : "#fff")}</b></span>${mono(s.total)}`,
  `<div class="log">${s.log.map(([t, k, x, hot]) => `<div class="${hot ? "hot" : ""}"><time>${t}</time>${icon(KIND[k][0], 10, KIND[k][1], 14)}<span>${esc(x)}</span></div>`).join("")}</div>`, `height:${s.activityHeight}px`);
/** The whole window as HTML. `s.pad` is the height of what a real run shows above the results (banners, set-up card). */
const windowHTML = s => topbar(s) + rail(s) + sidebar(s) + `<div id="detail">${s.pad ? `<div style="height:${s.pad}px;flex:none"></div>` : ""}${results(s)}<div class="split" style="${s.top ? `flex:none;height:${s.top}px` : ""}">${preview(s, s.previewWidth)}<div class="vr"></div>${agents(s)}</div><div class="hr"></div>${activity(s)}</div>`;

// ---------------------------------------------------------------- the three companies
const T = f => { const t = 6 * 3600 + 12 * 60 + 4 + (f - 1) / CLOCK.fps, z = n => String(Math.floor(n)).padStart(2, "0"); return `${z(t / 3600)}:${z(t / 60 % 60)}:${z(t % 60)}`; };
const every = (from, to, step) => Array.from({ length: Math.round((to - from) / step) + 1 }, (_, i) => hit(from + i * step));
const done = (at, f) => at.filter(t => t <= f).length;
// [cell of the film sheet, title, how far down the 16:9 window sits in the 4:3 picture (0..1)]
const FILMS = [[7, "Whale over the dunes", 0.15], [0, "Tiger, aisle 5", 0.15], [6, "The fox reads the news", 0.1], [9, "Big cat, small city", 0], [13, "Penguin board meeting", 0.45], [12, "Grandma takes the rocket", 0], [8, "Octopus plays Chopin", 0.1], [1, "Astronaut at low tide", 0.08],
  [11, "Last train, jellyfish", 0.1], [2, "Goldfish over the city", 0], [5, "Blossom volcano", 0.35], [3, "Marble kickflip", 0.04], [10, "Glass stag", 0], [15, "Elephant on ice", 0.15], [4, "Dancer, 40 m down", 0.15], [14, "Umbrella on fire", 0.1]];
const SHIRTS = [["Okra flower", 38], ["Melting sun", 42], ["Knight", 44], ["Panther", 48], ["Bolt", 40], ["Moon", 42], ["Swan", 44], ["Koi", 46], ["Cactus king", 38], ["Toadstool", 38], ["Marble", 48], ["Check heart", 36]];
const CUTS = [...every(5, 12, .5)], DROPS = [...every(6, 7, .5), ...every(12, 16, .5)], MERGES = [...every(7, 8, .5), ...every(16, 20, .5)], SIGNS = [...every(7, 8, .25), ...every(16, 20, .25)];
const DROP = [3, 2, 4, 10, 1, 7, 5, 8, 6, 9, 0, 11];                                           // the shirts in the order they come out
const film = f => FILMS[Math.max(done(CUTS, f) - 1, 0) % FILMS.length], drop = f => DROP[Math.max(done(DROPS, f) - 1, 0) % 12];

// The shop on the page: drop 04, three pieces, photographed on people; the newest stands large.
const PIECES = [["Knight hoodie", 128, "knight"], ["Koi tee", 48, "koi"], ["Moon tee", 48, "moon"]];
function shopPage(f) {
  const k = Math.max(done(DROPS, f) - 1, 0), at = i => PIECES[(k + i) % 3], sold = 40 + Math.max(0, Math.floor((f - 52) * .255)), pic = ([n, , p]) => `<img src="${SRC}/tee_${p}.jpg" alt="${n}">`;
  return `<div class="shop"><header><b>Okra Club</b><span>Drop 04</span><span>Archive</span><i>Bag 2</i></header>
    <main><section>${pic(at(0))}<h1>${at(0)[0]}</h1><p>$${at(0)[1]}</p><u>Add to bag</u></section>
    <aside>${[1, 2].map(i => `<div>${pic(at(i))}<p><b>${at(i)[0]}</b>$${at(i)[1]}</p></div>`).join("")}</aside></main><footer>${num(sold)} sold today</footer></div>`;
}
const CHATS = [["Where is my parcel?", "Out for delivery. It arrives before noon."], ["Can I change the size?", "Done. The medium ships today."], ["I was charged twice.", "Refunded $42. Sorry about that."], ["Do you ship to Norway?", "Yes, in three days. Here is the link."]];
const BIRD = `<svg viewBox="0 0 32 32" width="18" height="18"><path fill="#8FB8FF" d="M3 17c6 1 9-1 11-5 1-4 4-7 8-7 2 0 4 1 5 3l3 1-3 2c0 8-5 15-13 15-3 0-6-1-8-3 3 0 5-1 7-2-5 0-8-1-10-4z"/><circle cx="23" cy="9" r="1.3" fill="#0B1220"/></svg>`;
function birdPage(f) {
  const n = done(SIGNS, f), [q, a] = CHATS[Math.floor(n / 2) % CHATS.length], teams = 1204 + n;
  return `<div class="bird"><header>${BIRD}<b>Queuebird</b><span>Product</span><span>Pricing</span><span>Docs</span><i>Sign in</i></header>
    <main><section><h1>Support,<br>answered in<br>4 seconds.</h1><p>$29 a month. No queue.</p><u>Start free trial</u></section>
    <aside><div class="q">${q}</div><div class="a">${a}</div><small>Answered in 4 s</small></aside></main><footer><b>${num(teams)}</b> teams pay for Queuebird<em>+1 just now</em></footer></div>`;
}

// ---------------------------------------------------------------- what the companies ship
// A piece of work keeps its number for good: TITLES[c][i] is number FIRST[c] + i. Three went out before the film begins, then one on every frame of SHIPS[c].
// The newest number is also the count in the Results, and the activity is written from the same list, so whoever stops the film finds that it adds up.
const KEY = ["NIGHT", "OKRAC", "QUEUE"], FIRST = [38, 86, 202], SHIPS = [CUTS, DROPS, MERGES], TITLES = [
  ["Moth at the night kiosk", "Snow in the living room", "The last payphone", ...FILMS.map(t => t[1])],
  ["Size guide in centimetres", "Free returns", "Restock the moon tee", ...DROP.map(k => SHIRTS[k][0] + " tee")],
  ["Team inbox", "Faster search", "Reply in any language", "Refunds in one tap", "Undo a sent reply", "Order status in the chat", "Answer before they ask", "Say sorry only once", "Voice messages", "Sign in by email link", "Hand over to a person",
    "Weekly report by email", "Look up any invoice", "Quiet hours", "Dark mode"]];
const newest = (c, f) => FIRST[c] + 2 + done(SHIPS[c], f), shipped = (c, f) => [0, 1, 2].map(i => newest(c, f) - i).map(n => `${KEY[c]}-${n} ${TITLES[c][n - FIRST[c]]}`);
const sha = n => Array.from({ length: 7 }, (_, i) => "0123456789abcdef"[Math.floor(16 * rnd(n, i + 7))]).join("");
/** What the activity says about item n of a company, called t: that it is there, that it is done, and then one line of office life. */
const LINES = [
  (n, t, next) => [["preview", `AR-${n} published by @editor: ${t}`], ["work", `NIGHT-${n} In review → Done`], [["message", `#general @critic: AR-${n} passes. Post it.`], ["message", `#general @director: Next up: ${next}.`], ["start", "@animator turn started"],
    ["end", `@sound turn succeeded: scored ${next}`], ["tool", "@writer Write"], ["message", `#general @publisher: AR-${n} is up on every channel.`]][n % 6]],
  (n, t) => [/ tee$/.test(t) && n > FIRST[1] + 2 ? ["preview", `AR-${n} published by @designer: ${t}, front`] : ["end", `@store turn succeeded: ${t}`], ["merge", `OKRAC-${n} merged into main (${sha(n)})`], [["message", "#general @ads: The new drop is live on every channel."],
    ["tool", "@store Edit"], ["end", "@photo turn succeeded: six product shots"], ["message", `#general @printer: ${t} is on the press, 60 pieces.`], ["message", "#general @shipping: 214 parcels out this morning."], ["start", "@designer turn started"]][(n + 4) % 6]],
  (n, t) => [["end", `@eng-${1 + n % 2} turn succeeded: ${t}`], ["merge", `QUEUE-${n} merged into main (${sha(n)})`], [["end", "@qa turn succeeded: 212 checks pass"], ["message", "#general @growth: 38 trials started since midnight."], ["tool", "@eng-2 Edit"],
    ["message", "#general @care: Queue is at zero."], ["message", "#general @sales: Harbor Books signed, 40 seats."], ["start", "@cto turn started"], ...["building", "deploying", "smoke testing"].map(s => ["release", `R-58 (release 3.3.0): ${s}`])][(n - FIRST[2]) % 9]]];
/** The activity of company c, oldest first: [frame, kind, text]. An item's first two lines come with it, the third on the off beat. */
const EVENTS = SHIPS.map((at, c) => [-170, -113, -56, ...at].flatMap((f, i) => LINES[c](FIRST[c] + i, TITLES[c][i], TITLES[c][i + 1]).map(([k, x], j) => [i < 3 ? f + 19 * j : f + [0, 0, 3][j], k, x])));

const CO = [
  { name: "Nightreel", tile: "N", badge: 2, sprint: f => `Sprint 6 · active · ${30 + done(CUTS, f)}/48 done`, counts: { Releases: 1, Inbox: 2 }, dms: [["@", "ceo", 2], ["@", "critic", 0], ["@", "director", 0]], usage: [38, 2, 26, "09:00"],
    agents: [["ceo", "ceo"], ["director", "director"], ["writer", "writer"], ["animator", "animator"], ["editor", "editor"], ["sound", "sound"], ["critic", "critic"], ["publisher", "marketing"]],
    tiles: f => [["Shipped this week", `${newest(0, f)} items · 12 releases`, shipped(0, f)], ["Live", "Live, main check passed", ["nightreel 1.4.0 (R-12)"]], ["Spend", "38% used · 41% allowed by now", ["212.40 $LE this week"]], ["Approvals", "Nothing waiting"]],
    preview: f => ({ kind: "video", ref: `AR-${newest(0, f)}`, by: "@editor", size: "1920 × 1080", length: "4 S", tabs: [["ARTIFACTS", C.t2], ["CHANGES", C.running]] }) },
  { name: "Okra Club", tile: "OC", badge: 5, sprint: f => `Sprint 11 · active · ${84 + done(DROPS, f)}/96 done`, counts: { Releases: 2, "Merge queue": 3, Inbox: 5 }, dms: [["@", "ceo", 1], ["@", "designer", 3], ["@", "shipping", 0]], usage: [44, 2, 31, "09:00"],
    agents: [["ceo", "ceo"], ["designer", "designer"], ["printer", "production"], ["store", "engineer"], ["photo", "photographer"], ["shipping", "operations"], ["ads", "marketing"], ["care", "support"]],
    tiles: f => [["Shipped this week", `${newest(1, f)} items · 31 releases`, shipped(1, f)], ["Live", "Live, main check passed", ["shop 2.9.0 (R-31)", "preview shop running"]], ["Spend", "44% used · 47% allowed by now", ["318.75 $LE this week"]], ["Approvals", "Nothing waiting"]],
    preview: f => ({ kind: "web", by: "@store", page: shopPage(f), tabs: [["SHOP", C.running], ["CHANGES", C.running], ["ARTIFACTS", C.t2]] }) },
  { name: "Queuebird", tile: "Q", badge: 3, sprint: f => `Sprint 23 · active · ${60 + done(MERGES, f)}/72 done`, counts: { Releases: 4, "Merge queue": 2, Inbox: 3 }, dms: [["@", "cto", 3], ["@", "ceo", 0], ["@", "sales", 0]], usage: [52, 3, 29, "09:00"],
    agents: [["ceo", "ceo"], ["cto", "cto"], ["eng-1", "engineer"], ["eng-2", "engineer"], ["qa", "qa"], ["growth", "marketing"], ["sales", "sales"], ["care", "support"]],
    tiles: f => [["Shipped this week", `${newest(2, f)} items · 57 releases`, shipped(2, f)], ["Live", "Live, main check passed", ["queuebird 3.2.0 (R-57)", "preview app running"]], ["Spend", "52% used · 55% allowed by now", ["406.10 $LE this week"]], ["Approvals", "Nothing waiting"]],
    preview: f => ({ kind: "web", by: "@eng-1", page: birdPage(f), tabs: [["APP", C.running], ["CHANGES", C.running], ["ARTIFACTS", C.t2]] }) }];

const OPEN = hit(5), SWITCH = [[hit(6), 1], [hit(7), 2], [hit(8), 0], [hit(12), 1], [hit(16), 2]];
/** The company on screen at frame f, and the frame it came on. */
const onAt = f => SWITCH.reduce((a, [t, c]) => f >= t ? [c, t] : a, [0, OPEN]);
/** What an agent is doing: they wake one after another as the app opens; later most of them run, and now and then one rests. */
function agentState(c, i, f) {
  if (f < OPEN) return "ready"; if (c === 0 && f < OPEN + 1 + i) return "ready";
  return rnd(c * 97 + i * 13, Math.floor((f + i * 5) / 13)) < .17 ? "ready" : "running";
}
function stateAt(f) {
  const [on] = onAt(f), c = CO[on], ev = EVENTS[on], n = ev.filter(e => e[0] <= f).length, rows = ev.slice(Math.max(0, n - 7), n);
  return { companies: CO, on, name: c.name, sprint: c.sprint(f), usage: c.usage, counts: c.counts, dms: c.dms, agents: c.agents.map(([h, r], i) => [h, r, agentState(on, i, f)]), columns: 2, tiles: c.tiles(f), preview: c.preview(f),
    log: rows.map(([t, k, x], i) => [T(t), k, x, i === rows.length - 1 && f - t < 14]), total: 1180 + 311 * on + n, activityHeight: 128, previewWidth: 478 };
}
