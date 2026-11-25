import assert from "node:assert/strict";import test from "node:test";import {readFile} from "node:fs/promises";

const migrationUrl=new URL("../supabase/021_faturamento_automatico_microdata.sql",import.meta.url);

test("faturamento usa cursor, lease e processamento idempotente",async()=>{
 const sql=await readFile(migrationUrl,"utf8");
 assert.match(sql,/faturamento_sync_estado/);assert.match(sql,/em_execucao/);assert.match(sql,/token_execucao/);
 assert.match(sql,/pg_try_advisory_xact_lock/);assert.match(sql,/evento_chave text not null unique/);
 assert.match(sql,/proximo_desde/);assert.match(sql,/on conflict/);
});

test("bloqueio produtivo cobre qualquer novo apontamento e não finaliza execução aberta",async()=>{
 const sql=await readFile(migrationUrl,"utf8");
 assert.match(sql,/before insert on public\.apontamentos/);
 assert.match(sql,/OP totalmente faturada/);
 assert.match(sql,/after update of termino_em on public\.apontamentos/);
 assert.doesNotMatch(sql,/update public\.apontamentos set termino_em/);
});

test("cancelamento sinaliza divergência sem reabrir OP automaticamente",async()=>{
 const sql=await readFile(migrationUrl,"utf8");
 assert.match(sql,/NF cancelada após encerramento automático/);
 assert.doesNotMatch(sql,/set encerrada_em=null/);
});

test("Edge Function mantém segredo fora do frontend e só avança cursor após persistência",async()=>{
 const source=await readFile(new URL("../supabase/functions/sincronizar-faturamento-microdata/index.ts",import.meta.url),"utf8");
 assert.match(source,/MICRODATA_OP_API_KEY/);assert.match(source,/x-cron-secret/);
 assert.ok(source.indexOf("fetchChanges")<source.indexOf('"processar_sync_faturamento"'));
 assert.match(source,/falhar_sync_faturamento/);assert.doesNotMatch(source,/opk_/);
});

test("admin possui monitoramento de faturamento e pesquisa por NF",async()=>{
 const [screen,client]=await Promise.all([readFile(new URL("../app/admin-screen.tsx",import.meta.url),"utf8"),readFile(new URL("../app/supabase.ts",import.meta.url),"utf8")]);
 assert.match(screen,/\['billing','Faturamento'\]/);
 assert.match(screen,/Sincronização operacional/);
 assert.match(screen,/NF de saída/);
 assert.match(client,/listar_faturamento_admin/);
});
