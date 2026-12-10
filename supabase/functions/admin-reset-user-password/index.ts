import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Content-Type": "application/json",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: cors });

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);
  try {
    const url = Deno.env.get("SUPABASE_URL");
    const anon = Deno.env.get("SUPABASE_ANON_KEY");
    const service = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || Deno.env.get("SUPABASE_SECRET_KEY");
    if (!url || !anon || !service) return json({ error: "Server auth configuration is missing" }, 500);

    const token = (req.headers.get("Authorization") || "").replace(/^Bearer\s+/i, "");
    if (!token) return json({ error: "Authentication required" }, 401);
    const auth = createClient(url, anon, {
      auth: { persistSession: false, autoRefreshToken: false },
      global: { headers: { Authorization: "Bearer " + token } },
    });
    const { data: authData, error: authError } = await auth.auth.getUser(token);
    if (authError || !authData.user) return json({ error: "Invalid session" }, 401);

    const body = await req.json().catch(() => ({}));
    const targetId = typeof body?.user_id === "string" ? body.user_id : "";
    const password = typeof body?.new_password === "string" ? body.new_password : "";
    if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(targetId))
      return json({ error: "شناسه کاربر معتبر نیست." }, 400);
    if (password.length < 8 || password.length > 72)
      return json({ error: "رمز جدید باید بین ۸ تا ۷۲ کاراکتر باشد." }, 400);
    if (targetId === authData.user.id)
      return json({ error: "برای تغییر رمز خودت از بخش حساب کاربری استفاده کن." }, 400);

    const admin = createClient(url, service, { auth: { persistSession: false, autoRefreshToken: false } });
    const { data: caller, error: callerError } = await admin.from("profiles")
      .select("id,role").eq("id", authData.user.id).maybeSingle();
    if (callerError || caller?.role !== "admin")
      return json({ error: "فقط مدیر سامانه اجازه تغییر رمز کاربران را دارد." }, 403);

    const { data: target, error: targetError } = await admin.from("profiles")
      .select("id,role,username").eq("id", targetId).maybeSingle();
    if (targetError) return json({ error: "امکان بررسی حساب کاربر وجود ندارد." }, 500);
    if (!target) return json({ error: "کاربر پیدا نشد." }, 404);
    if (target.role !== "participant") return json({ error: "رمز حساب مدیر از این بخش قابل تغییر نیست." }, 403);

    const { error: updateError } = await admin.auth.admin.updateUserById(targetId, { password });
    if (updateError) {
      console.error("admin-reset-user-password failed", updateError.code, updateError.message);
      return json({ error: "تغییر رمز در سامانه ورود ناموفق بود. دوباره تلاش کن." }, 500);
    }
    const { error: auditError } = await admin.from("exam_activity_logs").insert({
      actor_id: authData.user.id,
      event_type: "admin_password_reset",
      metadata: { target_user_id: targetId, target_username: target.username || null },
    });
    if (auditError) {
      console.error("admin-reset-user-password audit log failed", auditError.code, auditError.message);
      return json({ success: true, audit_logged: false, username: target.username || null });
    }
    return json({ success: true, audit_logged: true, username: target.username || null });
  } catch (error) {
    console.error("admin-reset-user-password unexpected error", error);
    return json({ error: "خطای غیرمنتظره در تغییر رمز عبور." }, 500);
  }
});
