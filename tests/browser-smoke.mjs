import fs from "node:fs";
import http from "node:http";
import { chromium } from "playwright";
import assert from "node:assert/strict";

const html = fs.readFileSync(new URL("../index.html", import.meta.url), "utf8");
const CAPTCHA_RESET_STATUS = "در انتظار تأیید";
for (const id of ["userFeatureTabs","dashboardPanel","calendarPanel","archivePanel","settingsPanel","examProgressWrap","examQuestionMap","saveIndicator","focusModeButton","markQuestionButton","runDeviceCheck"]) assert.ok(html.includes(`id="${id}"`), `Participant feature UI exists: ${id}`);
const staticFiles = {
  "/": ["../index.html", "text/html; charset=utf-8"],
  "/index.html": ["../index.html", "text/html; charset=utf-8"],
  "/manifest.json": ["../manifest.json", "application/manifest+json"],
  "/sw.js": ["../sw.js", "text/javascript; charset=utf-8"],
  "/offline.html": ["../offline.html", "text/html; charset=utf-8"],
  "/icons/icon.svg": ["../icons/icon.svg", "image/svg+xml"],
  "/icons/icon-192.png": ["../icons/icon-192.png", "image/png"],
  "/icons/icon-512.png": ["../icons/icon-512.png", "image/png"],
};
const server = http.createServer((req, res) => {
  const pathname = new URL(req.url, "http://localhost").pathname;
  const entry = staticFiles[pathname] || staticFiles["/"];
  res.writeHead(200, { "content-type": entry[1], "cache-control": "no-store" });
  res.end(fs.readFileSync(new URL(entry[0], import.meta.url)));
});
await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
const address = server.address();
const browser = await chromium.launch({ headless: true });
const page = await browser.newPage();
page.on("dialog", (dialog) => { if(dialog.type()==="prompt"){const expected=dialog.message().split("\n").pop();dialog.accept(expected)}else dialog.accept() });
async function solveCaptcha(mode) {
  const card = page.locator(`#${mode}CaptchaCard`);
  const input = page.locator(`#${mode}CaptchaCheck`);
  const status = page.locator(`#${mode}CaptchaStatus`);
  await card.locator(".captcha-check").click();
  assert.equal(await status.textContent(), "دارم بررسی می‌کنم...", "CAPTCHA shows a real loading state after the click");
  assert.equal(await input.isDisabled(), true, "CAPTCHA locks immediately and cannot be unchecked during verification");
  assert.equal(await input.isChecked(), false, "CAPTCHA is not marked verified before the delay ends");
  await page.waitForFunction((id) => document.querySelector(`#${id}CaptchaStatus`)?.textContent === "تأیید شد", mode, { timeout: 5000 });
  assert.equal(await input.isChecked(), true, "CAPTCHA checks only after the verification delay");
  assert.equal(await input.isDisabled(), true, "verified CAPTCHA stays locked against unchecking");
}

await page.route("https://gcpdxwbjtrfosadtxeod.supabase.co/rest/v1/", (route) => route.fulfill({ status: 200, body: "" })); // mocked Supabase REST reachability
await page.route("https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2", (route) => route.abort());
await page.route("https://unpkg.com/@supabase/supabase-js@2", (route) =>
  route.fulfill({
    status: 200,
    contentType: "application/javascript",
    body: "window.supabase={createClient:function(){return window.__mockDb}};",
  }),
);

