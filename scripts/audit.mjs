import fs from "node:fs";
import assert from "node:assert/strict";

const html = fs.readFileSync(new URL("../index.html", import.meta.url), "utf8");
const edge = fs.readFileSync(new URL("../supabase/functions/submit-exam/index.ts", import.meta.url), "utf8");
const registerFn = fs.readFileSync(new URL("../supabase/functions/register-user/index.ts", import.meta.url), "utf8");
const loginFn = fs.readFileSync(new URL("../supabase/functions/login-user/index.ts", import.meta.url), "utf8");
const scripts = [...html.matchAll(/<script>([\s\S]*?)<\/script>/g)].map((m) => m[1]);
assert.ok(scripts.length > 0, "Inline application script is present");
new Function(scripts.join("\n"));
console.log("PASS: JavaScript syntax");

const ids = [...html.matchAll(/\bid="([^"]+)"/g)].map((m) => m[1]);
const duplicates = ids.filter((id, i) => ids.indexOf(id) !== i);
assert.deepEqual(duplicates, [], "HTML IDs must be unique");
console.log("PASS: unique DOM IDs");

const staticHandlers = [...html.matchAll(/\$\(["']([^"']+)["']\)\.(onclick|onsubmit|onchange)\s*=/g)].map((m) => m[1]);
const missing = staticHandlers.filter((id) => !ids.includes(id));
assert.deepEqual(missing, [], "Every statically referenced event target must exist");
console.log("PASS: event-handler target IDs");

const required = [
  'id="themeToggle"',
  'id="loginForm"',
  'id="signupForm"',
  'id="loginCaptchaCheck"',
  'id="signupCaptchaCheck"',
  'register-user',
  'id="newExam"',
  'id="submit"',
  'id="back"',
  'functions/v1/submit-exam',
  'profiles(username,full_name)',
  'attempt_answers',
  'savedAnswers',
];
for (const token of required) assert.ok(html.includes(token), `Missing required feature: ${token}`);
assert.ok(edge.includes("grade_exam_attempt") && edge.includes("admin.rpc"), "Edge Function uses atomic grading RPC");
assert.ok(html.includes("upsert({attempt_id:attempt.id,question_id:q.id,selected_option_id:o.id") && html.includes("savedAnswers"), "Answer autosave and resume are wired");
assert.ok(html.includes("function confirmDestructiveAction") && html.includes("async function permanentlyDeleteExam") && html.includes("await permanentlyDeleteExam(x.id)") && html.includes('db.functions.invoke("admin-delete-exam"'), "Exam deletion requires math verification and uses the admin-only server endpoint");
console.log("PASS: key UI/backend wiring and atomic Edge Function");

assert.ok(!/service_role|sb_secret_/i.test(html), "No server secret in public HTML");
assert.ok(!html.includes("challenges.cloudflare.com") && !html.includes("0x4AAAAAAGpjD5v0ycEPjBLz"), "Cloudflare Turnstile is removed from the public login UI");
assert.ok(!registerFn.includes("siteverify") && !registerFn.includes("TURNSTILE_SECRET_KEY"), "Registration no longer requires Turnstile tokens");
assert.ok(!loginFn.includes("siteverify") && !loginFn.includes("TURNSTILE_SECRET_KEY"), "Login no longer requires Turnstile tokens");
console.log("PASS: playful delayed CAPTCHA interaction replaces the static checkbox UI (visual-only; not server-side bot protection)");

const dynamic = [
  'd.querySelector(".publish").onclick=',
  'd.querySelector(".delete").onclick=',
  'd.querySelector(".add").onclick=',
  'd.querySelector(".questionForm").onsubmit=',
  'b.onclick=',
];
for (const token of dynamic) assert.ok(html.includes(token), `Missing dynamic control handler: ${token}`);
assert.ok(html.includes('class="exam-question-bank"') && html.includes('class="correctAnswer"') && html.includes("entry.className=\"question-entry\"") && html.includes('answer.className="question-answer-option"') && html.includes("ثبت سؤال و ادامه") && html.includes("renderAdminQuestionBank"), "single-question authoring, per-option correct selection, and collapsed per-exam question bank");
assert.ok(html.includes('option.id===correctId?" is-correct":"') && html.includes("پاسخ صحیح"), "question bank reveals four options and visually marks the correct answer");
console.log("PASS: dynamic admin/question button handlers");

