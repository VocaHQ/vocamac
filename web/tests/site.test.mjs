import { createHash } from "node:crypto";
import assert from "node:assert/strict";
import { access, readFile, readdir, stat } from "node:fs/promises";
import { join, relative, resolve } from "node:path";
import { test } from "node:test";
import { runInNewContext } from "node:vm";

const siteRoot = resolve(new URL("..", import.meta.url).pathname);
const outputRoot = join(siteRoot, "public");
const index = await readFile(join(outputRoot, "index.html"), "utf8");
const css = await readFile(join(outputRoot, "style.css"), "utf8");
const script = await readFile(join(outputRoot, "script.js"), "utf8");
const product = await readFile(join(siteRoot, "data/product.toml"), "utf8");

async function htmlFiles(directory) {
  const entries = await readdir(directory, { withFileTypes: true });
  const files = [];
  for (const entry of entries) {
    const path = join(directory, entry.name);
    if (entry.isDirectory()) files.push(...await htmlFiles(path));
    else if (entry.name.endsWith(".html")) files.push(path);
  }
  return files;
}

const pages = await htmlFiles(outputRoot);

function attrValues(html, attribute) {
  return [...html.matchAll(new RegExp(`${attribute}="([^"]+)"`, "g"))].map((match) => match[1]);
}

function pngDimensions(buffer) {
  assert.equal(buffer.toString("ascii", 1, 4), "PNG", "asset must be a PNG");
  return {
    width: buffer.readUInt32BE(16),
    height: buffer.readUInt32BE(20),
  };
}

test("renders a complete VocaMac homepage", () => {
  assert.match(index, /<title>VocaMac: Free On-Device Voice to Text and Dictation for Mac<\/title>/);
  assert.equal((index.match(/<h1\b/g) ?? []).length, 1);
  assert.match(index, /<main id="main">/);
  assert.match(index, /class="skip-link" href="#main"/);
  assert.match(index, /<header[^>]+data-header/);
  assert.match(index, /<footer class="site-footer">/);
});

test("keeps navigation and anchors accessible", () => {
  assert.match(index, /data-nav-toggle[^>]+aria-expanded="false"[^>]+aria-controls="mobile-nav"/);
  assert.match(index, /<nav[^>]+id="mobile-nav"[^>]+aria-label="Site"/);

  const ids = [...index.matchAll(/\bid="([^"]+)"/g)].map((match) => match[1]);
  assert.equal(new Set(ids).size, ids.length, "homepage IDs must be unique");
  for (const target of attrValues(index, "href").filter((href) => href.startsWith("#"))) {
    assert.ok(ids.includes(target.slice(1)), `missing in-page target ${target}`);
  }
});

test("keeps the PRODUCT.md product boundary explicit", () => {
  assert.match(index, /v1\.3\.2/);
  assert.match(index, /macOS 14\+|macOS 14 Sonoma/);
  assert.match(index, /Apple Silicon/);
  assert.match(index, /WhisperKit/);
  assert.match(index, /model downloads/i);
  assert.match(index, /Available now/);
  assert.match(index, /includes Parakeet/i);
  assert.match(index, /Additional engines and models available in v1\.3\.2/i);
  assert.match(index, /Parakeet/);
  assert.match(index, /sherpa-onnx/);
  assert.doesNotMatch(index, /macOS 13/);
  assert.doesNotMatch(index, /Zero Network Calls/i);
  assert.doesNotMatch(index, /100% Offline/i);
  assert.doesNotMatch(index, /Works in All Apps/i);
  assert.doesNotMatch(index, /99\+ Languages/i);
  assert.doesNotMatch(index, /remove local models/i);
  assert.match(product, /status = "Available now"/);
  assert.match(product, /osShort = "macOS 14\+"/);
  assert.match(product, /count = 43/);
  assert.doesNotMatch(product, /count = 37/);
});