await page.addInitScript(() => {
  const rows = {
    profiles: [],
    exams: [],
    questions: [],
    options: [],
    answer_keys: [],
    exam_attempts: [],
    attempt_answers: [],
    app_settings: [],
    exam_categories: [],
    exam_category_settings: [],
    exam_allowed_users: [],
    exam_activity_logs: [],
  };
  let currentUser = null;
  let storedUser = null;
  let storedPassword = null;
  let session = null;
  let next = 0;
  let authListener = null;
  const id = () => "00000000-0000-4000-8000-" + String(++next).padStart(12, "0");
  const matches = (row, filters, inFilters) =>
    filters.every(([key, value]) => row[key] === value) &&
    inFilters.every(([key, values]) => values.includes(row[key]));

  function builder(table) {
    let action = "select";
    let payload = null;
    let filters = [];
    let inFilters = [];
    let gteFilters = [];
    let rangeBounds = null;
    let ordering = null;
    let maxRows = null;
    let selected = "";
    let options = {};
    const b = {
      select(columns, opts) { selected = columns || ""; options = opts || {}; return b; },
      eq(key, value) { filters.push([key, value]); return b; },
      is(key, value) { filters.push([key, value]); return b; },
      gte(key, value) { gteFilters.push([key, value]); return b; },
      range(start, end) { rangeBounds = [start, end]; return b; },
      in(key, values) { inFilters.push([key, values]); return b; },
      order(key, opts) { ordering = [key, opts || {}]; return b; },
      limit(value) { maxRows = value; return b; },
      insert(value) { action = "insert"; payload = value; return b; },
      update(value) { action = "update"; payload = value; return b; },
      delete() { action = "delete"; return b; },
      upsert(value) { action = "upsert"; payload = value; return b; },
      maybeSingle() { return execute(true); },
      single() { return execute(true); },
      then(resolve, reject) { return execute(false).then(resolve, reject); },
    };
    function execute(single) {
      if (action === "select" && table === "exam_category_settings" && window.__failCategorySettingsRead) {
        return Promise.resolve({ data: null, error: { message: "permission denied for table exam_category_settings" }, count: null });
      }
      let tableRows = rows[table];
      let found = tableRows.filter((row) => matches(row, filters, inFilters) && gteFilters.every(([key,value]) => row[key] != null && new Date(row[key]).getTime() >= new Date(value).getTime()));
      if (ordering) {
        const [key, opts] = ordering;
        found = [...found].sort((a, z) => (a[key] > z[key] ? 1 : a[key] < z[key] ? -1 : 0) * (opts.ascending === false ? -1 : 1));
      }
      if (rangeBounds) found = found.slice(rangeBounds[0], rangeBounds[1]+1);
      if (maxRows !== null) found = found.slice(0, maxRows);
      let result = null;
      if (action === "select") {
        result = found.map((row) => {
          const copy = { ...row };
          if (table === "questions" && selected.includes("options(")) {
            copy.options = rows.options.filter((o) => o.question_id === row.id);
          }
          if (table === "exam_attempts" && selected.includes("exams(")) {
            const ex = rows.exams.find((x) => x.id === row.exam_id);
            copy.exams = ex ? { title: ex.title, duration_minutes: ex.duration_minutes, time_extension_minutes: ex.time_extension_minutes } : null;
          }
          if (table === "exam_attempts" && selected.includes("profiles(")) {
            const p = rows.profiles.find((x) => x.id === row.user_id);
            copy.profiles = p ? { username: p.username, full_name: p.full_name } : null;
          }
          return copy;
        });
      } else if (action === "insert") {
        const values = Array.isArray(payload) ? payload : [payload];
        result = values.map((value) => {
          const row = { id: id(), created_at: new Date().toISOString(), ...value };
          if (table === "exams") { row.published = false; row.created_by = currentUser?.id; row.archived = false; row.starts_at = value.starts_at ?? null; row.ends_at = value.ends_at ?? null; }
          if (table === "questions") { row.points = 1; row.created_at = new Date().toISOString(); }
          if (table === "exam_attempts") {
            row.started_at = new Date().toISOString(); row.status = "in_progress";
            const exam = rows.exams.find((item) => item.id === row.exam_id);
            const categories = new Set(row.category_results?.selected_category_ids || []);
            let selectedQuestions = rows.questions.filter((question) => question.exam_id === row.exam_id && categories.has(question.category_id));
            selectedQuestions = [...selectedQuestions].sort((a, b) => (a.sort_order || 0) - (b.sort_order || 0));
            const limit = Number(exam?.question_limit || 0);
            selectedQuestions = selectedQuestions.slice(0, Math.min(limit > 0 ? limit : 10000, 10000));
            row.question_ids = selectedQuestions.map((question) => question.id);
            row.category_results = { ...(row.category_results || {}), selected_question_ids: row.question_ids };
          }
          tableRows.push(row);
          return row;
        });
      } else if (action === "update") {
        result = found.map((row) => Object.assign(row, payload));
      } else if (action === "upsert") {
        const values = Array.isArray(payload) ? payload : [payload];
        result = values.map((value) => {
          const row = tableRows.find((r) => r.attempt_id === value.attempt_id && r.question_id === value.question_id);
          if (row) Object.assign(row, value);
          else { const created = { id: id(), ...value }; tableRows.push(created); return created; }
          return row;
        });
      } else if (action === "delete") {
        const deleted = found;
        rows[table] = tableRows.filter((row) => !matches(row, filters, inFilters));
        result = deleted;
      }
      if (options.count === "exact") {
        const count = action === "select" ? found.length : (result || []).length;
        return Promise.resolve({ data: options.head ? null : (single ? found[0] || null : result), error: null, count });
      }
      if (single) return Promise.resolve({ data: Array.isArray(result) ? result[0] || null : result, error: null, count: null });
      return Promise.resolve({ data: result, error: null, count: null });
    }
    return b;
  }

  const db = {
    auth: {
      async setSession() { return { data: { user: currentUser, session }, error: null }; },
      async signInWithPassword({ email, password } = {}) {
        if (!storedUser || !email || storedUser.email !== email || password !== storedPassword) return { data: { user: null, session: null }, error: { code: "invalid_credentials", message: "Invalid login credentials" } };
        currentUser = storedUser; session = { access_token: "mock-token", user: currentUser };
        if (authListener) authListener("SIGNED_IN", session);
        return { data: { user: currentUser, session }, error: null };
      },
      async signUp() { return { data: { user: null, session: null }, error: { message: "Use register-user function" } }; },
      async refreshSession() { return { data: { session }, error: null }; },
      async getUser() { return { data: { user: currentUser }, error: null }; },
      async getSession() { return { data: { session }, error: null }; },
      async signOut() {
        currentUser = null; session = null;
        if (authListener) authListener("SIGNED_OUT", null);
        return { error: null };
      },
      onAuthStateChange(callback) {
        authListener = callback;
        return { data: { subscription: { unsubscribe() {} } } };
      },
    },
    functions: {
      async invoke(name, { body } = {}) {
        if (name === "admin-create-category") {
          const category = { id: id(), name: body.name, created_at: new Date().toISOString() };
          rows.exam_categories.push(category);
          return { data: { category }, error: null };
        }
        if (name === "admin-reset-user-password") {
          if (currentUser?.id !== rows.profiles.find(p=>p.role==="admin")?.id || body.new_password.length < 8) return { data: { error: "Unauthorized or invalid password" }, error: null };
          return { data: { success: true, username: rows.profiles.find(p=>p.id===body.user_id)?.username }, error: null };
        }
        if (name === "change-password") {
          if (body.current_password !== storedPassword || body.new_password.length < 8 || body.new_password === body.current_password) return { data: { error: "Current password is incorrect" }, error: null };
          storedPassword = body.new_password;
          return { data: { success: true }, error: null };
        }
        if (name === "login-user") {
          const email = "u" + Array.from(body.username).map(ch => ch.charCodeAt(0).toString(16).padStart(2, "0")).join("") + "@accounts.online-exam.invalid";
          if (!storedUser || storedUser.email !== email) return { data: { error: "این نام کاربری ثبت نشده است.", code: "username_not_found" }, error: null };
          if (body.password !== storedPassword) return { data: { error: "رمز عبور اشتباه است.", code: "invalid_credentials" }, error: null };
          currentUser = storedUser;
          session = { access_token: "mock-token", refresh_token: "mock-refresh", user: currentUser };
          if (authListener) authListener("SIGNED_IN", session);
          return { data: { ok: true, session }, error: null };
        }
        if (name !== "register-user") return { data: null, error: { message: "Unknown function" } };
        currentUser = { id: id(), email: "u" + Array.from(body.username).map(ch => ch.charCodeAt(0).toString(16).padStart(2, "0")).join("") + "@accounts.online-exam.invalid" };
        storedUser = currentUser;
        storedPassword = body.password;
        rows.profiles.push({ id: currentUser.id, username: body.username, full_name: body.full_name, role: "admin", phone: body.phone });
        session = { access_token: "mock-token", refresh_token: "mock-refresh", user: currentUser };
        return { data: { ok: true, session }, error: null };
      },
    },
    from(table) { return builder(table); },
    rpc(name, args) {
      if (name === "get_exam_question_count") {
        const exam = rows.exams.find((item) => item.id === args.p_exam_id);
        const categories = new Set(args.p_category_ids || []);
        const count = rows.questions.filter((question) => question.exam_id === args.p_exam_id && categories.has(question.category_id)).length;
        const limit = Number(exam?.question_limit || 0);
        return Promise.resolve({ data: Math.min(count, Math.min(limit > 0 ? limit : 10000, 10000)), error: null });
      }
      if (name === "get_exam_answer_keys_for_attempt") return Promise.resolve({ data: rows.answer_keys, error: null });
      if (name === "heartbeat_exam_attempt") {
        const attempt = rows.exam_attempts.find((row) => row.id === args.p_attempt_id);
        if (attempt) attempt.last_seen_at = new Date().toISOString();
        return Promise.resolve({ data: true, error: null });
      }
      return Promise.resolve({ data: null, error: null });
    },
  };
  window.__mockDb = db;
  window.__mockRows = rows;
  const nativeFetch = window.fetch.bind(window);
  window.fetch = async (input, init) => {
    if (String(input).includes("/functions/v1/submit-exam")) {
      const body = JSON.parse(init.body);
      if (window.__failSubmitOnce) {
        window.__failSubmitOnce = false;
        return new Response(JSON.stringify({ error: "Attempt is not writable" }), { status: 500, headers: { "content-type": "application/json" } });
      }
      const attempt = rows.exam_attempts.find((a) => a.id === body.attempt_id);
      if (attempt) { attempt.status = "submitted"; attempt.score = 1; attempt.max_score = 1; attempt.submitted_at = new Date().toISOString(); attempt.category_results = [{ category_name: "QA category", score: 1, max_score: 1, percentage: 100 }]; }
      return new Response(JSON.stringify({ score: 1, max_score: 1, percentage: 100, correct_count: 1, incorrect_count: 0, unanswered_count: 0, category_breakdown: [{ category_name: "QA category", score: 1, max_score: 1, percentage: 100 }] }), { status: 200, headers: { "content-type": "application/json" } });
    }
    return nativeFetch(input, init);
  };
});

