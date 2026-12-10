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
    const serviceKey = readDefaultKey("SUPABASE_SECRET_KEYS", "SUPABASE_SERVICE_ROLE_KEY", "SUPABASE_SECRET_KEY");
    if (!url || !anonKey) return json({ error: "تنظیم ورود روی سرور کامل نیست." }, 500);
    const body = await req.json();
    const username = String(body?.username ?? "").trim().toLowerCase();
    const password = String(body?.password ?? "");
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