assert.ok(html.includes("function normalizePhone") && html.includes("replace(/\\D/g,\"\"") , "Phone normalization and input sanitization");
console.log("PASS: phone validation patterns");

const manifest = JSON.parse(fs.readFileSync(new URL("../manifest.json", import.meta.url), "utf8"));
const sw = fs.readFileSync(new URL("../sw.js", import.meta.url), "utf8");
assert.equal(manifest.name, "آزمون کنکورینو", "PWA manifest name");
assert.equal(manifest.display, "standalone", "PWA standalone display");
assert.ok(manifest.icons.some(icon => icon.sizes === "192x192" && icon.type === "image/png"), "PWA 192px icon");
assert.ok(html.includes('rel="manifest" href="./manifest.json"'), "Manifest link in page");
assert.ok(html.includes('navigator.serviceWorker.register("./sw.js")'), "Service worker registration");
assert.ok(sw.includes("caches.open(CACHE_NAME)") && sw.includes("request.mode === \"navigate\""), "Service worker caches the app shell and handles offline navigation");
assert.ok(fs.existsSync(new URL("../icons/icon.svg", import.meta.url)), "PWA vector icon exists");
console.log("PASS: PWA manifest, icon, and offline service worker");

assert.ok(html.includes('id="exportResults"') && html.includes("functions/v1/admin-delete-user"), "Admin result export and protected user deletion");
assert.ok(html.includes("function jalaliToGregorian") && html.includes("function scheduleISO") && html.includes("openSchedulePicker") && html.includes('id="examStartDisplay"') && html.includes('id="examEndDisplay"') && html.includes("starts_at:startISO") && html.includes("ends_at:endISO"), "Persian calendar picker, conversion, and persisted exam access window");
assert.ok(html.includes("category_results") && html.includes("category_name"), "Per-category result breakdown");
assert.ok(html.includes("setupEarlyGame") && html.includes("15000") && html.includes("۵ دقیقه"), "Early exam mini-game flow");
assert.ok(html.includes("exam-taking #takePanel") && html.includes("blockExamEscape"), "Full-screen exam mode and exit guard");
assert.ok(html.includes("function renderDashboard") && html.includes("function renderCalendar") && html.includes("function renderParticipantArchive") && html.includes("function renderAnalytics"), "Participant dashboard, calendar, archive and analytics");
assert.ok(html.includes("function attemptReviewUnlocked") && html.includes("پس از پایان زمان آزمون") && html.includes("مشاهده کارنامه و پاسخ‌ها"), "Participant archive gates answer review until the personal timer ends");
assert.ok(html.includes("answer-review-modal") && html.includes("-webkit-overflow-scrolling:touch") && html.includes("overscroll-behavior-y:contain"), "Answer review uses a dedicated touch-scrollable full-height overlay");
assert.ok(html.includes('modal.className="exam-review-modal answer-review-modal"'), "Participant answer review uses the scrollable modal class");
assert.ok(html.includes('featureCalendarYear.toLocaleString("fa-IR",{useGrouping:false})'), "Persian calendar year is formatted without digit-group separators");
const reviewGate = fs.readFileSync(new URL("../supabase/migrations/20261210120442_gate_answer_review_until_attempt_timer_ends.sql", import.meta.url), "utf8");
assert.ok(reviewGate.includes("Attempt timer has not ended") && reviewGate.includes("v_started_at+make_interval(mins=>v_duration_minutes)") && reviewGate.includes("private.is_admin()"), "Server-side answer key access is blocked until timer expiry");

