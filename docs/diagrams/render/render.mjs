// Renders every source in docs/diagrams/src into three pictures. A source is either Mermaid
// (<name>.mmd, laid out automatically) or a hand-placed SVG (<name>.svg, for the overview
// pictures where every box sits exactly where I put it). In an SVG source,
// <icon name="logos:aws-ec2" x="10" y="20" size="48"/> is swapped for that icon.
//   svg/<name>.svg  vector, keeps the moving arrows (CSS animation)
//   png/<name>.png  still picture at 2x, for slides and submission
//   gif/<name>.gif  the moving arrows as a looping GIF (only for diagrams with animated edges)
// and records a SHA-256 of each source in manifest.json, so docs/diagrams/render/check_diagrams.py
// can tell when a source changed without its pictures being redrawn.
//
// Usage (inside the render image, see docs/diagrams/render/render-diagrams.sh):
//   node render.mjs <diagrams dir>              only sources whose hash changed
//   node render.mjs <diagrams dir> --all        every source
//   node render.mjs <diagrams dir> big_picture  just these names

import { createHash } from "node:crypto";
import { existsSync, mkdirSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

import gifenc from "gifenc";
import { chromium } from "playwright";
import pngjs from "pngjs";

const { GIFEncoder, applyPalette, quantize } = gifenc;
const { PNG } = pngjs;

const here = dirname(fileURLToPath(import.meta.url));
const require = createRequire(import.meta.url);

// One loop of the moving dashes: the dash pattern is 16 px long, data edges move it in
// 0.4 s and signal edges in 0.8 s, so 16 frames 50 ms apart loop both without a jump.
const FRAMES = 16;
const FRAME_MS = 50;
const GIF_SCALE = 1.5;
const PNG_SCALE = 2;

const args = process.argv.slice(2);
const root = args.find((a) => !a.startsWith("--") && existsSync(a));
if (!root) {
  console.error("usage: node render.mjs <docs/diagrams dir> [--all] [names...]");
  process.exit(2);
}
const renderAll = args.includes("--all");
const only = args.filter((a) => !a.startsWith("--") && a !== root);

const srcDir = join(root, "src");
const manifestPath = join(root, "manifest.json");
const manifest = existsSync(manifestPath) ? JSON.parse(readFileSync(manifestPath, "utf8")) : {};
const theme = JSON.parse(readFileSync(join(here, "theme.json"), "utf8"));
for (const sub of ["png", "svg", "gif"]) mkdirSync(join(root, sub), { recursive: true });

const sha = (text) => createHash("sha256").update(text).digest("hex");
// A change to the theme or this script redraws everything.
const renderer = sha(["render.mjs", "theme.json"].map((f) => readFileSync(join(here, f), "utf8")).join("\n"));
const stale = manifest._renderer !== renderer;
const isAnimated = (text) => /animation\s*:/.test(text);

const sources = readdirSync(srcDir)
  .filter((f) => f.endsWith(".mmd") || f.endsWith(".svg"))
  .map((f) => ({ name: f.slice(0, -4), kind: f.slice(-3), text: readFileSync(join(srcDir, f), "utf8") }))
  .filter(({ name, text }) => {
    if (only.length) return only.includes(name);
    if (renderAll || stale) return true;
    const entry = manifest[name];
    return !entry || entry.sha256 !== sha(text);
  });

if (!sources.length) {
  console.log("Every diagram is up to date.");
  process.exit(0);
}

const browser = await chromium.launch();
const page = await browser.newPage({ deviceScaleFactor: PNG_SCALE });
await page.setContent(
  "<!doctype html><html><body style='margin:0;background:#ffffff'><div id='out'></div></body></html>",
);
page.on("console", (m) => {
  if (["error", "warning"].includes(m.type())) console.error(`  browser: ${m.text().slice(0, 200)}`);
});
await page.addScriptTag({ path: require.resolve("mermaid/dist/mermaid.min.js") });
await page.evaluate(
  ({ config, packs }) => {
    window.mermaid.initialize({ ...config, startOnLoad: false });
    window.mermaid.registerIconPacks(packs.map(({ name, icons }) => ({ name, icons })));
  },
  {
    config: theme,
    packs: [
      { name: "logos", icons: require("@iconify-json/logos/icons.json") },
      { name: "mdi", icons: require("@iconify-json/mdi/icons.json") },
    ],
  },
);

const iconPacks = {
  logos: require("@iconify-json/logos/icons.json"),
  mdi: require("@iconify-json/mdi/icons.json"),
};
const attr = (tag, key) => (tag.match(new RegExp(`\\b${key}="([^"]*)"`)) || [])[1];
// Swaps each <icon .../> in a hand-placed SVG for the icon's own drawing, scaled to fit
// a size x size square at x, y.
function inlineIcons(text) {
  return text.replace(/<icon\s+name="[^>]*\/>/g, (tag) => {
    const [pack, icon] = attr(tag, "name").split(":");
    const set = iconPacks[pack];
    const data = set?.icons[icon];
    if (!data) throw new Error(`unknown icon ${pack}:${icon}`);
    const w = data.width ?? set.width ?? 24;
    const h = data.height ?? set.height ?? 24;
    const fill = attr(tag, "color") ? ` color="${attr(tag, "color")}"` : "";
    return `<svg x="${attr(tag, "x")}" y="${attr(tag, "y")}" width="${attr(tag, "size")}" height="${attr(tag, "size")}" viewBox="0 0 ${w} ${h}"${fill}>${data.body}</svg>`;
  });
}