test("uses local assets and accurate social metadata", async () => {
  for (const asset of ["/style.css", "/script.js", "/brand/voca-logo.svg", "/brand/paper-dots.svg", "/brand/paper-dots-dark.svg", "/og-image.png", "/CNAME"]) {
    await access(join(outputRoot, asset));
  }
  assert.equal((await readFile(join(outputRoot, "CNAME"), "utf8")).trim(), "vocamac.com");

  assert.match(index, /rel="canonical" href="https:\/\/vocamac\.com\/"/);
  assert.match(index, /property="og:image:secure_url"/);
  assert.match(index, /property="og:image:type" content="image\/png"/);
  assert.match(index, /property="og:image:width" content="1200"/);
  assert.match(index, /property="og:image:height" content="630"/);
  assert.deepEqual(pngDimensions(await readFile(join(outputRoot, "og-image.png"))), { width: 1200, height: 630 });
});

test("emits valid structured metadata", () => {
  const jsonLd = index.match(/<script type="application\/ld\+json">([\s\S]*?)<\/script>/)?.[1];
  assert.ok(jsonLd, "homepage JSON-LD is present");
  const structured = JSON.parse(jsonLd);
  assert.equal(structured["@type"], "SoftwareApplication");
  assert.equal(structured.softwareVersion, "1.3.2");
  assert.equal(structured.processorRequirements, "Apple Silicon");
});

function jsonLdBlocks(html) {
  return [...html.matchAll(/<script type="application\/ld\+json">([\s\S]*?)<\/script>/g)].map((match) => JSON.parse(match[1]));
}

test("names the site and gives every subpage a breadcrumb trail", async () => {
  const website = jsonLdBlocks(index).find((block) => block["@type"] === "WebSite");
  assert.equal(website?.name, "VocaMac");
  assert.equal(website?.url, "https://vocamac.com/");
  assert.ok(!jsonLdBlocks(index).some((block) => block["@type"] === "BreadcrumbList"), "home has no breadcrumb");

  for (const page of pages) {
    const rel = relative(outputRoot, page);
    if (rel === "index.html" || rel === "404.html") continue;
    const html = await readFile(page, "utf8");
    const canonical = html.match(/rel="canonical" href="([^"]+)"/)[1];
    const trail = jsonLdBlocks(html).find((block) => block["@type"] === "BreadcrumbList");
    assert.ok(trail, `${rel} has a BreadcrumbList`);
    const items = trail.itemListElement;
    assert.equal(items[0].item, "https://vocamac.com/", `${rel} starts at the home page`);
    assert.equal(items.at(-1).item, canonical, `${rel} ends at its own canonical URL`);
    assert.deepEqual(items.map((item) => item.position), items.map((_, i) => i + 1));
    if (rel.startsWith("features/") && rel !== "features/index.html") {
      assert.equal(items.length, 3, `${rel} sits under Features`);
      assert.equal(items[1].item, "https://vocamac.com/features/");
    }
  }
});

test("ties the app and its pages to the author's Person node", async () => {
  const personId = "https://jatinkrmalik.com/about/#person";
  // Exact array membership; `.includes` on a URL string trips CodeQL's substring-sanitization check.
  const lists = (urls, url) => urls.some((entry) => entry === url);
  const app = jsonLdBlocks(index).find((block) => block["@type"] === "SoftwareApplication");
  for (const role of ["author", "creator"]) {
    assert.equal(app?.[role]?.["@id"], personId, `app ${role}`);
    assert.ok(lists(app[role].sameAs, "https://www.wikidata.org/wiki/Q142178778"), `app ${role} sameAs`);
  }
  assert.ok(lists(app.sameAs, "https://www.wikidata.org/wiki/Q142178943"));
  assert.equal(app.publisher?.name, "VocaHQ");
  assert.equal(app.publisher?.["@id"], "https://vocahq.com/#organization");

  const website = jsonLdBlocks(index).find((block) => block["@type"] === "WebSite");
  assert.equal(website?.author?.["@id"], personId);
  assert.equal(website?.creator?.["@id"], personId);

  for (const page of pages) {
    const html = await readFile(page, "utf8");
    const webPage = jsonLdBlocks(html).find((block) => block["@type"] === "WebPage");
    if (webPage) assert.equal(webPage.author?.["@id"], personId, relative(outputRoot, page));
  }
});

test("does not add review, rating, FAQ or HowTo markup", async () => {
  for (const page of pages) {
    const html = await readFile(page, "utf8");
    assert.doesNotMatch(html, /aggregateRating|"Review"|"FAQPage"|"HowTo"/, relative(outputRoot, page));
  }
});

