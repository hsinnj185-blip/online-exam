import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { spawn, spawnSync } from "node:child_process";
import { setTimeout as delay } from "node:timers/promises";

const required = [
  "TEST_DATABASE_URL",
  "TEST_PROJECT_REF",
  "PRODUCTION_PROJECT_REF",
  "TEST_ADMIN_USER_ID",
  "TEST_PARTICIPANT_USER_ID",
];
for (const name of required) {
  if (!process.env[name]) throw new Error(`Missing environment variable: ${name}`);
}
if (process.env.TEST_PROJECT_REF === process.env.PRODUCTION_PROJECT_REF) {
  throw new Error("Refusing to run: TEST_PROJECT_REF must not equal PRODUCTION_PROJECT_REF");
}
const connectionUrl = new URL(process.env.TEST_DATABASE_URL);
const connectionIdentity = `${connectionUrl.hostname}/${decodeURIComponent(connectionUrl.username)}`;
if (connectionIdentity.includes(process.env.PRODUCTION_PROJECT_REF)) {
  throw new Error("Refusing to run: TEST_DATABASE_URL appears to target the Production project");
}
if (!connectionIdentity.includes(process.env.TEST_PROJECT_REF)) {
  throw new Error("Cannot verify that TEST_DATABASE_URL belongs to TEST_PROJECT_REF; use the staging direct or pooler connection string");
}
if (!/^[0-9a-f-]{36}$/i.test(process.env.TEST_ADMIN_USER_ID)
    || !/^[0-9a-f-]{36}$/i.test(process.env.TEST_PARTICIPANT_USER_ID)) {
  throw new Error("TEST_ADMIN_USER_ID and TEST_PARTICIPANT_USER_ID must be UUIDs");
}
if (process.env.TEST_ADMIN_USER_ID === process.env.TEST_PARTICIPANT_USER_ID) {
  throw new Error("The admin and participant test profiles must be different");
}

const db = process.env.TEST_DATABASE_URL;
const adminId = process.env.TEST_ADMIN_USER_ID;
const participantId = process.env.TEST_PARTICIPANT_USER_ID;
const fixtures = [];

function psqlArgs(sql) {
  return ["-X", "--no-psqlrc", "-v", "ON_ERROR_STOP=1", "-d", db, "-A", "-t", "-c", sql];
}

function runSql(sql, appName = "phase2-question-delete-test") {
  const result = spawnSync("psql", psqlArgs(sql), {
    encoding: "utf8",
    env: { ...process.env, PGAPPNAME: appName },
  });
  if (result.error) throw result.error;
  if (result.status !== 0) {
    throw new Error(`psql failed (${result.status}): ${result.stderr || result.stdout}`);
  }
  return result.stdout.trim();
}

function startSql(sql, appName) {
  const child = spawn("psql", psqlArgs(sql), {
    env: { ...process.env, PGAPPNAME: appName },
    stdio: ["ignore", "pipe", "pipe"],
  });
  let stdout = "";
  let stderr = "";
  child.stdout.setEncoding("utf8").on("data", chunk => { stdout += chunk; });
  child.stderr.setEncoding("utf8").on("data", chunk => { stderr += chunk; });
  const done = new Promise(resolve => child.on("close", code => resolve({ code, stdout, stderr })));
  return { child, done };
}

async function waitForActivity(appName, predicate, timeoutMs = 5000) {
  const until = Date.now() + timeoutMs;
  while (Date.now() < until) {
    const value = runSql(
      `SELECT count(*) FROM pg_stat_activity WHERE application_name = '${appName}' AND ${predicate};`,
      "phase2-test-observer",
    );
    if (Number(value) > 0) return true;
    await delay(100);
  }
  return false;
}

function makeFixture() {
  const ids = {
    exam: randomUUID(),
    category: randomUUID(),
    question: randomUUID(),
  };
  fixtures.push(ids);
  return ids;
}

function createExamAndQuestion(ids) {
  runSql(`
BEGIN;
INSERT INTO public.exam_categories(id,name)
VALUES ('${ids.category}', 'phase2-safe-delete-${ids.category}');
INSERT INTO public.exams(id,title,published,duration_minutes)
VALUES ('${ids.exam}', 'Phase 2 safe-delete test ${ids.exam}', true, 30);
INSERT INTO public.exam_category_settings(exam_id,category_id,duration_minutes)
VALUES ('${ids.exam}', '${ids.category}', 30);
INSERT INTO public.questions(id,exam_id,category_id,prompt,points,sort_order)
VALUES ('${ids.question}', '${ids.exam}', '${ids.category}', 'Temporary integration-test question', 1, 0);
INSERT INTO public.options(question_id,option_text,sort_order)
VALUES
 ('${ids.question}','Option 1',1),
 ('${ids.question}','Option 2',2),
 ('${ids.question}','Option 3',3),
 ('${ids.question}','Option 4',4);
COMMIT;
`);
}

function createAttempt(ids) {
  runSql(`
BEGIN;
SELECT set_config('request.jwt.claim.sub','${participantId}',true);
SELECT set_config('request.jwt.claim.role','authenticated',true);
INSERT INTO public.exam_attempts(exam_id,user_id,category_id,category_results)
VALUES (
 '${ids.exam}',
 '${participantId}',
 '${ids.category}',
 jsonb_build_object('selected_category_ids',jsonb_build_array('${ids.category}'))
);
COMMIT;
`);
}