assert.ok(html.includes("function renderExamQuestionTools") && html.includes("function updateExamQuestionMap") && html.includes("saveIndicator"), "Exam navigation, review markers and autosave status");
assert.ok(html.includes("function applyFeaturePrefs") && html.includes("function featureLoadPrefs") && html.includes("runDeviceCheck"), "Personalization and device/network diagnostics");
assert.ok(sw.includes("konkorinu-pwa-v25"), "PWA cache version is bumped for custom CAPTCHA login and signup");
assert.ok(html.includes('id="loginForgotPasswordNote"') && html.includes("#loginForm .account-help-note") && (html.match(/اگر رمز عبور خود را فراموش کرده‌اید/g)||[]).length===1 && !/settingsPanel[\s\S]{0,3000}loginForgotPasswordNote/.test(html), "Forgot-password support note appears only in the login form, not settings");


const passwordFn = fs.readFileSync(new URL("../supabase/functions/admin-reset-user-password/index.ts", import.meta.url), "utf8");
const adminMigration = fs.readFileSync(new URL("../supabase/migrations/20261209200000_protect_administrator_accounts.sql", import.meta.url), "utf8");
assert.ok(html.includes("showAdminPasswordReset") && html.includes('reset.textContent="تغییر رمز عبور"') && html.includes('db.functions.invoke("admin-reset-user-password"'), "Admin user list exposes real password reset");
assert.ok(passwordFn.includes("auth.admin.updateUserById") && passwordFn.includes('caller?.role !== "admin"') && passwordFn.includes('target.role !== "participant"'), "Password reset is server-side and admin-authorized");
assert.ok(adminMigration.includes("protect_administrator_profile") && adminMigration.includes("protect_administrator_auth_user") && adminMigration.includes("raw_app_meta_data"), "Admin account deletion/demotion protection and server role metadata");
console.log("PASS: administrator protection and password reset wiring");


const deleteExamFn = fs.readFileSync(new URL("../supabase/functions/admin-delete-exam/index.ts", import.meta.url), "utf8");
const changePasswordFn = fs.readFileSync(new URL("../supabase/functions/change-password/index.ts", import.meta.url), "utf8");
const usernameMigration = fs.readFileSync(new URL("../supabase/migrations/20261210104609_secure_usernames_and_admin_exam_delete.sql", import.meta.url), "utf8");
assert.ok(html.indexOf('id="profileCard"') > html.indexOf('id="settingsPanel"'), "Participant profile is inside settings");
assert.ok(!html.includes('id="profilePhone"') && !html.includes('$("profilePhone")'), "Participant profile does not display signup phone");
assert.ok(html.includes('id="welcomeSplash"') && html.includes('await showWelcomeSplash("")') && html.includes('await showWelcomeSplash(fullName)') && html.includes("splashProgress 2s"), "Login and signup show the animated two-second branded splash");
assert.ok(html.includes('id="welcome"') && html.includes('String(p.full_name||"").trim()||"دوست عزیز"'), "Welcome message uses the display name rather than username");
assert.ok(html.includes('اگر رمز عبور خود را فراموش کرده‌اید، با پشتیبانی تماس بگیرید') && html.includes('db.functions.invoke("change-password"'), "Settings provide password-change and forgotten-password support guidance");
assert.ok(html.includes('await logAdminSessionEvent("login",user.id)') && html.includes('if(user&&profile?.role==="admin")await db.from("exam_activity_logs").insert({actor_id:user.id,event_type:"logout"})'), "Only administrator login/logout events are recorded going forward");
assert.ok(deleteExamFn.includes('caller?.role!=="admin"') && deleteExamFn.includes('admin.rpc("admin_delete_exam"'), "Exam deletion is protected by administrator authorization and an atomic database RPC");
assert.ok(changePasswordFn.includes('signInWithPassword') && changePasswordFn.includes('auth.admin.updateUserById'), "Password change verifies current password before update");
assert.ok(usernameMigration.includes("username_reservations") && usernameMigration.includes("profiles_username_lower_uidx") && usernameMigration.includes("check_username_available"), "Usernames are case-insensitively unique and remain reserved after account removal");
assert.ok(html.includes('id="loginForm" class="auth-form" data-mode="login" novalidate') && html.includes('id="signupForm" class="auth-form hidden" data-mode="signup" novalidate'), "Auth forms use explicit Persian field validation");
assert.ok(html.includes("captchaVerifiedFor") && html.includes('id="loginCaptchaCheck"') && html.includes('id="signupCaptchaCheck"') && html.includes("resetCaptcha(\"login\")") && html.includes("برای ادامه، تأیید کن که ربات نیستی") && html.includes(">من ربات نیستم</span>") && !html.includes("من دنبال یه رباتم، شما رباتی؟") && html.includes("دارم بررسی می‌کنم...") && html.includes("},2300)") && html.includes("input.disabled=true") && !html.includes("برای ورود، تیک تأیید را فعال کن"), "Login and signup use the playful delayed, locked CAPTCHA interaction and reset it after attempts");
assert.ok(html.includes('db.functions.invoke("login-user"') && html.includes("username_not_found") && html.includes("رمز عبور اشتباه است") && html.includes("این نام کاربری ثبت نشده است"), "Sign-in uses the login endpoint and gives clear credential diagnostics");
assert.ok(loginFn.includes('from("profiles").select("id")') && loginFn.includes("username_not_found"), "Username diagnostics run server-side inside the login endpoint");
assert.ok(registerFn.includes("auth.admin.createUser") && registerFn.includes("signInWithPassword"), "Registration creates the account and returns a server-created session");
assert.ok(registerFn.includes("SUPABASE_SECRET_KEYS") && loginFn.includes("SUPABASE_PUBLISHABLE_KEYS"), "Auth Edge Functions support current Supabase key-set environment variables");
console.log("PASS: participant account, username reservation, and secure deletion flows");


