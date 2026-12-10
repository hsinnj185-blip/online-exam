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
  if(authError||!authData.user?.email)return json({error:"نشست معتبر نیست؛ دوباره وارد شو."},401);
  const body=await req.json().catch(()=>({}));
  const currentPassword=typeof body?.current_password==="string"?body.current_password:"";
  const newPassword=typeof body?.new_password==="string"?body.new_password:"";
  if(!currentPassword)return json({error:"رمز فعلی را وارد کن."},400);
  if(newPassword.length<8||newPassword.length>72)return json({error:"رمز جدید باید بین ۸ تا ۷۲ کاراکتر باشد."},400);
  if(currentPassword===newPassword)return json({error:"رمز جدید باید با رمز فعلی متفاوت باشد."},400);
  const verifier=createClient(url,anon,{auth:{persistSession:false,autoRefreshToken:false,detectSessionInUrl:false}});
  const verified=await verifier.auth.signInWithPassword({email:authData.user.email,password:currentPassword});
  if(verified.error||verified.data.user?.id!==authData.user.id){await verifier.auth.signOut();return json({error:"رمز عبور فعلی اشتباه است."},400)}
  await verifier.auth.signOut();
  const admin=createClient(url,service,{auth:{persistSession:false,autoRefreshToken:false}});
  const {error:updateError}=await admin.auth.admin.updateUserById(authData.user.id,{password:newPassword});
  if(updateError){console.error("change-password failed",updateError.code,updateError.message);return json({error:"تغییر رمز در سامانه ورود ناموفق بود. دوباره تلاش کن."},500)}
  return json({success:true});
 }catch(error){console.error("change-password unexpected error",error);return json({error:"خطای غیرمنتظره در تغییر رمز عبور."},500)}
});