function asAdmin(sql) {
  return `
BEGIN;
SELECT set_config('request.jwt.claim.sub','${adminId}',true);
SELECT set_config('request.jwt.claim.role','authenticated',true);
${sql}
COMMIT;
`;
}

function expectBlockedDelete(ids) {
  runSql(asAdmin(`
DO $test$
BEGIN
  PERFORM public.delete_question_safe('${ids.question}');
  RAISE EXCEPTION 'expected_question_delete_to_be_blocked';
EXCEPTION WHEN SQLSTATE 'P0001' THEN
  IF SQLERRM <> 'question_delete_blocked_exam_has_attempts' THEN RAISE; END IF;
END;
$test$;
DO $test$
BEGIN
  DELETE FROM public.questions WHERE id = '${ids.question}';
  RAISE EXCEPTION 'expected_direct_question_delete_to_be_blocked';
EXCEPTION WHEN SQLSTATE 'P0001' THEN
  IF SQLERRM <> 'question_delete_blocked_exam_has_attempts' THEN RAISE; END IF;
END;
$test$;
`));
  assert.equal(runSql(`SELECT count(*) FROM public.questions WHERE id='${ids.question}';`), "1");
}

function cleanup() {
  for (const ids of fixtures) {
    // IDs were generated by this test process; cleanup is restricted to these fixtures.
    runSql(`
BEGIN;
DELETE FROM public.exams WHERE id = '${ids.exam}';
DELETE FROM public.exam_categories WHERE id = '${ids.category}';
COMMIT;
`);
  }
}

async function runConcurrencyCase(ids) {
  const deleteApp = "phase2-concurrent-delete";
  const insertApp = "phase2-concurrent-attempt";
  const deleteSql = asAdmin(`
SELECT id FROM public.exams WHERE id='${ids.exam}' FOR UPDATE;
SELECT pg_sleep(4);
SELECT public.delete_question_safe('${ids.question}');
`);
  const attemptSql = `
BEGIN;
SELECT set_config('request.jwt.claim.sub','${participantId}',true);
SELECT set_config('request.jwt.claim.role','authenticated',true);
INSERT INTO public.exam_attempts(exam_id,user_id,category_id,category_results)
VALUES (
 '${ids.exam}',
 '${participantId}',
 '${ids.category}',
 jsonb_build_object('selected_category_ids',jsonb_build_array('${ids.category}'))
);
COMMIT;
`;

  const deleting = startSql(deleteSql, deleteApp);
  const lockHeld = await waitForActivity(deleteApp, "state='active' AND query ILIKE '%pg_sleep%'", 5000);
  assert.ok(lockHeld, "Delete transaction did not acquire the exam lock in time");

  const inserting = startSql(attemptSql, insertApp);
  const insertWaitedOnLock = await waitForActivity(insertApp, "wait_event_type='Lock'", 3000);

  const [deleteResult, insertResult] = await Promise.all([deleting.done, inserting.done]);
  assert.equal(deleteResult.code, 0, `delete transaction failed: ${deleteResult.stderr}`);
  assert.ok(insertWaitedOnLock, "Attempt insert did not wait on the parent exam lock");
  assert.notEqual(insertResult.code, 0, "Concurrent attempt unexpectedly succeeded after question deletion");
  assert.equal(runSql(`SELECT count(*) FROM public.exam_attempts WHERE exam_id='${ids.exam}';`), "0");
  assert.equal(runSql(`SELECT count(*) FROM public.questions WHERE id='${ids.question}';`), "0");
}

async function main() {
  const roles = runSql(`
SELECT
  (SELECT role FROM public.profiles WHERE id='${adminId}'),
  (SELECT role FROM public.profiles WHERE id='${participantId}');
`).split("|");
  assert.deepEqual(roles, ["admin", "participant"], "Test profile IDs must resolve to admin and participant roles");

  const noHistory = makeFixture();
  createExamAndQuestion(noHistory);
  const deleted = runSql(asAdmin(`SELECT public.delete_question_safe('${noHistory.question}');`));
  assert.match(deleted, /"deleted": true/);
  assert.equal(runSql(`SELECT count(*) FROM public.questions WHERE id='${noHistory.question}';`), "0");
  console.log("PASS safe deletion without any attempt history");

  const withHistory = makeFixture();
  createExamAndQuestion(withHistory);
  createAttempt(withHistory);
  expectBlockedDelete(withHistory);
  console.log("PASS RPC and direct DELETE both reject a question when the exam has attempt history");

  const concurrent = makeFixture();
  createExamAndQuestion(concurrent);
  await runConcurrencyCase(concurrent);
  console.log("PASS concurrent attempt insertion is serialized; no dangling question_ids are stored");
}

try {
  await main();
} catch (error) {
  console.error("FAIL", error instanceof Error ? error.message : String(error));
  process.exitCode = 1;
} finally {
  try {
    cleanup();
    console.log("PASS cleanup of only test-created exam/category fixtures");
  } catch (error) {
    console.error("CRITICAL cleanup failure", error instanceof Error ? error.message : String(error));
    process.exitCode = 1;
  }
}