const hardeningMigration = fs.readFileSync(new URL("../supabase/migrations/20261210122801_attempt_resume_review_and_auto_submit_hardening.sql", import.meta.url), "utf8");
const deleteExamSource = fs.readFileSync(new URL("../supabase/functions/admin-delete-exam/index.ts", import.meta.url), "utf8");
const changePasswordSource = fs.readFileSync(new URL("../supabase/functions/change-password/index.ts", import.meta.url), "utf8");
const registerUserSource = fs.readFileSync(new URL("../supabase/functions/register-user/index.ts", import.meta.url), "utf8");
assert.ok(html.includes("async function submitExpiredAttempt") && html.includes("await submitExpiredAttempt(previousAttempt.id)"), "Expired in-progress attempts are finalized from saved answers before question loading");
assert.ok(html.includes('if(x.emergency_locked&&previousAttempt?.status!=="in_progress")'), "Emergency lock blocks new attempts but does not block resuming an existing attempt");
assert.ok(html.includes('await start(examRow,a.category_results?.selected_category_ids||[])'), "Participant archive resumes an attempt even after the exam is archived");
assert.ok(html.includes("latestExam.data?.time_extension_minutes") && html.includes("deadlineAt=started+minutes*60000"), "Live time extensions are synchronized during an active attempt");
assert.ok(/id="signupPassword" type="password" minlength="8"/.test(html) && /id="signupPasswordConfirm" type="password" minlength="8"/.test(html) && html.includes("if(password.length<8)"), "Signup and confirmation password minimums match the server-side policy");
assert.ok(/replace\(\/\^Bearer\\s\+\/i/.test(deleteExamSource) && /replace\(\/\^Bearer\\s\+\/i/.test(changePasswordSource), "Protected Edge Functions strip the Bearer prefix correctly");
assert.ok(registerUserSource.includes("password.length < 8") && registerUserSource.includes('replace(/\\s+/g, " ")'), "Registration validates 8-character passwords and normalizes whitespace server-side");
assert.ok(hardeningMigration.includes("private.can_access_attempt_question") && hardeningMigration.includes("admin_password_reset") && hardeningMigration.includes("10000") && hardeningMigration.includes("publish_due_exams"), "Database hardening covers active-attempt RLS, audit logging, 10k answers, and automatic expiry grading");

const rpcWrapperMigration = fs.readFileSync(new URL("../supabase/migrations/20261210123334_wrap_public_definer_rpcs_and_private_policy.sql", import.meta.url), "utf8");
const privilegeMigration = fs.readFileSync(new URL("../supabase/migrations/20261210123629_revoke_non_rls_table_privileges_from_end_users.sql", import.meta.url), "utf8");
const activityLogMigration = fs.readFileSync(new URL("../supabase/migrations/20261210123928_restrict_client_activity_log_events.sql", import.meta.url), "utf8");
const attemptSelectionMigration = fs.readFileSync(new URL("../supabase/migrations/20261210124149_enforce_server_selected_question_sets_and_attempt_resume.sql", import.meta.url), "utf8");
const questionReadMigration = fs.readFileSync(new URL("../supabase/migrations/20261210124244_restrict_question_reads_to_assigned_attempt_after_start.sql", import.meta.url), "utf8");
const questionBankMigration = fs.readFileSync(new URL("../supabase/migrations/20261210124341_hide_question_bank_before_attempt_and_count_securely.sql", import.meta.url), "utf8");
const publicationValidationMigration = fs.readFileSync(new URL("../supabase/migrations/20261210124503_require_four_options_for_scheduled_exam_publication.sql", import.meta.url), "utf8");
const secureAttemptTriggerMigration = fs.readFileSync(new URL("../supabase/migrations/20261210124821_secure_attempt_trigger_server_question_selection.sql", import.meta.url), "utf8");
assert.ok(rpcWrapperMigration.includes("SECURITY INVOKER") && rpcWrapperMigration.includes("private.get_exam_answer_keys_for_attempt") && rpcWrapperMigration.includes("private.heartbeat_exam_attempt"), "Exposed RPCs use invoker-safe wrappers around private implementations");
assert.ok(privilegeMigration.includes("REVOKE TRUNCATE, REFERENCES, TRIGGER") && privilegeMigration.includes("ALTER DEFAULT PRIVILEGES"), "End-user roles cannot truncate tables or create triggers/references, including on future tables");
assert.ok(activityLogMigration.includes("event_type IN ('login','logout')") && activityLogMigration.includes("private.is_admin()"), "Participants cannot spoof server-generated exam activity events");
assert.ok(attemptSelectionMigration.includes("new.question_ids:=v_question_ids") && attemptSelectionMigration.includes("selected_category_ids") && attemptSelectionMigration.includes("question_limit") && html.includes("qs=savedQuestionIds.map(id=>byId.get(id)).filter(Boolean)") && html.includes("qs=selectedIds.map(id=>byId.get(id)).filter(Boolean)"), "The server enforces category and question limits; the client renders only the authoritative question set");
assert.ok(questionReadMigration.includes("NOT EXISTS") && questionReadMigration.includes("private.can_access_attempt_question"), "Question and option data are hidden after attempt start except for the participant's assigned set");
assert.ok(questionBankMigration.includes("get_exam_question_count") && questionBankMigration.includes("private.can_access_attempt_question") && html.includes('db.rpc("get_exam_question_count"'), "Question content is not exposed before starting; only a validated count is returned");
assert.ok(publicationValidationMigration.includes("public.options") && html.includes("q.options.length!==4"), "Manual and scheduled publication reject questions without exactly four options");
assert.ok(secureAttemptTriggerMigration.includes("SECURITY DEFINER") && secureAttemptTriggerMigration.includes("SET row_security TO 'off'") && secureAttemptTriggerMigration.includes("v_owner IS DISTINCT FROM auth.uid()"), "Question selection runs with database visibility while answer writes still verify attempt ownership");

console.log("PASS: release hardening regressions");

console.log("All static checks passed. Browser-level authentication and click-through tests require a live browser/session and are not covered by this script.");