let failed = 0;
for (const { name, kind, text } of sources) {
  try {
    const svg = await page.evaluate(async ({ id, kind, text }) => {
      const { svg } = kind === "svg" ? { svg: text } : await window.mermaid.render(id, text);
      const out = document.getElementById("out");
      out.innerHTML = svg;
      const el = out.querySelector("svg");
      el.style.background = "#ffffff";
      // Mermaid sizes the svg with max-width; pin it to its natural size so the
      // screenshot is the drawing at 1:1.
      const box = el.viewBox.baseVal;
      el.removeAttribute("style");
      el.setAttribute("width", Math.ceil(box.width));
      el.setAttribute("height", Math.ceil(box.height));
      el.style.background = "#ffffff";
      el.style.display = "block";
      return out.innerHTML;
    }, { id: `d_${name}`, kind, text: kind === "svg" ? inlineIcons(text) : text });
    writeFileSync(join(root, "svg", `${name}.svg`), svg);

    const el = page.locator("#out > svg");
    await page.evaluate(() => document.getAnimations().forEach((a) => { a.pause(); a.currentTime = 0; }));
    await el.screenshot({ path: join(root, "png", `${name}.png`) });

    const animated = isAnimated(text);
    if (animated) await writeGif(name);
    manifest[name] = { sha256: sha(text), animated };
    console.log(`ok    ${name}${animated ? " (animated)" : ""}`);
  } catch (err) {
    failed += 1;
    console.error(`FAIL  ${name}: ${String(err.message || err).split("\n")[0]}`);
  }
}
await browser.close();

if (!failed && (renderAll || stale || !only.length)) manifest._renderer = renderer;
const sorted = Object.fromEntries(Object.keys(manifest).sort().map((k) => [k, manifest[k]]));
writeFileSync(manifestPath, `${JSON.stringify(sorted, null, 2)}\n`);
process.exit(failed ? 1 : 0);

async function writeGif(name) {
  const gifPage = await browser.newPage({ deviceScaleFactor: GIF_SCALE });
  const svg = readFileSync(join(root, "svg", `${name}.svg`), "utf8");
  await gifPage.setContent(`<!doctype html><html><body style="margin:0;background:#fff">${svg}</body></html>`);
  const shot = gifPage.locator("svg").first();
  const frames = [];
  for (let i = 0; i < FRAMES; i += 1) {
    await gifPage.evaluate((t) => document.getAnimations().forEach((a) => { a.pause(); a.currentTime = t; }), i * FRAME_MS);
    frames.push(PNG.sync.read(await shot.screenshot()));
  }
  await gifPage.close();

  // One palette for every frame, so colours don't flicker between frames. Only the
  // dashes move, so every frame after the first keeps just the pixels that changed and
  // marks the rest transparent: the GIF stays a fraction of the size.
  const { width, height } = frames[0];
  const sample = new Uint8Array(width * height * 4 * 2);
  sample.set(frames[0].data, 0);
  sample.set(frames[Math.floor(FRAMES / 2)].data, width * height * 4);
  const palette = quantize(sample, 127);
  const clear = palette.length;
  palette.push([255, 0, 255]);
  const gif = GIFEncoder();
  let previous = null;
  for (const frame of frames) {
    const index = applyPalette(frame.data, palette.slice(0, clear));
    const out = previous ? index.map((v, i) => (v === previous[i] ? clear : v)) : index;
    gif.writeFrame(out, width, height, {
      palette,
      delay: FRAME_MS,
      repeat: 0,
      transparent: Boolean(previous),
      transparentIndex: clear,
      dispose: 1,
    });
    previous = index;
  }
  gif.finish();
  writeFileSync(join(root, "gif", `${name}.gif`), gif.bytes());
}
