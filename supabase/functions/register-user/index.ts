import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Content-Type": "application/json",
};

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), { status, headers: cors });
}
function normalizeDigits(value: string) {
  return value
    .replace(/[۰-۹]/g, d => String("۰۱۲۳۴۵۶۷۸۹".indexOf(d)))
    .replace(/[٠-٩]/g, d => String("٠١٢٣٤٥٦٧٨٩".indexOf(d)))
    .replace(/\D/g, "");
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  try {
    const url = Deno.env.get("SUPABASE_URL");
    const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || Deno.env.get("SUPABASE_SECRET_KEY");
    if (!url || !serviceKey) return json({ error: "Server auth configuration is missing" }, 500);

    const body = await req.json();
    const username = String(body?.username ?? "").trim().toLowerCase();
    const fullName = String(body?.full_name ?? "").trim().replace(/\\s+/g, " ");
    const password = String(body?.password ?? "");
    const phone = normalizeDigits(String(body?.phone ?? ""));

    if (!/^[a-z0-9._-]{3,24}$/.test(username)) return json({ error: "نام کاربری باید ۳ تا ۲۴ حرف یا عدد و نشانه مجاز باشد." }, 400);
    if (body?.action === "check_username") {
      const adminCheck = createClient(url, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });
      const { data: account, error } = await adminCheck.from("profiles").select("id").eq("username", username).maybeSingle();
      if (error) {
        console.error("register-user sign-in username diagnostic failed", error.code, error.message);
        return json({ error: "بررسی نام کاربری موقتاً در دسترس نیست." }, 500);
      }
      return json({ exists: Boolean(account?.id) });
    }
    const captchaToken = String(body?.captcha_token ?? "");
    const turnstileSecret = Deno.env.get("TURNSTILE_SECRET_KEY");
    if (!turnstileSecret) return json({ error: "تنظیم امنیتی کپچا روی سرور انجام نشده است." }, 500);
    if (!captchaToken || captchaToken.length > 2048) return json({ error: "تأیید امنیتی نامعتبر است. دوباره تلاش کن." }, 400);
    let captchaResult: any;
    try {
      const verifyResponse = await fetch("https://challenges.cloudflare.com/turnstile/v0/siteverify", {
        method: "POST", headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ secret: turnstileSecret, response: captchaToken, remoteip: req.headers.get("CF-Connecting-IP") || undefined }),
        signal: AbortSignal.timeout(10000),
      });
      if (!verifyResponse.ok) return json({ error: "سرویس تأیید امنیتی موقتاً در دسترس نیست." }, 503);
      captchaResult = await verifyResponse.json();
    } catch (error) {
      console.error("register-user Turnstile verification unavailable", error);
      return json({ error: "ارتباط با سرویس تأیید امنیتی برقرار نشد. دوباره تلاش کن." }, 503);
    }
    if (!captchaResult?.success || captchaResult.action !== "signup" || captchaResult.hostname !== "hsinnj185-blip.github.io") {
      return json({ error: "تأیید امنیتی ناموفق بود یا دامنه معتبر نیست. دوباره تلاش کن." }, 403);
    }
    if (fullName.length < 2 || fullName.length > 100) return json({ error: "نام و نام خانوادگی را کامل وارد کن." }, 400);
    if (password.length < 6 || password.length > 72) return json({ error: "رمز عبور باید حداقل ۶ کاراکتر باشد." }, 400);
    if (!/^09\d{9}$/.test(phone)) return json({ error: "شماره همراه باید دقیقاً ۱۱ رقم باشد و با ۰۹ شروع شود." }, 400);

    const admin = createClient(url, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });
    const { data: available, error: existingError } = await admin.rpc("check_username_available", { candidate_username: username });
    if (existingError) {
      console.error("register-user username check failed", existingError.code, existingError.message);
      return json({ error: "بررسی نام کاربری ناموفق بود. لطفاً بعداً دوباره تلاش کن." }, 500);
    }
    if (available !== true) return json({ error: "این نام کاربری قبلاً ثبت شده است." }, 409);

    const hex = Array.from(username).map(ch => ch.charCodeAt(0).toString(16).padStart(2, "0")).join("");
    const email = "u" + hex + "@accounts.online-exam.invalid";
    const { data: created, error: createError } = await admin.auth.admin.createUser({
      email,
      password,
      email_confirm: true,
      user_metadata: { username, full_name: fullName },
    });
    if (createError || !created.user) {
      console.error("register-user createUser failed", createError?.code, createError?.message);
      const msg = createError?.message || "";
      if (/already|exists|registered/i.test(msg)) return json({ error: "این نام کاربری قبلاً ثبت شده است." }, 409);
      return json({ error: "ساخت حساب ناموفق بود. تنظیمات سرور را بررسی کن." }, 500);
    }

    const { error: profileError } = await admin.from("profiles").upsert({
      id: created.user.id,
      username,
      full_name: fullName,
      phone,
      role: "participant",
    }, { onConflict: "id" });

    if (profileError) {
      console.error("register-user profile upsert failed", profileError.code, profileError.message);
      await admin.auth.admin.deleteUser(created.user.id);
      return json({ error: "ذخیره پروفایل ناموفق بود؛ حساب ناقص حذف شد. دوباره تلاش کن." }, 500);
    }
    const anonKey = Deno.env.get("SUPABASE_ANON_KEY") || Deno.env.get("SUPABASE_PUBLISHABLE_KEY");
    if (!anonKey) return json({ error: "تنظیم ورود خودکار روی سرور کامل نیست." }, 500);
    const authClient = createClient(url, anonKey, { auth: { persistSession: false, autoRefreshToken: false } });
    const { data: signedIn, error: signInError } = await authClient.auth.signInWithPassword({ email, password });
    if (signInError || !signedIn.session) {
      console.error("register-user post-create sign-in failed", signInError?.code, signInError?.message);
      return json({ error: "حساب ساخته شد، اما ورود خودکار برقرار نشد. از بخش ورود وارد شو." }, 200);
    }
    return json({ ok: true, session: signedIn.session });
  } catch {
    return json({ error: "خطای غیرمنتظره در ثبت‌نام. دوباره تلاش کن." }, 500);
  }
});
