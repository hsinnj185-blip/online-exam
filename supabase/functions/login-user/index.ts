import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";
const cors = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type", "Access-Control-Allow-Methods": "POST, OPTIONS", "Content-Type": "application/json" };
function json(body: unknown, status = 200) { return new Response(JSON.stringify(body), { status, headers: cors }); }
function readDefaultKey(jsonName: string, ...legacyNames: string[]) {
  const raw = Deno.env.get(jsonName);
  if (raw) {
    try {
      const keys = JSON.parse(raw);
      if (typeof keys?.default === "string" && keys.default) return keys.default;
    } catch (error) {
      console.warn("Unable to parse Supabase key set", jsonName, error);
    }
  }
  for (const name of legacyNames) {
    const value = Deno.env.get(name);
    if (value) return value;
  }
  return null;
}

function usernameEmail(value: string) { const hex = Array.from(value).map(ch => ch.charCodeAt(0).toString(16).padStart(2, "0")).join(""); return "u" + hex + "@accounts.online-exam.invalid"; }
Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);
  try {
    const url = Deno.env.get("SUPABASE_URL");
    const anonKey = readDefaultKey("SUPABASE_PUBLISHABLE_KEYS", "SUPABASE_ANON_KEY", "SUPABASE_PUBLISHABLE_KEY");
    const secret = Deno.env.get("TURNSTILE_SECRET_KEY");
    const serviceKey = readDefaultKey("SUPABASE_SECRET_KEYS", "SUPABASE_SERVICE_ROLE_KEY", "SUPABASE_SECRET_KEY");
    if (!url || !anonKey || !secret) return json({ error: "تنظیم امنیتی ورود روی سرور کامل نیست." }, 500);
    const body = await req.json();
    const username = String(body?.username ?? "").trim().toLowerCase();
    const password = String(body?.password ?? "");
    const token = String(body?.captcha_token ?? "");
    if (!/^[a-z0-9._-]{3,24}$/.test(username) || password.length < 1 || password.length > 72) return json({ error: "نام کاربری یا رمز عبور معتبر نیست." }, 400);
    if (!token || token.length > 2048) return json({ error: "لطفاً تأیید امنیتی را کامل کن." }, 400);
    let verification: any;
    try {
      const response = await fetch("https://challenges.cloudflare.com/turnstile/v0/siteverify", {
        method: "POST", headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ secret, response: token, remoteip: req.headers.get("CF-Connecting-IP") || undefined }),
        signal: AbortSignal.timeout(10000),
      });
      if (!response.ok) return json({ error: "سرویس تأیید امنیتی موقتاً در دسترس نیست." }, 503);
      verification = await response.json();
    } catch (error) {
      console.error("login-user Turnstile verification unavailable", error);
      return json({ error: "ارتباط با سرویس تأیید امنیتی برقرار نشد. دوباره تلاش کن." }, 503);
    }
    if (!verification?.success || verification.action !== "login" || verification.hostname !== "hsinnj185-blip.github.io") return json({ error: "تأیید امنیتی ناموفق بود یا دامنه معتبر نیست." }, 403);
    const auth = createClient(url, anonKey, { auth: { persistSession: false, autoRefreshToken: false } });
    const { data, error } = await auth.auth.signInWithPassword({ email: usernameEmail(username), password });
    if (error || !data.session || !data.user) {
      let code = error?.code === "email_provider_disabled" ? "email_provider_disabled" : "invalid_credentials";
      if (code !== "email_provider_disabled" && serviceKey) {
        try {
          const admin = createClient(url, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });
          const { data: profile, error: profileError } = await admin.from("profiles").select("id").eq("username", username).maybeSingle();
          if (!profileError && !profile?.id) code = "username_not_found";
        } catch (lookupError) {
          console.warn("login-user username diagnostic unavailable", lookupError);
        }
      }
      return json({ error: "نام کاربری یا رمز عبور صحیح نیست.", code }, 200);
    }
    return json({ ok: true, session: data.session });
  } catch (error) {
    console.error("login-user unexpected error", error);
    return json({ error: "خطای غیرمنتظره در ورود. دوباره تلاش کن." }, 500);
  }
});
