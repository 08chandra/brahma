// Photographs the app on the knight's laptop, one picture for every film frame that shows it.
//   PROMO_WORK=... node promo/film/screens/capture.mjs [63-144,200]      -> $PROMO_WORK/film/night/app/NNNN.png, 1664 x 1080
// clock.py says which moment of the app's own time a film frame shows (APP), so the film and the app share one clock. One browser, because it uses the GPU.
import { createRequire } from "node:module";
import { execFileSync } from "node:child_process";
import { mkdirSync, readFileSync, readdirSync, renameSync, rmSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const HERE = dirname(fileURLToPath(import.meta.url)), WORK = process.env.PROMO_WORK;
if (!WORK) throw new Error("set PROMO_WORK");
const puppeteer = createRequire(join(process.env.PROMO_NODE || resolve(WORK, "../node"), "x.js"))("puppeteer-core");
const CLOCK = JSON.parse(execFileSync("python3", ["-c", "import json, sys; sys.path.insert(0, sys.argv[1]); import clock as c; print(json.dumps(dict(fps=c.FPS, bpm=c.BPM, app=c.APP, shots=c.SHOTS)))", join(HERE, "..")]));
const frames = (process.argv[2] || `${CLOCK.shots.boot[0]}-${CLOCK.shots.okra[1]},${CLOCK.shots.cash.join("-")}`).split(",").flatMap(p => { const [a, b = a] = p.split("-").map(Number); return Array.from({ length: b - a + 1 }, (_, i) => a + i); });
const moment = f => { const i = Math.max(1, CLOCK.app.findIndex(p => p[0] > f)), [[a, u], [b, v]] = [CLOCK.app[i - 1], CLOCK.app[i]]; return u + (v - u) * (f - a) / (b - a); };
const SRC = join(WORK, "film/ui/_src"), BOOT = { CLOCK, SYMBOLS: JSON.parse(readFileSync(join(SRC, "sym/symbols.json"))), SRC: `file://${SRC}`, FONTS: `file://${WORK}/fonts`, LOGO: `file://${resolve(HERE, "../../logo")}` };

const browser = await puppeteer.launch({ executablePath: process.env.CHROME || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", headless: true,
  args: ["--allow-file-access-from-files", "--force-color-profile=srgb", "--hide-scrollbars", "--disable-lcd-text", "--disable-accelerated-2d-canvas"] });   // canvases that hop between GPU and CPU do not repeat exactly
const out = join(WORK, "film/night/app"), tmp = `${out}-${process.pid}`, t0 = Date.now(), broken = []; mkdirSync(tmp, { recursive: true }); mkdirSync(out, { recursive: true });
try {
  const p = await browser.newPage(); await p.setViewport({ width: 1664, height: 1080, deviceScaleFactor: 1 });
  p.on("pageerror", e => broken.push(String(e))); p.on("console", m => m.type() === "error" && broken.push(m.text()));
  await p.evaluateOnNewDocument(b => Object.assign(window, b), BOOT); await p.goto(`file://${join(HERE, "laptop.html")}`);
  for (const f of frames) {
    await p.evaluate(n => window.render(n), moment(f)); if (broken.length) throw new Error(`frame ${f}: ${broken[0]}`);
    await p.screenshot({ path: join(tmp, String(f).padStart(4, "0") + ".png"), optimizeForSpeed: true, captureBeyondViewport: false });
  }
  for (const n of readdirSync(tmp)) renameSync(join(tmp, n), join(out, n));                    // a reader never sees half a file
  console.log(`${frames.length} pictures of the app in ${((Date.now() - t0) / 1000).toFixed(1)} s`);
} finally { rmSync(tmp, { recursive: true, force: true }); await browser.close(); }
process.exit();                                                                               // Chrome's pipes would keep Node waiting
