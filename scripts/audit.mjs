import fs from "node:fs";
import assert from "node:assert/strict";

const html = fs.readFileSync(new URL("../index.html", import.meta.url), "utf8");
const edge = fs.readFileSync(new URL("../supabase/functions/submit-exam/index.ts", import.meta.url), "utf8");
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
  'id="loginHumanCheck"',
  'id="signupHumanCheck"',
  'register-user',
  'id="supportForm"',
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
assert.ok(html.includes("برای حفظ نتایج") && html.includes("حذف نمی‌شود"), "Deletion is guarded when attempt history exists");
console.log("PASS: key UI/backend wiring and atomic Edge Function");

assert.ok(!/service_role|sb_secret_/i.test(html), "No service-role/secret key in public HTML");
console.log("PASS: no server secret in public page");

const dynamic = [
  'd.querySelector(".publish").onclick=',
  'd.querySelector(".delete").onclick=',
  'd.querySelector(".add").onclick=',
  'd.querySelector(".questionForm").onsubmit=',
  'b.onclick=',
];
for (const token of dynamic) assert.ok(html.includes(token), `Missing dynamic control handler: ${token}`);
console.log("PASS: dynamic admin/question button handlers");

assert.ok(html.includes('replace(/[\\s-]/g,"")'), "Phone normalization handles whitespace");
assert.ok(html.includes('|\\+989[0-9]{9})'), "Iran +98 phone format is supported");
console.log("PASS: phone validation patterns");

console.log("All static checks passed. Browser-level authentication and click-through tests require a live browser/session and are not covered by this script.");
