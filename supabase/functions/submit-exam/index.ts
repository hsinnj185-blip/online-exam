import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Content-Type": "application/json",
};

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return new Response(JSON.stringify({ error: "Method not allowed" }), { status: 405, headers: cors });

  try {
    const url = Deno.env.get("SUPABASE_URL")!;
    const anon = Deno.env.get("SUPABASE_ANON_KEY")!;
    const service = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
    const token = (req.headers.get("Authorization") || "").replace(/^Bearer\s+/i, "");
    if (!token) return new Response(JSON.stringify({ error: "Authentication required" }), { status: 401, headers: cors });

    const authClient = createClient(url, anon, {
      auth: { persistSession: false },
      global: { headers: { Authorization: \`Bearer \${token}\` } },
    });
    const { data: userData, error: authError } = await authClient.auth.getUser(token);
    if (authError || !userData.user) return new Response(JSON.stringify({ error: "Invalid session" }), { status: 401, headers: cors });

    const body = await req.json();
    if (typeof body?.attempt_id !== "string" || !Array.isArray(body?.answers)) {
      return new Response(JSON.stringify({ error: "Invalid payload" }), { status: 400, headers: cors });
    }
    const admin = createClient(url, service, { auth: { persistSession: false } });
    const { data, error } = await admin.rpc("grade_exam_attempt", {
      p_attempt_id: body.attempt_id,
      p_user_id: userData.user.id,
      p_answers: body.answers,
    });

    if (error) {
      const msg = error.message || "Could not submit exam";
      const status = /not found/i.test(msg) ? 404
        : /already submitted/i.test(msg) ? 409
        : /not available/i.test(msg) ? 403
        : /time limit|no questions|invalid/i.test(msg) ? 400
        : /not writable|already submitted/i.test(msg) ? 409
        : 500;
      return new Response(JSON.stringify({ error: msg }), { status, headers: cors });
    }
    return new Response(JSON.stringify(data), { status: 200, headers: cors });
  } catch (err) {
    console.error("submit-exam failed", err instanceof Error ? err.message : String(err));
    return new Response(JSON.stringify({ error: "Unexpected server error" }), { status: 500, headers: cors });
  }
});