test("keeps the visual and privacy boundaries flat", () => {
  const banned = ["linear-gradient", "radial-gradient", "conic-gradient", "backdrop-filter"];
  for (const token of banned) assert.doesNotMatch(css, new RegExp(token, "i"), `unexpected ${token}`);
  assert.match(css, /prefers-reduced-motion:\s*reduce/);
  assert.match(css, /overflow-x:\s*hidden/);
  assert.doesNotMatch(index, /googletagmanager|google-analytics|gtag\(/i);
  assert.doesNotMatch(script, /api\.github\.com|fetch\(/i);
});

test("keeps Windows Chrome headlines on a real sans stack", () => {
  assert.match(
    css,
    /--display:\s*"Avenir Next",\s*"Helvetica Neue",\s*ui-sans-serif,\s*system-ui,\s*"Segoe UI",\s*Arial,\s*sans-serif/,
  );
  assert.doesNotMatch(css, /SF Pro Display/);
  assert.doesNotMatch(css, /@font-face/);
  assert.doesNotMatch(css, /fonts\.google/);
  assert.doesNotMatch(index, /fonts\.google|fonts\.gstatic|typekit|use\.typekit/i);

  assert.match(css, /h1,\s*h2,\s*h3,\s*h4\s*\{[^}]*font-family:\s*var\(--display\)/);
  assert.match(css, /h1 em,\s*h2 em,\s*h3 em,\s*h4 em\s*\{[^}]*font-family:\s*var\(--display\)/);
  assert.match(css, /\.wordmark\s*\{[^}]*font-size:\s*clamp\(/);
  // The hero is the Voca wordmark, as on the other Voca sites, with the one-line promise under it.
  assert.match(index, /<h1 id="hero-title" class="wordmark"><svg class="voca-mark"[\s\S]*?<\/svg>vocamac<\/h1>/);
  assert.match(index, /<p class="hero-line">hold <kbd class="keycap">[\s\S]*?<\/kbd> talk\. <em>it types\.<\/em><\/p>/);
});

test("keeps content available without javascript", () => {
  assert.match(index, /<details[^>]+open/);
  assert.match(index, /<summary>Does my voice leave my Mac\?<\/summary>/);
  assert.match(index, /brew install --cask vocamac/);
  assert.match(index, /Download v1\.3\.2 DMG/);
  assert.match(script, /IntersectionObserver/);
  assert.match(script, /setTimeout\(function \(\) \{ revealItems\.forEach\(reveal\); \}, 800\)/);
  assert.match(script, /event\.key === "Escape"/);
  assert.match(script, /showModal\(\)/);
  assert.match(script, /shot-lightbox/);
});

const tourIds = ["tour-home", "tour-insights", "tour-dictionary", "tour-snippets", "tour-styles", "tour-commands"];

test("keeps the screenshot tour readable before its controls initialize", () => {
  const controls = [...index.matchAll(/data-tour-button[^>]+aria-controls="([^"]+)"/g)].map((match) => match[1]);
  const panels = [...index.matchAll(/<figure class="mac-frame tour-panel" id="([^"]+)" data-tour-panel>/g)].map((match) => match[1]);
  assert.deepEqual(controls, tourIds);
  assert.deepEqual(panels, controls);
  assert.doesNotMatch(index, /<figure class="mac-frame tour-panel"[^>]+hidden/);
  assert.match(css, /\.tour-panel\[hidden\]\s*\{\s*display:\s*none/);
});

test("screenshot choices show only their matching panel", () => {
  const ids = tourIds;
  const panels = ids.map((id) => ({ id, hidden: false }));
  const choices = ids.map((id) => {
    const attributes = { "aria-controls": id, "aria-pressed": "false" };
    const listeners = {};
    return {
      attributes,
      listeners,
      getAttribute: (name) => attributes[name],
      setAttribute: (name, value) => { attributes[name] = value; },
      addEventListener: (name, callback) => { listeners[name] = callback; },
    };
  });
  const classes = new Set();
  const tour = {
    classList: { add: (name) => classes.add(name) },
    querySelectorAll: (selector) => selector === "[data-tour-button]" ? choices : panels,
  };
  const document = {
    querySelector: (selector) => selector === "[data-product-tour]" ? tour : null,
    querySelectorAll: () => [],
  };

  runInNewContext(script, {
    document,
    window: { matchMedia: () => ({ matches: false }) },
    navigator: {},
  });

  assert.ok(classes.has("js-tour"));
  for (const [selected, choice] of choices.entries()) {
    choice.listeners.click();
    for (const [index, panel] of panels.entries()) {
      assert.equal(panel.hidden, index !== selected);
      assert.equal(choices[index].attributes["aria-pressed"], index === selected ? "true" : "false");
    }
  }
});

test("every rendered page has one heading and image alternatives", async () => {
  for (const page of pages) {
    const html = page === join(outputRoot, "index.html") ? index : await readFile(page, "utf8");
    assert.equal((html.match(/<h1\b/g) ?? []).length, 1, `${relative(outputRoot, page)} must have one h1`);
    for (const image of html.matchAll(/<img\b[^>]*>/g)) {
      // Hugo's minifier may serialize an empty decorative alt as a boolean
      // attribute (`alt`); informative images retain their text value.
      assert.match(image[0], /\balt(?:="[^"]*"|\b)/);
      if (!image[0].includes('/brand/')) {
        assert.match(image[0], /\bwidth="\d+"/);
        assert.match(image[0], /\bheight="\d+"/);
        assert.match(image[0], /\bloading="lazy"/);
      }
    }
  }
});

test("keeps the site-audit copy and a11y fixes", async () => {
  assert.match(index, /Selected on-device engine/);
  assert.match(index, /WhisperKit\/CoreML, Parakeet, Apple Speech, ONNX/);
  assert.doesNotMatch(
    index,
    /<span class="route-name">WhisperKit \/ CoreML<\/span>/,
  );

  const clipboard = await readFile(
    join(outputRoot, "features/clipboard-preservation/index.html"),
    "utf8",
  );
  assert.match(clipboard, /On-device transcription after model download/);
  assert.doesNotMatch(clipboard, /Works offline/);

  const enterprise = await readFile(join(outputRoot, "enterprise/index.html"), "utf8");
  assert.doesNotMatch(enterprise, /aria-labelledby="content-title"/);
  assert.doesNotMatch(enterprise, /id="content-title"/);

  for (const page of pages) {
    const rel = relative(outputRoot, page);
    if (!rel.startsWith("features/") || rel === "features/index.html") continue;
    const html = await readFile(page, "utf8");
    assert.doesNotMatch(html, /aria-labelledby="feature-content-title"/);
    assert.doesNotMatch(html, /id="feature-content-title"/);
  }

  assert.match(script, /aria-live", "polite"/);
  assert.match(script, /announceCopy\(label\)/);
  assert.match(script, /copyFeedbackToken/);
  assert.match(script, /clearTimeout\(copyFeedbackTimer\)/);
  assert.match(script, /requestToken = \+\+copyFeedbackToken/);
  assert.match(script, /showCopyFeedback\(button, "Copied", requestToken\)/);
  assert.match(script, /showCopyFeedback\(button, "Press ⌘C", requestToken\)/);
  assert.match(script, /if \(token !== copyFeedbackToken\)/);

  const ogSvg = await readFile(join(siteRoot, "static/og-image.svg"), "utf8");
  assert.match(ogSvg, /v1\.3\.2/);
  assert.doesNotMatch(ogSvg, /beta/i);
  assert.match(ogSvg, /ON-DEVICE/);
  assert.doesNotMatch(ogSvg, />LOCAL</);

  // Regenerating web/static/og-image.png requires updating this digest.
  const ogPng = await readFile(join(outputRoot, "og-image.png"));
  assert.equal(
    createHash("sha256").update(ogPng).digest("hex"),
    "9ae41d69feadd529eaf3549c3fa8812f61da30d69b6aa7e00edfc4c3055f3795",
  );

  const languages = await readFile(join(outputRoot, "features/languages/index.html"), "utf8");
  assert.match(languages, /43 language hints/);
  assert.doesNotMatch(languages, /37 language hints/);
});

test("all rendered local references resolve", async () => {
  const references = new Set();
  for (const page of pages) {
    const html = await readFile(page, "utf8");
    const srcsets = [...attrValues(html, "srcset")].flatMap((set) => set.split(",").map((entry) => entry.trim().split(/\s+/)[0]));
    const posters = [...html.matchAll(/\b(?:poster|data-poster(?:-[a-z-]+)?)="([^"]+)"/g)].map((match) => match[1]);
    for (const value of [...attrValues(html, "src"), ...attrValues(html, "href"), ...srcsets, ...posters]) {
      if (!value.startsWith("/") || value.startsWith("/#") || value === "/") continue;
      references.add(value.split("#")[0].split("?")[0]);
    }
  }

  for (const reference of references) {
    const file = join(outputRoot, reference);
    try {
      await access(file);
    } catch {
      await access(join(file, "index.html"));
    }
  }
});

test("every feature page links onward and is linked from other feature pages", async () => {
  const featurePages = pages
    .map((page) => relative(outputRoot, page))
    .filter((rel) => rel.startsWith("features/") && rel !== "features/index.html");
  const inbound = new Map(featurePages.map((rel) => [`/${rel.replace(/index\.html$/, "")}`, 0]));

  for (const rel of featurePages) {
    const html = await readFile(join(outputRoot, rel), "utf8");
    const related = html.match(/<section class="related-features"[\s\S]*?<\/section>/)?.[0];
    assert.ok(related, `${rel} has a related-features block`);
    const links = attrValues(related, "href").filter((href) => href.startsWith("/features/") && href !== "/features/");
    assert.ok(links.length >= 3, `${rel} links to at least three related features`);
    assert.ok(!links.includes(`/${rel.replace(/index\.html$/, "")}`), `${rel} does not link to itself`);
    for (const href of links) inbound.set(href, (inbound.get(href) ?? 0) + 1);
  }
  for (const [href, count] of inbound) assert.ok(count >= 1, `${href} is linked from another feature page`);
});

test("ships a playable 404 page whose assets stay on that page", async () => {
  const notFound = await readFile(join(outputRoot, "404.html"), "utf8");
  assert.equal((notFound.match(/<h1\b/g) ?? []).length, 1);
  assert.match(notFound, /<a class="btn btn-primary" href="\/"/);
  assert.match(notFound, /href="\/features\/"/);
  assert.match(notFound, /href="\/#install"/);
  assert.match(notFound, /<link rel="stylesheet" href="\/404\.css">/);
  assert.match(notFound, /<script src="\/404\.js" defer><\/script>/);
  assert.match(notFound, /href="https:\/\/xkcd\.com\/1172\/"/);
  assert.doesNotMatch(notFound, /<img\b[^>]+xkcd/i);

  const pageScript = await readFile(join(outputRoot, "404.js"), "utf8");
  const pageStyle = await readFile(join(outputRoot, "404.css"), "utf8");
  assert.ok(pageScript.length < 10_000, "404.js stays under 10 KB");
  assert.ok(pageStyle.length < 10_000, "404.css stays under 10 KB");
  assert.doesNotMatch(pageScript, /fetch\(|XMLHttpRequest|https?:\/\//);
  for (const token of ["linear-gradient", "radial-gradient", "conic-gradient", "backdrop-filter"]) {
    assert.doesNotMatch(pageStyle, new RegExp(token, "i"), `unexpected ${token} in 404.css`);
  }
  assert.match(pageStyle, /prefers-reduced-motion:\s*reduce/);

  for (const page of pages) {
    if (page === join(outputRoot, "404.html")) continue;
    const html = page === join(outputRoot, "index.html") ? index : await readFile(page, "utf8");
    assert.doesNotMatch(html, /\/404\.(?:js|css)/, `${relative(outputRoot, page)} must not load 404 assets`);
  }

  const sitemap = await readFile(join(outputRoot, "sitemap.xml"), "utf8");
  assert.doesNotMatch(sitemap, /404/);
});

test("keeps site claims aligned with the v1.3.2 release", async () => {
  assert.doesNotMatch(index, /Custom vocabulary is processed with the Whisper path/);
  assert.doesNotMatch(index, /In-memory audio|captured in memory/);
  assert.match(index, /Does my voice leave my Mac\?<\/summary><p>[^<]*<a href="\/features\/custom-endpoint\/">Custom Endpoint<\/a>/);
  assert.doesNotMatch(product, /\+ Japanese/);

  const feature = (slug) => readFile(join(outputRoot, `features/${slug}/index.html`), "utf8");
  const cleanup = await feature("transcript-cleanup");
  assert.doesNotMatch(cleanup, /never sent anywhere|without anything leaving your Mac/);
  assert.match(cleanup, /Settings → Smart Cleanup/);
  assert.match(cleanup, /Ministral 3 3B Instruct/);
  assert.doesNotMatch(await feature("silence-detection"), /0\.3 seconds|0-100%/);
  assert.doesNotMatch(await feature("clipboard-preservation"), /200 milliseconds|recording \*?<em>started/);
  assert.doesNotMatch(await feature("github-release-updates"), /Debug tab/);
  assert.match(await feature("translation"), /Translate what you say/);
});

// Visible words in <main>, counted the way the other Voca sites count them:
// every text node, decorative or not, with inline SVG markup and the
// collapsed model tables dropped. `demo: false` also drops the demo text
// (the speech bubble, the heard-vs-typed cards, the hero's list of fixes),
// leaving the prose.
function mainWordCount(source, { demo = true } = {}) {
  let body = source
    .slice(source.indexOf("<main"), source.indexOf("</main>"))
    .replace(/<svg[\s\S]*?<\/svg>/g, " ")
    .replace(/<(span|p) class="sr-only">[\s\S]*?<\/\1>/g, " ")
    .replace(/<details class="model-details">[\s\S]*?<\/details>/g, " ");
  if (!demo) {
    body = body
      .replace(/<p class="bubble[\s\S]*?<\/p>/g, " ")
      .replace(/<ul class="heard-grid">[\s\S]*?<\/ul>/g, " ")
      .replace(/<ul class="stage-typed"[\s\S]*?<\/ul>/g, " ");
  }
  return body.replace(/<[^>]+>/g, " ").split(/\s+/).filter(Boolean).length;
}

function htmlBlock(source, pattern, label) {
  const match = source.match(pattern);
  assert.ok(match, `${label} missing`);
  return match[0];
}

test("keeps the home page short: the visuals do the explaining", () => {
  const prose = mainWordCount(index, { demo: false });
  const words = mainWordCount(index);
  assert.ok(prose < 800, `main prose has ${prose} words`);
  assert.ok(words < 980, `main content has ${words} words, demo text included`);
  const faq = htmlBlock(index, /<section class="faq-section[\s\S]*?<\/section>/, "FAQ");
  assert.equal((faq.match(/<details\b/g) || []).length, 5, "expected five FAQs");
});

test("motion is labelled, pausable, and runs only on screen", () => {
  const toggle = index.match(/<button class="motion-toggle"[^>]*>[\s\S]*?<\/button>/)?.[0];
  assert.ok(toggle, "Pause motion button missing");
  assert.match(toggle, /type="button"/);
  assert.match(toggle, /aria-pressed="false"/);
  // Hidden until script runs, so no-JS and reduced-motion visitors never see
  // a button that does nothing.
  assert.match(toggle, /\shidden>/);
  assert.match(toggle, /Pause motion/);
  assert.match(script, /"Play motion" : "Pause motion"/);
  assert.match(script, /visibilitychange/);
  assert.match(script, /if \(!reduceMotion\.matches\) \{ allowMotion\(\); \}/);
  assert.match(css, /\.motion-paused \*,[\s\S]*?animation-play-state:\s*paused !important/);

  // Every looping animation hangs off .is-playing, which script.js adds only
  // while the block is on screen. Base styles are therefore the final frame.
  for (const [, selector] of css.matchAll(/([^{}]+)\{[^{}]*animation:[^;{}]*infinite[^{}]*\}/g)) {
    assert.match(selector, /is-playing/, `infinite animation outside .is-playing: ${selector.trim()}`);
  }

  // The hero's phases exist only while the clip plays; paused, the stage
  // falls back to its final state (every word, every fix).
  assert.match(script, /stage\.removeAttribute\("data-phase"\)/);
  assert.match(css, /\.stage\[data-phase\] \.stage-typed li\s*\{[^}]*opacity:\s*0/);
  assert.doesNotMatch(index, /data-phase=/, "the stage starts in its final state");
});

test("ships clips that cost nothing until they play", async () => {
  const videos = [...index.matchAll(/<video\b[^>]*>[\s\S]*?<\/video>/g)].map((match) => match[0]);
  assert.equal(videos.length, 1, "one clip on the home page: the hero");
  for (const page of pages) {
    const html = await readFile(page, "utf8");
    for (const [video] of html.matchAll(/<video\b[^>]*>[\s\S]*?<\/video>/g)) {
      const open = video.match(/<video\b[^>]*>/)[0];
      for (const attr of [/\bmuted\b/, /\bplaysinline\b/, /preload="none"/, /\bposter="\/media\/[^"]+\.webp"/, /\bwidth="\d+"/, /\bheight="\d+"/]) {
        assert.match(open, attr, `${relative(outputRoot, page)}: ${open}`);
      }
      assert.doesNotMatch(open, /\bautoplay\b/, "clips start from script, on screen, never on load");
      for (const [, src] of video.matchAll(/<source src="([^"]+)"/g)) {
        assert.match(src, /^\/media\/[a-z-]+\.mp4$/);
        const { size } = await stat(join(outputRoot, src));
        assert.ok(size < 400_000, `${src} is ${size} bytes`);
      }
    }
  }
  // The hero picks a clip per appearance and width, and a poster to match.
  const hero = videos[0];
  assert.match(hero, /media="\(max-width: 720px\) and \(prefers-color-scheme: dark\)"/);
  assert.match(hero, /media="\(prefers-color-scheme: dark\)"/);
  assert.match(hero, /data-poster-dark=/);
  assert.match(hero, /data-poster-narrow=/);
  assert.match(hero, /aria-describedby="hero-demo-text"/);
  assert.match(index, /<details class="media-text" id="hero-demo-text">/);
});

test("uses real renders, light and dark, and keeps them light", async () => {
  const shots = (await readdir(join(outputRoot, "screenshots"))).filter((name) => name.endsWith(".webp"));
  for (const name of shots) {
    const { size } = await stat(join(outputRoot, "screenshots", name));
    assert.ok(size < 150_000, `${name} is ${size} bytes`);
  }
  // Every app render on the home page answers prefers-color-scheme.
  for (const [picture] of index.matchAll(/<picture>[\s\S]*?<\/picture>/g)) {
    assert.match(picture, /<source media="\(prefers-color-scheme: dark\)"/);
  }
  // The About page shows the capture Mac's own hardware, so it is never published.
  assert.ok(!shots.some((name) => name.includes("about")), "no About render");
  for (const page of pages) {
    const html = await readFile(page, "utf8");
    assert.doesNotMatch(html, /\/screenshots\/(?:settings-about|popover-panel|cursor-indicator|menu-bar-idle|menu-bar-recording)\b/, relative(outputRoot, page));
  }
  // Real output only: spoken punctuation failed in capture, so it is not a demo.
  const demo = htmlBlock(index, /<ul class="heard-grid">[\s\S]*?<\/ul>/, "heard vs typed");
  assert.doesNotMatch(demo, /question mark|\bcomma\b|\bperiod\b/i);
  assert.equal((demo.match(/class="heard-card/g) || []).length, 6);
  assert.match(demo, /Let’s meet on <mark>Wednesday<\/mark> at noon\./);
  assert.match(demo, /<code>handleUserInput<\/code>/);
});

test("keeps the Voca family strip and the big wordmark footer", () => {
  const family = htmlBlock(index, /<section class="family-section[\s\S]*?<\/section>/, "family strip");
  for (const site of ["https://vocalinux.com/", "https://vocawin.com/", "https://vocaphone.vocahq.com/", "https://vocagateway.vocahq.com/"]) {
    assert.ok(family.includes(`href="${site}"`), site);
  }
  assert.match(family, /<span aria-current="page">VocaMac/);
  assert.match(index, /<p class="footer-wordmark" aria-hidden="true">vocamac<i class="caret" data-animate><\/i><\/p>/);
});
