import "jsr:@supabase/functions-js/edge-runtime.d.ts";

const json=(body:unknown,status=200)=>new Response(JSON.stringify(body),{status,headers:{"Content-Type":"application/json"}});
const clean=(value:unknown)=>typeof value==="string"?value.trim():"";

async function rpc(url:string,key:string,name:string,body:Record<string,unknown>){
 const response=await fetch(`${url}/rest/v1/rpc/${name}`,{method:"POST",headers:{Authorization:`Bearer ${key}`,apikey:key,"Content-Type":"application/json"},body:JSON.stringify(body)});
 const payload=await response.json().catch(()=>({}));
 if(!response.ok)throw new Error(payload.message??payload.error??`Falha em ${name}.`);
 return payload;
}

async function fetchChanges(base:string,key:string,since:string){
 const url=new URL("/v1/faturamento/alteracoes",base);url.searchParams.set("desde",since);
 let response:Response|null=null;
 for(let attempt=0;attempt<2;attempt++){
  response=await fetch(url,{headers:{Authorization:`Bearer ${key}`,Accept:"application/json"},signal:AbortSignal.timeout(20000)}).catch(()=>null);
  if(response&&![503,504].includes(response.status))break;
  if(attempt===0)await new Promise(resolve=>setTimeout(resolve,800));
 }
 if(!response)throw new Error("Microdata indisponível ou sem resposta.");
 const payload=await response.json().catch(()=>({}));
 if(!response.ok)throw new Error(payload.mensagem??payload.message??payload.erro??`Microdata respondeu HTTP ${response.status}.`);
 if(!Array.isArray(payload.faturadas)||!Array.isArray(payload.canceladas)||!clean(payload.proximo_desde))throw new Error("Contrato incremental de faturamento inválido.");
 return payload;
}

Deno.serve(async(req:Request)=>{
 if(req.method!=="POST")return json({code:"method_not_allowed",message:"Método não permitido."},405);
 const supabaseUrl=Deno.env.get("SUPABASE_URL")??"",serviceKey=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")??"",base=Deno.env.get("MICRODATA_OP_API_BASE_URL")??"",apiKey=Deno.env.get("MICRODATA_OP_API_KEY")??"";
 if(!supabaseUrl||!serviceKey||!base||!apiKey)return json({code:"integration_not_configured",message:"Integração de faturamento não configurada."},503);
 const cronSecret=req.headers.get("x-cron-secret")??"";
 const valid=await rpc(supabaseUrl,serviceKey,"validar_segredo_sync_faturamento",{p_secret:cronSecret}).catch(()=>false);
 if(valid!==true)return json({code:"forbidden",message:"Chamada não autorizada."},403);
 const lease=await rpc(supabaseUrl,serviceKey,"iniciar_sync_faturamento",{});
 if(!lease?.token)return json({status:"busy",message:"Outra sincronização está em andamento."},202);
 try{
  const payload=await fetchChanges(base,apiKey,lease.desde);
  const result=await rpc(supabaseUrl,serviceKey,"processar_sync_faturamento",{p_token:lease.token,p_payload:payload});
  console.log("Sincronização de faturamento concluída",{faturadas:result?.faturadas??0,canceladas:result?.canceladas??0,nao_vinculadas:result?.nao_vinculadas??0});
  return json({status:"ok",...result});
 }catch(error){
  const message=error instanceof Error?error.message:"Falha inesperada na sincronização.";
  await rpc(supabaseUrl,serviceKey,"falhar_sync_faturamento",{p_token:lease.token,p_erro:message}).catch(()=>null);
  console.error("Sincronização de faturamento falhou",{message});
  return json({code:"sync_failed",message},502);
 }
});
