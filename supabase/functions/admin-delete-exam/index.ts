import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";
const cors={"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type","Access-Control-Allow-Methods":"POST, OPTIONS","Content-Type":"application/json"};
const json=(body:unknown,status=200)=>new Response(JSON.stringify(body),{status,headers:cors});
Deno.serve(async(req:Request)=>{
 if(req.method==="OPTIONS")return new Response("ok",{headers:cors});
 if(req.method!=="POST")return json({error:"Method not allowed"},405);
 try{
  const url=Deno.env.get("SUPABASE_URL"),anon=Deno.env.get("SUPABASE_ANON_KEY"),service=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")||Deno.env.get("SUPABASE_SECRET_KEY");
  if(!url||!anon||!service)return json({error:"Server configuration is missing"},500);
  const token=(req.headers.get("Authorization")||"").replace(/^Bearer\\s+/i,"");
  if(!token)return json({error:"Authentication required"},401);
  const auth=createClient(url,anon,{auth:{persistSession:false,autoRefreshToken:false},global:{headers:{Authorization:"Bearer "+token}}});
  const {data:authData,error:authError}=await auth.auth.getUser(token);
  if(authError||!authData.user)return json({error:"Invalid session"},401);
  const body=await req.json().catch(()=>({})),examId=typeof body?.exam_id==="string"?body.exam_id:"";
  if(!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(examId))return json({error:"شناسه آزمون معتبر نیست."},400);
  const admin=createClient(url,service,{auth:{persistSession:false,autoRefreshToken:false}});
  const {data:caller,error:callerError}=await admin.from("profiles").select("role").eq("id",authData.user.id).maybeSingle();
  if(callerError||caller?.role!=="admin")return json({error:"فقط مدیر سامانه اجازه حذف آزمون را دارد."},403);
  const {data,error}=await admin.rpc("admin_delete_exam",{p_exam_id:examId});
  if(error){const status=error.code==="P0002"?404:400;console.error("admin-delete-exam failed",error.code,error.message);return json({error:error.message||"حذف آزمون ناموفق بود."},status)}
  return json({success:true,details:data});
 }catch(error){console.error("admin-delete-exam unexpected error",error);return json({error:"خطای غیرمنتظره در حذف آزمون."},500)}
});
