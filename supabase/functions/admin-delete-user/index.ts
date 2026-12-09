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
  const target=typeof body?.user_id==="string"?body.user_id:"";
  if(!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(target))return new Response(JSON.stringify({error:"Invalid user id"}),{status:400,headers:cors});
  if(target===authData.user.id)return new Response(JSON.stringify({error:"You cannot delete your own account from this panel"}),{status:400,headers:cors});
  const admin=createClient(url,service,{auth:{persistSession:false}});
  const {data:caller,error:callerError}=await admin.from("profiles").select("role").eq("id",authData.user.id).maybeSingle();
  if(callerError||caller?.role!=="admin")return new Response(JSON.stringify({error:"Admin permission required"}),{status:403,headers:cors});
  const {data:profile,error:profileError}=await admin.from("profiles").select("id,role,username").eq("id",target).maybeSingle();
  if(profileError)return new Response(JSON.stringify({error:"Could not verify target user"}),{status:500,headers:cors});
  if(!profile)return new Response(JSON.stringify({error:"User not found"}),{status:404,headers:cors});
  if(profile.role==="admin")return new Response(JSON.stringify({error:"Deleting administrator accounts is disabled"}),{status:403,headers:cors});
  const {error:deleteAuthError}=await admin.auth.admin.deleteUser(target,false);
  if(deleteAuthError)return new Response(JSON.stringify({error:"Could not delete login account"}),{status:500,headers:cors});
  const {error:deleteProfileError}=await admin.from("profiles").delete().eq("id",target);
  if(deleteProfileError)return new Response(JSON.stringify({error:"Login was deleted, but profile cleanup failed; contact support"}),{status:500,headers:cors});
  return new Response(JSON.stringify({success:true,username:profile.username}),{status:200,headers:cors});
 }catch{return new Response(JSON.stringify({error:"Unexpected server error"}),{status:500,headers:cors})}
});