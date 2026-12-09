import fs from "node:fs";
import { chromium } from "playwright";

const svg = fs.readFileSync(new URL("../icons/icon.svg", import.meta.url), "utf8");
const browser = await chromium.launch({ headless: true });
try {
  const page = await browser.newPage();
  await page.setContent("<!doctype html><img id='app-icon' src='data:image/svg+xml;base64," + Buffer.from(svg).toString("base64") + "'>");
  await page.locator("#app-icon").evaluate(img => img.decode());
  for (const size of [192, 512]) {
    const png = await page.evaluate(size => {
      const img = document.getElementById("app-icon");
      const canvas = document.createElement("canvas");
      canvas.width = canvas.height = size;
      const ctx = canvas.getContext("2d");
      ctx.drawImage(img, 0, 0, size, size);
      return canvas.toDataURL("image/png").split(",")[1];
    }, size);
    fs.writeFileSync(new URL("../icons/icon-" + size + ".png", import.meta.url), Buffer.from(png, "base64"));
  }
  console.log("Generated 192x192 and 512x512 PWA PNG icons.");
} finally {
  await browser.close();
}