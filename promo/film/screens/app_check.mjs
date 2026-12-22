// Does the laptop show the real app? Draws the replica in the state of a screenshot of the running app and writes both.
//   PROMO_WORK=... node promo/film/screens/app_check.mjs SCREENSHOT.png OUT_DIR
// Compare OUT_DIR/replica.png with the screenshot (2560 x 1662 pixels, 1280 x 831 points); app_check.py measures it.
import { createRequire } from "node:module";
import { copyFileSync, mkdirSync, readFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
const HERE = dirname(fileURLToPath(import.meta.url)), WORK = process.env.PROMO_WORK, [shot, out] = process.argv.slice(2); mkdirSync(out, { recursive: true });
const puppeteer = createRequire(join(process.env.PROMO_NODE || resolve(WORK, "../node"), "x.js"))("puppeteer-core"), SRC = join(WORK, "film/ui/_src");
const BOOT = { CLOCK: { fps: 24, bpm: 140 }, SYMBOLS: JSON.parse(readFileSync(join(SRC, "sym/symbols.json"))), SRC: `file://${SRC}`, FONTS: `file://${WORK}/fonts`, LOGO: `file://${resolve(HERE, "../../logo")}` };
const REAL = { idle: true, companies: [{ tile: "N", badge: 5 }, { tile: "OC", badge: 5 }, { tile: "Q", badge: 4 }], on: 0, name: "Nightreel", counts: { Inbox: 1 }, dms: [["", "system", 1]], why: "paused: the owner is away; unattended runs need an API key", pad: 290, top: 264, columns: 3, soon: true,
  agents: [["ceo", "ceo", "sleeping"], ["director", "director", "ready"], ["writer", "writer", "ready"], ["animator", "animator", "ready"], ["editor", "editor", "ready"], ["sound", "sound", "ready"], ["critic", "critic", "ready"], ["publisher", "marketing", "ready"]],
  tiles: [["Shipped this week", "0 items · 0 releases"], ["Live", "Nothing live yet"], ["Spend", "No weekly pace yet.", ["0.00 $LE this week"]], ["Approvals", "1 waiting", ["oldest 1m"]]],
  preview: { kind: "video", ref: "AR-3", by: "you", size: "1212 × 900", length: "4 S", tabs: [["ARTIFACTS", "#6E7C89"]] }, previewWidth: 460, activityHeight: 88, total: 33, log: [] };
const browser = await puppeteer.launch({ executablePath: process.env.CHROME || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", headless: true, args: ["--allow-file-access-from-files", "--force-color-profile=srgb", "--hide-scrollbars", "--disable-lcd-text"] });
try {
  const p = await browser.newPage(); await p.setViewport({ width: 2560, height: 1662, deviceScaleFactor: 1 }); p.on("pageerror", e => console.error(String(e)));
  await p.evaluateOnNewDocument(b => Object.assign(window, b), BOOT); await p.goto(`file://${join(HERE, "laptop.html")}`); await p.evaluate(s => window.renderReal(s), REAL);
  await p.screenshot({ path: join(out, "replica.png") }); copyFileSync(shot, join(out, "real.png")); console.log("replica drawn");
} finally { await browser.close(); }
