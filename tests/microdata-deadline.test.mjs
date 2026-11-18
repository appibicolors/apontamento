import assert from "node:assert/strict";import test from "node:test";import {readFile} from "node:fs/promises";
import {addCalendarDays} from "../app/deadline.ts";

test("15 dias corridos a partir de 18/11/2026 vencem em 03/12/2026",()=>{
 assert.equal(addCalendarDays("2026-11-18",15),"2026-12-03");
});

test("migração é restrita, idempotente e preserva PDF e prazos existentes",async()=>{
 const sql=await readFile(new URL("../supabase/020_prazo_padrao_microdata.sql",import.meta.url),"utf8");
 assert.match(sql,/dados_extraidos->>'origem'='microdata_api'/);
 assert.match(sql,/prazo_dias is null/);
 assert.match(sql,/prazo_estimado is null/);
 assert.match(sql,/data_op is not null/);
 assert.match(sql,/when p_origem='microdata_api' then coalesce\(nullif\(p_op->>'prazo_dias',''\)::integer,15\)/);
 assert.doesNotMatch(sql,/dados_extraidos->>'origem'='pdf'/);
});

test("Edge Function aplica o prazo padrão no cadastro sem prazo explícito",async()=>{
 const source=await readFile(new URL("../supabase/functions/consultar-op-microdata/index.ts",import.meta.url),"utf8");
 assert.match(source,/reviewed\.prazo_dias==null\?15:Number\(reviewed\.prazo_dias\)/);
});
