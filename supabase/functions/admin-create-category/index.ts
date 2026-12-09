import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";
const cors={"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type","Access-Control-Allow-Methods":"POST, OPTIONS","Content-Type":"application/json"};
Deno.serve(async(req:Request)=>{
 if(req.method==="OPTIONS")return new Response("ok",{headers:cors});
 if(req.method!=="POST")return new Response(JSON.stringify({error:"Method not allowed"}),{status:405,headers:cors});
 try{
  const url=Deno.env.get("SUPABASE_URL")!,anon=Deno.env.get("SUPABASE_ANON_KEY")!,service=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const token=(req.headers.get("Authorization")||"").replace(/^Bearer\s+/i,"");
  if(!token)return new Response(JSON.stringify({error:"Authentication required"}),{status:401,headers:cors});
  const auth=createClient(url,anon,{auth:{persistSession:false},global:{headers:{Authorization:"Bearer "+token}}});
  const {data:authData,error:authError}=await auth.auth.getUser(token);
  if(authError||!authData.user)return new Response(JSON.stringify({error:"Invalid session"}),{status:401,headers:cors});
  const body=await req.json().catch(()=>({}));
  const name=typeof body?.name==="string"?body.name.trim():"";
  if(!name||name.length>80)return new Response(JSON.stringify({error:"Category name must be 1-80 characters"}),{status:400,headers:cors});
  const admin=createClient(url,service,{auth:{persistSession:false}});
  const {data:caller,error:callerError}=await admin.from("profiles").select("role,username").eq("id",authData.user.id).maybeSingle();
  if(callerError||caller?.role!=="admin")return new Response(JSON.stringify({error:"Admin permission required"}),{status:403,headers:cors});
  const {data:category,error}=await admin.from("exam_categories").insert({name}).select("id,name").single();
  if(error){if(error.code==="23505")return new Response(JSON.stringify({error:"این دسته‌بندی قبلاً ثبت شده است."}),{status:409,headers:cors});return new Response(JSON.stringify({error:"Category insert failed"}),{status:500,headers:cors})}
  return new Response(JSON.stringify({category}),{status:201,headers:cors});
 }catch{return new Response(JSON.stringify({error:"Unexpected server error"}),{status:500,headers:cors})}
});