// Photographs what runs in the open windows, with a transparent ground.
//   PROMO_WORK=... node promo/film/windows/capture.mjs [NAME,NAME] [--at SECONDS]      -> $PROMO_WORK/film/night/ui/NAME/NNNN.png
// One picture per film frame since the window snapped open. The phone and the old monitor run on film time: one picture per film frame of their shots.
import { createRequire } from "node:module";
import { execFileSync } from "node:child_process";
import { mkdirSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const HERE = dirname(fileURLToPath(import.meta.url)), WORK = process.env.PROMO_WORK;
if (!WORK) throw new Error("set PROMO_WORK");
const puppeteer = createRequire(join(process.env.PROMO_NODE || resolve(WORK, "../node"), "x.js"))("puppeteer-core");
const at = process.argv.indexOf("--at"), only = at < 0 ? null : +process.argv[at + 1], some = process.argv[2] && !process.argv[2].startsWith("--") ? process.argv[2].split(",") : null;
const C = JSON.parse(execFileSync("python3", ["-c", "import json, sys; sys.path.insert(0, sys.argv[1]); import clock as c; print(json.dumps(dict(fps=c.FPS, bpm=c.BPM, bal=c.BALANCE, bank=c.BANK, span=dict(phone=c.SHOTS['cash'], crt=(c.SHOTS['reel'][0], c.SHOTS['okra'][1])))))", join(HERE, "..")]));
const LIFE = 108;                                                                             // pictures of a window that lives in its own time

/** A browser of its own for every worker: a page in the background is never drawn, and its photograph would never come. */
async function page() {
  const b = await puppeteer.launch({ executablePath: process.env.CHROME || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", headless: true, args: ["--allow-file-access-from-files", "--force-color-profile=srgb", "--hide-scrollbars", "--disable-lcd-text"] });
  const p = await b.newPage(), bad = []; p.on("pageerror", e => bad.push(String(e)));
  await p.evaluateOnNewDocument(x => Object.assign(window, x), { SRC: `file://${WORK}/film/night/ui/_src`, BPM: C.bpm, BAL: C.bal, BANK: C.bank });
  await p.goto(`file://${HERE}/windows.html`); await p.evaluate(() => document.fonts.ready); return { b, p, bad };
}
const t0 = Date.now(); let n = 0, todo = null;
await Promise.all([0, 1, 2, 3].map(async () => {
  const { b, p, bad } = await page();
  try {
    todo ||= some || await p.evaluate(() => window.names());
    for (let name; name = todo.shift();) {
      const [width, height] = await p.evaluate(x => window.open_(x), name), dir = join(WORK, "film/night/ui", name), own = C.span[name], from = own ? (own[0] - 1) / C.fps : 0; mkdirSync(dir, { recursive: true }); await p.setViewport({ width, height, deviceScaleFactor: 1 });
      for (const f of only === null ? Array(own ? own[1] - own[0] + 1 : LIFE).keys() : [Math.round(only * C.fps)]) {
        await p.evaluate(async t => { window.render(t); await Promise.all([...document.images].map(i => i.decode().catch(() => { throw new Error("image " + i.src); }))); }, from + f / C.fps); if (bad.length) throw new Error(`${name}: ${bad[0]}`);
        await p.screenshot({ path: join(dir, String(f).padStart(4, "0") + ".png"), omitBackground: true, optimizeForSpeed: true, captureBeyondViewport: false }); n++;
      }
    }
  } finally { await b.close(); }
}));
console.log(`${n} pictures of windows in ${((Date.now() - t0) / 1000).toFixed(1)} s`);
process.exit();                                                                               // Chrome's pipes would keep Node waiting