let stage = "browser launch";
async function answerTextDialog(expected) {
  const card = page.locator(".admin-dialog-card").last();
  await card.waitFor({ state: "visible" });
  await card.locator("input").fill(expected);
  await card.locator(".accept").click();
  await card.waitFor({ state: "detached" });
}
async function cancelMathDialog() {
  const card = page.locator(".admin-dialog-card").last();
  await card.waitFor({ state: "visible" });
  await card.locator(".cancel").click();
  await card.waitFor({ state: "detached" });
}
async function acceptAdminConfirm() {
  const card = page.locator(".admin-dialog-card").last();
  await card.waitFor({ state: "visible" });
  await card.locator(".accept").click();
  await card.waitFor({ state: "detached" });
}
async function closeNoticeIfVisible() {
  const close = page.locator(".admin-dialog-card .notice-close").last();
  try {
    await close.waitFor({ state: "visible", timeout: 1200 });
    await close.click();
    await close.waitFor({ state: "detached" });
  } catch {}
}
try {
  stage = "initial page and theme controls";
  await page.goto("http://127.0.0.1:" + address.port + "/");
  const supportLink = page.locator('#contactMenu a[href^="tel:"]');
  assert.equal(await supportLink.getAttribute("href"), "tel:09336369006", "support button calls the saved support number");
  assert.ok(!(await supportLink.innerText()).includes("09336369006"), "support phone number is not printed in the menu");
  await page.locator("#contactFabButton").click();
  await page.locator("#contactMenu.menu-visible").waitFor();
  await page.locator("#contactFabButton").click();
  assert.equal(await page.locator("#contactMenu").getAttribute("aria-hidden"), "true", "contact menu begins closing accessibly");
  await page.locator("#contactMenu.hidden").waitFor({ timeout: 2000 });
  assert.ok(await page.locator('link[rel="manifest"]').count(), "PWA manifest is linked");
  const pwaManifest = await (await page.request.get("http://127.0.0.1:" + address.port + "/manifest.json")).json();
  assert.equal(pwaManifest.name, "آزمون کنکورینو", "PWA name");
  assert.ok(pwaManifest.icons.some(icon => icon.sizes === "192x192"), "192px install icon");
  assert.ok(await page.request.get("http://127.0.0.1:" + address.port + "/sw.js").then(response => response.ok()), "service worker is served");
  await page.waitForFunction(async () => !!(await navigator.serviceWorker.getRegistration()), null, { timeout: 8000 });
  assert.ok(await page.locator("#themeToggle svg").count() === 1, "theme button uses inline SVG");
  await page.locator("#themeToggle").click();
  assert.ok(await page.locator("body").evaluate((el) => el.classList.contains("dark")), "dark mode toggle");
  await page.locator("#themeToggle").click();
  assert.ok(!(await page.locator("body").evaluate((el) => el.classList.contains("dark"))), "light mode toggle");

  assert.equal(await page.locator("#contactFabButton").getAttribute("type"), "button", "floating contact opens contact choices");
  await page.locator("#contactFabButton").click();
  assert.ok(await page.locator("#contactMenu").isVisible(), "contact menu opens");
  assert.equal(await page.locator("#contactMenu a[href='https://konkorinu.ir']").count(), 1, "website contact link is preserved");
  assert.equal(await page.locator("#contactMenu a[href='https://www.instagram.com/konkorinu/']").count(), 1, "Instagram contact link is preserved");
  assert.equal(await page.locator("#contactMenu a[href='https://wa.me/989336369006']").count(), 1, "WhatsApp contact link is preserved");
  assert.equal(await page.locator("#contactMenu a[href='tel:09336369006']").count(), 1, "support phone was added");
  await page.locator("#contactFabButton").click();
  await page.waitForFunction(() => document.querySelector("#contactMenu")?.getAttribute("aria-hidden") === "true" && document.querySelector("#contactMenu")?.classList.contains("hidden"), null, { timeout: 2000 });
  assert.ok(await page.locator("#contactMenu").evaluate(el => el.classList.contains("hidden")), "contact menu closes after its animation");

  stage = "login checkbox CAPTCHA and username field";
  assert.equal(await page.locator("#loginUsername").getAttribute("placeholder"), null, "username field has no hint");
  assert.equal(await page.locator("body").textContent().then((x) => x.includes("تأیید تیک فقط در همین تب ذخیره می‌شود")), false, "checkbox persistence note is removed");
  assert.ok(!(await page.locator("#loginBtn").isDisabled()), "login button is available to explain missing fields and CAPTCHA");
  await page.locator("#loginUsername").fill("");
  await page.locator("#loginPassword").fill("");
  await page.locator("#loginBtn").click();
  assert.ok((await page.locator("#loginMsg").textContent()).includes("نام کاربری را وارد کن"), "login explains missing username");
  await page.locator("#loginUsername").fill("qaadmin");
  await page.locator("#loginPassword").fill("12345678");
  await page.locator("#loginBtn").click();
  assert.ok((await page.locator("#loginMsg").textContent()).includes("تأیید"), "login explains missing checkbox CAPTCHA verification");
  assert.ok(await page.locator("#welcomeSplash").evaluate(el => el.classList.contains("hidden")), "loading splash stays hidden until authentication succeeds");
  await solveCaptcha("login");
  assert.equal(await page.locator("#loginCaptchaStatus").textContent(), "تأیید شد", "login checkbox CAPTCHA state is accepted");
  await page.locator("#loginBtn").click();

  stage = "signup form and checkbox CAPTCHA";
  await page.locator("#signupModeTab").click();
  assert.ok(await page.locator("#signupForm").evaluate((el) => el.classList.contains("auth-enter")), "signup tab animates into view");
  assert.equal(await page.locator("#signupUsername").getAttribute("placeholder"), null, "signup username field has no hint");
  assert.ok(!(await page.locator("#signupBtn").isDisabled()), "signup button is available to explain missing fields and CAPTCHA");
  await page.locator("#signupBtn").click();
  assert.ok((await page.locator("#signupMsg").textContent()).includes("نام کاربری را وارد کن"), "signup explains missing username");
  await page.locator("#signupUsername").fill("qaadmin");
  await page.locator("#signupBtn").click();
  assert.ok((await page.locator("#signupMsg").textContent()).includes("نام و نام خانوادگی"), "signup explains missing full name");
  await page.locator("#signupFullName").fill("QA Admin");
  await page.locator("#signupBtn").click();
  assert.ok((await page.locator("#signupMsg").textContent()).includes("رمز عبور را وارد کن"), "signup explains missing password");
  await page.locator("#signupPassword").fill("12345678");
  await page.locator("#signupBtn").click();
  assert.ok((await page.locator("#signupMsg").textContent()).includes("تکرار رمز عبور"), "signup explains missing password confirmation");
  await page.locator("#signupPasswordConfirm").fill("12345678");
  await page.locator("#signupBtn").click();
  assert.ok((await page.locator("#signupMsg").textContent()).includes("شماره تلفن همراه را وارد کن"), "signup explains missing phone");
  await page.locator("#signupPhone").fill("09123456789");
  await page.locator("#signupBtn").click();
  assert.ok((await page.locator("#signupMsg").textContent()).includes("تأیید"), "signup explains missing checkbox CAPTCHA verification");
  assert.ok(await page.locator("#welcomeSplash").evaluate(el => el.classList.contains("hidden")), "signup splash stays hidden until account creation succeeds");
  await solveCaptcha("signup");
  assert.equal(await page.locator("#signupCaptchaStatus").textContent(), "تأیید شد", "signup checkbox CAPTCHA state is accepted");

  stage = "signup and profile boot";
  await page.locator("#signupUsername").fill("qaadmin");
  await page.locator("#signupFullName").fill("QA Admin");
  await page.locator("#signupPhone").fill("۰۹۱۲۳۴۵۶۷۸۹");
  await page.locator("#signupPassword").fill("12345678");
  await page.locator("#signupPasswordConfirm").fill("12345678");
  await page.locator("#signupBtn").click();
  await page.locator("#welcomeSplash").waitFor({ state: "visible" });
  await page.locator("#app").waitFor({ state: "visible" });
  assert.ok((await page.locator("#welcome").textContent()).includes("QA Admin"), "welcome greeting uses full display name");
  assert.equal(await page.locator("#profilePhone").count(), 0, "signup phone is not displayed in participant profile");
  assert.equal(await page.locator("#welcomeSplash .splash-progress span").evaluate(el => getComputedStyle(el).animationDuration), "2s", "welcome splash progress lasts two seconds");
  await page.locator("#logout").click();
  await page.locator("#auth").waitFor({ state: "visible" });
  await page.waitForFunction(() => document.querySelector("#loginCaptchaCheck"));
  await page.locator("#loginUsername").fill("notregistered");
  await page.locator("#loginPassword").fill("12345678");
  await solveCaptcha("login");
  await page.locator("#loginBtn").click();
  await page.waitForFunction(() => document.querySelector("#loginMsg").textContent.includes("نام کاربری ثبت نشده است"));
  await page.locator("#loginUsername").fill("qaadmin");
  await page.locator("#loginPassword").fill("wrong-pass");
  await solveCaptcha("login");
  await page.locator("#loginBtn").click();
  await page.waitForFunction(() => document.querySelector("#loginMsg").textContent.includes("رمز عبور اشتباه است"));
  await page.locator("#loginPassword").fill("12345678");
  await solveCaptcha("login");
  await page.locator("#loginBtn").click();
  await page.locator("#welcomeSplash").waitFor({ state: "visible" });
  await page.locator("#app").waitFor({ state: "visible" });

  stage = "admin panel and categorized sections";
  await page.locator("#adminPanel").waitFor({ state: "visible" });
  await page.locator(".admin-tabbar button").first().click();
  assert.ok(await page.locator("#contactFab").evaluate(el => getComputedStyle(el).display === "none"), "floating contact button is hidden in admin");
  assert.ok(await page.locator(".admin-tabbar button").count() >= 5, "admin sections grouped into tabs");
  await page.locator(".admin-tabbar button").first().click();
  assert.equal(await page.locator("#examStartDisplay").count(), 1, "start access date-time field exists");
  assert.equal(await page.locator("#examEndDisplay").count(), 1, "end access date-time field exists");
  await page.locator("#examStartPickerButton").click();
  assert.ok(await page.locator(".jalali-picker[role=dialog]").isVisible(), "Persian calendar opens on tap");
  await page.locator(".jalali-picker .picker-month").selectOption("12");
  await page.locator(".jalali-picker .cal-grid button").first().click();
  await page.locator(".jalali-picker .picker-confirm").click();
  assert.ok(await page.locator("#examStartDisplay").inputValue(), "calendar selection populates start field");
  assert.ok(await page.locator("#examStartValue").inputValue(), "calendar converts and stores a Jalali date, including month 12");
  await page.locator("#examEndPickerButton").click();
  assert.ok(await page.locator(".jalali-picker[role=dialog]").isVisible(), "end date calendar opens");
  await page.locator(".jalali-picker .picker-cancel").click();

  stage = "create category for exam";
  await page.locator(".admin-tabbar button").nth(1).click();
  await page.locator("#categoryName").fill("QA category");
  await page.locator("#categoryForm button").click();
  await page.locator("#categoryList .item").first().waitFor();

  stage = "exam creation and question management";
  await page.locator(".admin-tabbar button").first().click();
  await page.locator("#title").fill("QA test exam");
  await page.locator("#duration").fill("5");
  await page.evaluate(() => {
    const start = new Date(Date.now() - 60000).toISOString();
    const end = new Date(Date.now() + 2 * 60 * 60 * 1000).toISOString();
    document.querySelector("#examStartValue").value = start;
    document.querySelector("#examEndValue").value = end;
    document.querySelector("#examStartDisplay").value = "زمان شروع آزمون";
    document.querySelector("#examEndDisplay").value = "زمان پایان آزمون";
  });
  await page.locator('#newExam button[type="submit"]').click();
  await page.locator("#adminExams .item").first().waitFor();
  const persistedAccess = await page.evaluate(() => window.__mockRows.exams[0]);
  assert.ok(persistedAccess.starts_at && persistedAccess.ends_at, "both access dates are persisted with the exam");
  assert.ok(new Date(persistedAccess.ends_at) > new Date(persistedAccess.starts_at), "persisted access end follows start");
  await page.locator("#adminExams .add").first().click();
  const questionForm = page.locator("#adminExams .questionForm").first();
  await questionForm.locator("textarea").fill("Which option is correct?");
  await questionForm.locator(".questionCategory").selectOption({ index: 1 });
  const optionInputs = questionForm.locator(".options input.question-option-input");
  await optionInputs.nth(0).fill("Correct");
  await optionInputs.nth(1).fill("Wrong 1");
  await optionInputs.nth(2).fill("Wrong 2");
  await optionInputs.nth(3).fill("Wrong 3");
  await questionForm.locator(".correctAnswer").nth(2).check();
  await questionForm.locator("button[type=submit],button").last().click();
  const savedQuestion = await page.evaluate(() => ({ question: window.__mockRows.questions[0], options: window.__mockRows.options, keys: window.__mockRows.answer_keys }));
  assert.ok(savedQuestion.question, "question saves when a category is selected");
  assert.equal(savedQuestion.keys.length, 1, "selected correct answer creates answer key");
  assert.equal(savedQuestion.options.find(option => option.id === savedQuestion.keys[0].correct_option_id)?.sort_order, 2, "correct answer is mapped to selected option, not the category select");
  assert.equal(await questionForm.locator("textarea").inputValue(), "", "question form clears after a successful save");
  assert.ok(!(await page.locator(".exam-question-bank").first().evaluate(el => el.open)), "question bank stays collapsed after saving");
  await page.locator(".exam-question-bank > summary").first().click();
  await page.locator(".question-entry > summary").first().click();
  assert.equal(await page.locator(".question-entry-content .question-answer-option").count(), 4, "opening a saved question reveals its four options");
  assert.equal(await page.locator(".question-entry-content .question-answer-option.is-correct").count(), 1, "saved question clearly marks exactly one correct option");
  assert.equal(await page.locator(".question-entry-content .correct-answer-badge").textContent(), "پاسخ صحیح", "correct option badge is visible");
  const categoryAssignment = page.locator("#adminExams .categoryAssign").first();
  await categoryAssignment.locator(".examCategorySelect").selectOption({ index: 1 });
  await categoryAssignment.locator("button").click();
  await closeNoticeIfVisible();
  await page.locator("#adminExams .publish").first().click();
  await answerTextDialog("QA test exam");
  stage = "published exam remains visible when category settings query errors";
  await page.evaluate(() => { document.body.classList.remove("is-admin"); document.querySelector(".user-navigation").style.display = "flex"; window.__failCategorySettingsRead = true; document.getElementById("examsTab").click(); });
  await page.waitForFunction(() => document.querySelector("#examsPanel .exam-list-card")?.textContent.includes("permission denied for table exam_category_settings"));
  assert.ok((await page.locator("#examsPanel .exam-list-card").first().textContent()).includes("QA test exam"), "published exam card stays visible on settings read error");
  assert.ok((await page.locator("#examsPanel .exam-list-card").first().textContent()).includes("permission denied for table exam_category_settings"), "settings error is shown inside the exam card");
  assert.ok(await page.locator("#examsPanel .exam-start").first().isDisabled(), "exam cannot start without loaded category settings");
  await page.evaluate(() => { window.__failCategorySettingsRead = false; document.getElementById("examsTab").click(); });
  await page.waitForFunction(() => !document.querySelector("#examsPanel .exam-list-card")?.textContent.includes("permission denied for table exam_category_settings"));
  stage = "switch to published exam list";
  await page.evaluate(() => { document.body.classList.remove("is-admin"); document.querySelector(".user-navigation").style.display = "flex"; document.getElementById("examsTab").click(); });
  await page.locator("#examsPanel button").first().waitFor();

  stage = "start exam and autosave";
  await page.locator("#examsPanel .exam-start").first().click();
  await page.locator("#examStartModalConfirm").waitFor({ state: "visible" });
  assert.ok((await page.locator(".exam-start-modal").textContent()).includes("تعداد سؤال"), "graphical start popup shows exam details");
  await page.locator("#examStartModalConfirm").click();
  await page.locator("#takePanel").waitFor({ state: "visible" });
  assert.ok((await page.locator("#timer").textContent()).includes(":"), "global timer begins after start");
  await page.locator("#questions input[type=radio]").first().check();
  await page.waitForTimeout(250);
  assert.ok((await page.locator("#takeMsg").textContent()).includes("پاسخ ذخیره شد"), "answer autosave");

  stage = "prevent exiting during exam";
  assert.ok(await page.locator("#back").evaluate(el=>el.classList.contains("hidden")), "exam exit button is hidden");
  assert.ok(await page.locator("#takeCategory").textContent().then(x=>x.includes("سؤال")), "exam category and question progress visible");

  stage = "last question navigation notice";
  assert.ok(await page.locator("#questionNext").evaluate(el=>el.classList.contains("is-end")), "next question is visually inactive on the last question");
  await page.locator("#questionNext").evaluate(el=>el.click());
  assert.ok((await page.locator("#takeMsg").textContent()).includes("سؤال‌ها به پایان رسیده‌اند"), "last question click announces that questions ended");
  stage = "submit exam retry and results";
  await page.evaluate(() => { window.__failSubmitOnce = true; });
  await page.locator("#submit").click();
  await acceptAdminConfirm();
  await page.waitForFunction(() => document.querySelector("#takeMsg").textContent.includes("Attempt is not writable"));
  assert.equal(await page.locator("#submit").isDisabled(), false, "submit button re-enables after failed submission");
  assert.equal(await page.evaluate(() => window.__mockRows.exam_attempts[0].status), "in_progress", "failed submit leaves attempt active for retry");
  await page.locator("#submit").click();
  await acceptAdminConfirm();
  await page.locator("#resultsPanel").waitFor({ state: "visible" });
  assert.ok((await page.locator("#myResults").textContent()).includes("1"), "exam submission and result");
  assert.ok((await page.locator("#myResults").textContent()).includes("QA category"), "per-category percentage is shown");
  assert.ok((await page.locator("#myResults").textContent()).includes("پس از پایان زمان آزمون"), "answer review stays locked before the allotted timer ends");
  assert.equal(await page.locator("#myResults button").count(), 0, "no answer review button appears before the timer ends");

  await page.locator("#resultsTab").click();
  await page.locator("#examsTab").click();
  await page.locator("#adminTab").click();
  await page.locator(".admin-tabbar button").nth(2).click();
  await page.locator("#backupExport").waitFor({ state: "visible" });
  assert.equal(await page.locator("#backupImportFile").getAttribute("type"), "file", "backup restore picker is present");
  await page.locator("#adminExams .exam-advanced-settings").first().waitFor({ state: "attached" });
  assert.ok(await page.locator("#adminExams .exam-advanced-settings").count() > 0, "per-exam advanced controls render in admin");
  assert.equal(await page.locator("#exportResults").evaluate(el => typeof el.onclick), "function", "Excel-compatible results export is wired to the admin button");
  assert.equal(await page.locator("#exportUsers").evaluate(el => typeof el.onclick), "function", "Excel-compatible user export is wired to the admin button");
  await page.locator(".admin-tabbar button").first().click();
  stage = "protect history and publish/unpublish";
  await page.locator("#adminExams .delete").first().click();
  await cancelMathDialog();
  assert.equal(await page.locator("#adminExams > .item").count(), 1, "cancelled math challenge leaves exam unchanged");
  const questionBank = page.locator("#adminExams .exam-question-bank").first();
  await questionBank.locator(":scope > summary").click();
  const firstQuestion = questionBank.locator(".question-entry").first();
  await firstQuestion.locator(":scope > summary").click();
  await firstQuestion.locator(".qList button.red, .question-entry-controls button.red").first().waitFor({ state: "visible" });
  await firstQuestion.locator(".question-entry-controls button.red").click();
  await closeNoticeIfVisible();
  assert.equal(await page.locator("#adminExams .qList button.red").count(), 1, "attempt history protects question deletion");
  await page.locator("#adminExams .add").first().click();
  assert.ok(await page.locator("#adminExams .questionForm").first().evaluate((el) => el.classList.contains("hidden")), "published exam blocks question editing");
  await page.locator("#adminExams .publish").first().click();
  await answerTextDialog("QA test exam");
  await page.waitForFunction(() => document.querySelector("#examsPanel").textContent.includes("هنوز آزمون منتشرشده‌ای وجود ندارد"));
  await page.locator("#adminExams .publish").first().click();
  await answerTextDialog("QA test exam");
  await page.locator("#examsTab").click();
  await page.locator("#examsPanel button").first().waitFor({ state: "visible" });

  stage = "logout then login using username and password only";
  await page.locator("#logout").click();
  await page.locator("#auth").waitFor({ state: "visible" });
  assert.equal(await page.locator("#loginUsername").inputValue(), "qaadmin", "logout clears password but remembers username for the next sign-in");
  assert.equal(await page.locator("#loginPassword").inputValue(), "", "logout never remembers the password");
  assert.equal(await page.locator("#loginCaptchaStatus").textContent(), CAPTCHA_RESET_STATUS, "login checkbox CAPTCHA resets after logout");
  assert.equal(await page.locator("#signupCaptchaStatus").textContent(), CAPTCHA_RESET_STATUS, "signup checkbox CAPTCHA resets after logout");
  await page.evaluate(() => { const p=window.__mockRows.profiles.find(x=>x.username==="qaadmin"); if(p)p.role="participant"; });
  await page.locator("#loginUsername").fill("qaadmin");
  await page.locator("#loginPassword").fill("12345678");
  await solveCaptcha("login");
  await page.locator("#loginBtn").click();
  await page.locator("#welcomeSplash").waitFor({ state: "visible" });
  await page.locator("#app").waitFor({ state: "visible" });
  stage = "participant dashboard, calendar, archive, personalization and device diagnostics";
  await page.locator("#userFeatureTabs").waitFor({ state: "visible" });
  await page.locator("#dashboardPanel").waitFor({ state: "visible" });
  assert.ok(!(await page.locator("#profileCard").isVisible()), "profile summary is removed from dashboard");
  assert.ok((await page.locator("#welcome").textContent()).includes("QA Admin"), "participant welcome uses display name");
  await page.locator("#calendarTab").click();
  await page.locator("#calendarPanel").waitFor({ state: "visible" });
  assert.ok(await page.locator("#examCalendarGrid button").count() > 0, "Persian exam calendar renders days");
  const calendarTitle = await page.locator("#calendarMonthTitle").textContent();
  assert.doesNotMatch(calendarTitle, /[۰-۹][٬,][۰-۹]/, "Persian calendar year is displayed without digit-group separators");
  await page.locator("#archiveTab").click();
  await page.locator("#archivePanel").waitFor({ state: "visible" });
  assert.ok((await page.locator("#participantArchive").textContent()).includes("QA test exam"), "participant archive lists completed exam");
  assert.ok((await page.locator("#participantArchive").textContent()).includes("پس از پایان زمان آزمون"), "archive keeps review locked before timer expiry");
  await page.evaluate(() => { window.__mockRows.exam_attempts[0].started_at = new Date(Date.now() - 6 * 60 * 1000).toISOString(); });
  await page.evaluate(() => {
    const attempt = window.__mockRows.exam_attempts[0];
    const examId = attempt.exam_id;
    for (let i = 2; i <= 24; i++) {
      const id = "qa-scroll-question-" + i;
      window.__mockRows.questions.push({ id, exam_id: examId, prompt: "سؤال آزمایشی برای بررسی اسکرول شماره " + i, sort_order: i, category_id: window.__mockRows.questions[0].category_id });
      window.__mockRows.options.push({ id: id + "-a", question_id: id, option_text: "گزینه اول", sort_order: 1 }, { id: id + "-b", question_id: id, option_text: "گزینه دوم", sort_order: 2 });
      attempt.question_ids.push(id);
    }
  });
  await page.locator("#archiveTab").click();
  await page.locator("#participantArchive button").filter({ hasText: "مشاهده کارنامه و پاسخ‌ها" }).waitFor();
  await page.locator("#participantArchive button").filter({ hasText: "مشاهده کارنامه و پاسخ‌ها" }).click();
  await page.locator(".exam-review-modal").waitFor({ state: "visible" });
  assert.ok((await page.locator(".exam-review-content").textContent()).includes("پاسخ انتخابی شما"), "review shows the participant's selected answer");
  assert.ok((await page.locator(".exam-review-content").textContent()).includes("پاسخ صحیح"), "review shows the correct answer after timer expiry");
  const reviewScroller = page.locator(".answer-review-modal");
  const scrollMetrics = await reviewScroller.evaluate(el => ({ scrollHeight: el.scrollHeight, clientHeight: el.clientHeight }));
  assert.ok(scrollMetrics.scrollHeight > scrollMetrics.clientHeight, "long answer review has a scrollable viewport");
  await reviewScroller.evaluate(el => { el.scrollTop = el.scrollHeight; });
  const lastReviewQuestion = page.locator(".exam-review-content > .item").last();
  await lastReviewQuestion.waitFor();
  assert.ok(await lastReviewQuestion.evaluate(el => { const r = el.getBoundingClientRect(); return r.bottom <= window.innerHeight + 2 && r.top >= 0; }), "participant can scroll to the final reviewed question");
  await page.locator(".exam-review-modal button").first().click();
  await page.locator("#settingsTab").click();
  await page.locator("#settingsPanel").waitFor({ state: "visible" });
  assert.ok(await page.locator("#profileCard").isVisible(), "profile summary is inside settings");
  assert.ok((await page.locator("#loginForgotPasswordNote").textContent()).includes("اگر رمز عبور خود را فراموش کرده‌اید"), "forgotten-password support guidance remains on the login form");
  assert.equal((await page.locator("#settingsPanel").textContent()).includes("اگر رمز عبور خود را فراموش کرده‌اید"), false, "forgotten-password support guidance is absent from settings");
  await page.locator("#settingsChangePassword").click();
  await page.locator('.password-change-card input[name="current"]').fill("12345678");
  await page.locator('.password-change-card input[name="next"]').fill("87654321");
  await page.locator('.password-change-card input[name="confirm"]').fill("87654321");
  await page.locator('.password-change-card button[type="submit"]').click();
  await page.locator(".password-change-card").waitFor({ state: "hidden" });
  await page.locator("#fontScale").selectOption("1.08");
  await page.locator("#accentChoice").selectOption("emerald");
  await page.locator("#reduceMotionToggle").check();
  assert.ok(await page.locator("body").evaluate(el=>el.classList.contains("reduce-motion")), "reduced motion preference applies");
  await page.locator("#runDeviceCheck").click();
  await page.waitForFunction(() => document.querySelector("#deviceCheckResult").textContent.includes("دسترسی به سرور آزمون"));
  assert.ok((await page.locator("#deviceCheckResult").textContent()).includes("در دسترس"), "device diagnostics checks Supabase reachability");
  await page.locator("#dashboardTab").click();
  await page.locator("#dashboardPanel").waitFor({ state: "visible" });
  await page.locator("#logout").click();
  await solveCaptcha("login");
  assert.equal(await page.locator("#loginCaptchaStatus").textContent(), "تأیید شد", "checkbox CAPTCHA is solved before refresh");
  await page.reload();
  await page.waitForFunction(() => document.querySelector("#loginCaptchaCheck"));
  assert.equal(await page.locator("#loginCaptchaStatus").textContent(), CAPTCHA_RESET_STATUS, "login checkbox CAPTCHA resets on page refresh");
  assert.equal(await page.locator("#signupCaptchaStatus").textContent(), CAPTCHA_RESET_STATUS, "signup checkbox CAPTCHA resets on page refresh");
  assert.equal(await page.locator("body").textContent().then((x) => x.includes("تأیید تیک فقط در همین تب ذخیره می‌شود")), false, "checkbox persistence note is absent");

  console.log("PASS: browser smoke test covered checkbox CAPTCHA refresh reset, animated auth tabs, theme, signup/login/logout, support, exam creation, question/options, publish/unpublish, graphical start dialog, last-question notice, failed-submit retry, autosave/submission, results, and history guards.");
} catch (error) {
  fs.writeFileSync("browser-smoke-report.txt", "Failed stage: " + stage + "\\n" + (error?.stack || String(error)));
  throw error;
} finally {
  await browser.close();
  await new Promise((resolve) => server.close(resolve));
}
