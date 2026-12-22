// Genera gli avatar HUD di ORBITA per gli agenti nuovi (quelli "di riserva").
//
//   node scripts/avatar/genera-avatar.mjs            tutti
//   node scripts/avatar/genera-avatar.mjs comet moon solo alcuni
//
// Serve Playwright con Chromium. Per aggiungere un'icona: una voce in ICONE
// qui sotto, un caso in `AgentMascot` (AgentAvatarView.swift), il suo colore in
// BrandPalette.swift e la traduzione del nome in Localizable.xcstrings.
//
// Il disegno sta in un quadrato 240x240 con centro (120,120); il simbolo resta
// entro circa 64 punti dal centro, come negli avatar della squadra iniziale.

import { createRequire } from "node:module";
import { mkdirSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const AMBRA = "#FFB547";
const SFONDO = "#08121E";
const LATI = { "1x": 360, "2x": 720, "3x": 1080 };
const ASSETS = join(
  dirname(fileURLToPath(import.meta.url)),
  "../../Packages/OsaurusCore/Resources/Assets.xcassets",
);

const rad = (g) => (g * Math.PI) / 180;
const polare = (r, g, cx = 120, cy = 120) => [cx + r * Math.sin(rad(g)), cy - r * Math.cos(rad(g))];
const n = (v) => v.toFixed(2);
const linea = (a, b, extra = "") =>
  `<line x1="${n(a[0])}" y1="${n(a[1])}" x2="${n(b[0])}" y2="${n(b[1])}" ${extra}/>`;
const punto = (x, y, r, colore) => `<circle cx="${n(x)}" cy="${n(y)}" r="${r}" fill="${colore}" stroke="none"/>`;

/** Generatore pseudo-casuale con seme: le stelle restano uguali a ogni giro. */
function casuale(seme) {
  let s = [...seme].reduce((a, c) => (a * 31 + c.charCodeAt(0)) >>> 0, 7);
  return () => {
    s = (s + 0x6d2b79f5) >>> 0;
    let t = Math.imul(s ^ (s >>> 15), 1 | s);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

// I simboli usano `c` per il colore dell'icona; il gruppo ha già tratto `c`,
// spessore 3.2, estremità tonde e nessun riempimento.
const ICONE = {
  comet: ["#3FE0C5", (c) => `
    <defs><linearGradient id="coda" x1="146" y1="146" x2="66" y2="66" gradientUnits="userSpaceOnUse">
      <stop offset="0" stop-color="${c}" stop-opacity=".6"/><stop offset="1" stop-color="${c}" stop-opacity="0"/>
    </linearGradient></defs>
    <path d="M130 160 L62 62 L160 130 Z" fill="url(#coda)" stroke="none"/>
    <path d="M122 142 L74 80 M142 122 L80 74 M110 150 L84 116 M150 110 L116 84" stroke-opacity=".9"/>
    ${punto(148, 148, 20, c)}${punto(155, 142, 5, "#EFFFFB")}${punto(178, 104, 4.5, AMBRA)}`],

  rocket: ["#FF7AA8", (c) => `<g transform="rotate(40 120 120)">
    <path d="M120 58 C140 76 144 104 138 146 H102 C96 104 100 76 120 58 Z" fill="${c}" fill-opacity=".16"/>
    <path d="M101 118 L82 142 V160 L103 146 M139 118 L158 142 V160 L137 146"/>
    <circle cx="120" cy="100" r="9.5"/>
    <path d="M110 156 C110 170 116 176 120 186 C124 176 130 170 130 156 Z" fill="${AMBRA}" stroke="none"/></g>`],

  satellite: ["#8FB8FF", (c) => `<g transform="rotate(-38 120 120)">
    <rect x="104" y="98" width="32" height="44" rx="4" fill="${c}" fill-opacity=".2"/>
    <rect x="54" y="105" width="38" height="30" rx="2"/><rect x="148" y="105" width="38" height="30" rx="2"/>
    <path d="M92 120 H104 M136 120 H148 M73 105 V135 M167 105 V135 M54 120 H92 M148 120 H186"/>
    <path d="M106 160 A15 15 0 0 1 134 160 Z M120 142 V147"/>
    ${punto(120, 170, 4.5, AMBRA)}</g>`],

  antenna: ["#C6E04A", (c) => `
    <path d="M70 96 A50 50 0 0 0 140 166 Z" fill="${c}" fill-opacity=".18"/>
    <path d="M105 131 L134 102 M100 163 V184 M80 184 H120"/>
    ${punto(137, 99, 6.5, AMBRA)}
    <path d="M140 78 A22 22 0 0 1 158 96 M143 60 A40 40 0 0 1 176 93"/>`],

  constellation: ["#7F86FF", (c) => {
    const p = [[62, 92], [94, 74], [120, 104], [158, 84], [176, 128], [136, 146], [104, 172]];
    const lati = [[0, 1], [1, 2], [2, 3], [3, 4], [4, 5], [5, 2], [5, 6]];
    const stella = ([x, y], r, col) =>
      `<path d="M${x} ${y - r} Q${x} ${y} ${x + r} ${y} Q${x} ${y} ${x} ${y + r} Q${x} ${y} ${x - r} ${y} Q${x} ${y} ${x} ${y - r}Z" fill="${col}" stroke="${col}" stroke-width="2"/>`;
    return lati.map(([a, b]) => linea(p[a], p[b], 'stroke-opacity=".6" stroke-width="2.6"')).join("") +
      p.map((q, i) => (i === 2 ? stella(q, 17, AMBRA) : i % 3 === 0 ? stella(q, 13, c) : punto(...q, 6, c))).join("");
  }],

  eclipse: ["#FFD166", (c) => {
    const raggi = Array.from({ length: 24 }, (_, i) =>
      linea(polare(49, i * 15), polare(i % 2 ? 56 : 66, i * 15), 'stroke-width="2.8"')).join("");
    return `<circle cx="120" cy="120" r="41" fill="${c}" stroke="none"/>
      <circle cx="113" cy="123" r="37" fill="${SFONDO}" stroke="none"/>${raggi}${punto(150, 96, 6, "#FFF6DC")}`;
  }],

  moon: ["#D5DEEC", (c) => `
    <path d="M140 64 A58 58 0 1 0 176 136 A46 46 0 0 1 140 64 Z" fill="${c}" fill-opacity=".22"/>
    <circle cx="92" cy="112" r="8"/><circle cx="108" cy="148" r="11"/><circle cx="136" cy="156" r="4.5"/>
    ${punto(158, 92, 6, AMBRA)}`],

  blackhole: ["#FF6FD8", (c) => `<g transform="rotate(-12 120 120)">
    <circle cx="120" cy="120" r="46" stroke-width="7" stroke-opacity=".35"/>
    <circle cx="120" cy="120" r="37" fill="#000" stroke-width="4"/>
    <path d="M50 122 Q120 106 190 122 Q120 142 50 122 Z" fill="${c}" stroke-width="2" stroke-linejoin="round"/>
    <path d="M70 122.5 Q120 116 170 122.5" stroke="${AMBRA}" stroke-width="3.2"/></g>`],

  pulsar: ["#E45BFF", (c) => `
    <path d="M52 120 H84 L94 98 L106 150 L120 62 L134 176 L146 104 L154 120 H188" stroke-width="4" stroke-linejoin="round"/>
    <path d="M72 78 A64 64 0 0 1 96 61 M168 162 A64 64 0 0 1 144 179" stroke-opacity=".6"/>
    ${punto(120, 62, 6, AMBRA)}`],

  compass: ["#5EE0A0", (c) => `
    <circle cx="120" cy="120" r="60"/>
    ${[0, 90, 180, 270].map((g) => linea(polare(60, g), polare(49, g))).join("")}
    ${[45, 135, 225, 315].map((g) => linea(polare(60, g), polare(54, g), 'stroke-opacity=".6"')).join("")}
    <g transform="rotate(38 120 120)"><path d="M120 76 L132 120 H108 Z" fill="${AMBRA}" stroke="none"/>
    <path d="M120 164 L132 120 H108 Z" fill="${c}" stroke="none"/>${punto(120, 120, 5, SFONDO)}</g>`],

  shield: ["#7FA6C9", (c) => `
    <path d="M120 58 L170 76 V116 C170 148 148 170 120 184 C92 170 70 148 70 116 V76 Z" fill="${c}" fill-opacity=".14" stroke-linejoin="round"/>
    <path d="M120 72 L157 85 V116 C157 140 141 157 120 168" stroke-opacity=".55" stroke-width="2.6" stroke-linejoin="round"/>
    <path d="M97 119 L114 136 L145 102" stroke="${AMBRA}" stroke-width="6" stroke-linejoin="round"/>`],

  circuit: ["#46D369", (c) => {
    const vie = [0, 90, 180, 270].map((g) => `<g transform="rotate(${g} 120 120)">
      <path d="M120 94 V66 M106 94 V80 L92 66 M134 94 V80 L148 66"/>
      ${punto(120, 62, 5, c)}${punto(90, 64, 4, c)}${punto(150, 64, 4, c)}</g>`).join("");
    return `${vie}<rect x="94" y="94" width="52" height="52" rx="7" fill="${SFONDO}"/>
      <rect x="107" y="107" width="26" height="26" rx="3" fill="${AMBRA}" stroke="none"/>`;
  }],
};

function svg(id) {
  const [c, simbolo] = ICONE[id];
  const r = casuale(id);
  const tacche = Array.from({ length: 72 }, (_, i) =>
    linea(polare(115, i * 5), polare(i % 6 ? 111.5 : 107, i * 5))).join("");
  const stelle = Array.from({ length: 34 }, () => {
    const [x, y] = polare(Math.sqrt(r()) * 104, r() * 360);
    return `<circle cx="${n(x)}" cy="${n(y)}" r="${n(0.15 + r() ** 2 * 0.85)}" opacity="${n(0.3 + r() * 0.6)}"/>`;
  }).join("");
  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 240 240" width="100%" height="100%">
    <defs><radialGradient id="fondo" cx=".5" cy=".42" r=".58">
      <stop offset="0" stop-color="#0F2138"/><stop offset=".55" stop-color="#08121E"/><stop offset="1" stop-color="#03060C"/>
    </radialGradient></defs>
    <circle cx="120" cy="120" r="119" fill="url(#fondo)"/>
    <g fill="#DDF3FF">${stelle}</g>
    <g stroke="${c}" stroke-opacity=".6" stroke-width="1.3">${tacche}</g>
    <circle cx="120" cy="120" r="118" fill="none" stroke="${c}" stroke-opacity=".9" stroke-width="4"/>
    <g fill="none" stroke="${c}" stroke-width="3.2" stroke-linecap="round">${simbolo(c)}</g>
  </svg>`;
}

const scelte = process.argv.slice(2);
const ids = scelte.length ? scelte : Object.keys(ICONE);
const ignote = ids.filter((id) => !ICONE[id]);
if (ignote.length) {
  console.error(`Icone sconosciute: ${ignote.join(", ")}. Disponibili: ${Object.keys(ICONE).join(", ")}`);
  process.exit(1);
}

const { chromium } = createRequire(import.meta.url)("playwright");
const browser = await chromium.launch();
const page = await browser.newPage();
for (const id of ids) {
  const nome = `osaurus-avatar-${id}`;
  const cartella = join(ASSETS, `${nome}.imageset`);
  mkdirSync(cartella, { recursive: true });
  await page.setContent(`<style>html,body{margin:0;height:100%;background:transparent}svg{display:block}</style>${svg(id)}`);
  for (const [scala, lato] of Object.entries(LATI)) {
    await page.setViewportSize({ width: lato, height: lato });
    await page.screenshot({ path: join(cartella, `${nome}@${scala}.png`), omitBackground: true });
  }
  const contents = {
    images: Object.keys(LATI).map((scala) => ({ filename: `${nome}@${scala}.png`, idiom: "universal", scale: scala })),
    info: { author: "xcode", version: 1 },
  };
  writeFileSync(join(cartella, "Contents.json"), JSON.stringify(contents, null, 2).replace(/": /g, '" : ') + "\n");
  console.log(nome);
}
await browser.close();
