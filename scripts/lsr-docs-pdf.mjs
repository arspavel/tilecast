// Renders the LSR signage documents (docs/lsr/*.md) to PDF for the bundle.
//
//   npm install --prefix <tools> marked@15
//   NODE_PATH=<tools>/node_modules node scripts/lsr-docs-pdf.mjs <out-dir>
//
// Each Markdown file becomes "<title>.pdf", printed by Microsoft Edge (or
// Chrome) in headless mode. The title is the file's first "# " heading,
// prefixed with the number from the file name ("01-..." -> "1. ...").
import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import path from "node:path";
import { pathToFileURL } from "node:url";

const require = createRequire(import.meta.url);
const { marked } = require("marked");

const root = path.resolve(path.dirname(new URL(import.meta.url).pathname.replace(/^\/([A-Za-z]:)/, "$1")), "..");
const source = path.join(root, "docs", "lsr");
const out = path.resolve(process.argv[2] ?? path.join(root, "release-output", "lsr-docs"));
mkdirSync(out, { recursive: true });

const browsers = [
  process.env.BROWSER,
  "C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe",
  "C:/Program Files/Microsoft/Edge/Application/msedge.exe",
  "C:/Program Files/Google/Chrome/Application/chrome.exe",
  "/usr/bin/chromium",
  "/usr/bin/google-chrome",
].filter(Boolean);
const browser = browsers.find((candidate) => existsSync(candidate));
if (!browser) throw new Error("Edge or Chrome is required to print PDF.");

const style = `
@page { size: A4; margin: 18mm 16mm 18mm 18mm; }
body { font-family: "Segoe UI", Arial, sans-serif; font-size: 10.5pt; line-height: 1.45; color: #1d232b; }
h1 { font-size: 21pt; color: #0e5c55; border-bottom: 2px solid #0e5c55; padding-bottom: 6px; margin-top: 0; }
h2 { font-size: 14.5pt; color: #0e5c55; margin-top: 22px; page-break-after: avoid; }
h3 { font-size: 12pt; margin-top: 16px; page-break-after: avoid; }
code { font-family: Consolas, "Courier New", monospace; font-size: 9.5pt; background: #eef2f4; padding: 1px 4px; border-radius: 3px; }
pre { background: #eef2f4; padding: 8px 10px; border-radius: 4px; white-space: pre-wrap; page-break-inside: avoid; }
pre code { background: none; padding: 0; }
table { border-collapse: collapse; width: 100%; margin: 8px 0; page-break-inside: avoid; }
th, td { border: 1px solid #c9d2d8; padding: 5px 7px; text-align: left; vertical-align: top; }
th { background: #e3eef0; }
blockquote { margin: 8px 0; padding: 6px 12px; border-left: 4px solid #e0a800; background: #fff8e1; }
li { margin: 2px 0; }
.footer { margin-top: 28px; color: #6b7785; font-size: 8.5pt; border-top: 1px solid #c9d2d8; padding-top: 6px; }
`;

const version = (process.env.LSR_VERSION ?? "").trim();
for (const file of readdirSync(source).filter((name) => /^\d\d-.*\.md$/.test(name)).sort()) {
  const markdown = readFileSync(path.join(source, file), "utf8");
  const heading = /^#\s+(.+)$/m.exec(markdown)?.[1]?.trim() ?? file;
  const number = Number(file.slice(0, 2));
  const title = `${number}. ${heading}`;
  const html = `<!doctype html><html lang="ru"><head><meta charset="utf-8"><title>${title}</title><style>${style}</style></head><body>${marked.parse(markdown)}<div class="footer">LSR signage${version ? ` ${version}` : ""} · ${heading}</div></body></html>`;
  const htmlPath = path.join(out, `${file.replace(/\.md$/, "")}.html`);
  writeFileSync(htmlPath, html, "utf8");
  const pdfPath = path.join(out, `${title}.pdf`);
  execFileSync(browser, [
    "--headless=new",
    "--disable-gpu",
    "--no-pdf-header-footer",
    `--print-to-pdf=${pdfPath}`,
    pathToFileURL(htmlPath).href,
  ], { stdio: "ignore" });
  console.log(`${file} -> ${path.basename(pdfPath)}`);
}
