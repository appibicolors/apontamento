import assert from "node:assert/strict";import test from "node:test";import {readFile} from "node:fs/promises";import {exclusiveReportInstants} from "../app/reports.ts";

const migration=new URL("../supabase/migrations/20261129233453_metragem_microdata_cruzamento.sql",import.meta.url);

test("janela gerencial usa fim exclusivo no fuso da fábrica",()=>{const range=exclusiveReportInstants("2026-11-01","2026-11-30");assert.match(range.start,/2026-11-01T03:00:00\.000Z/);assert.match(range.end,/2026-12-01T03:00:00\.000Z/)});

test("RPCs de metragem exigem admin e não são expostas a anon",async()=>{const sql=await readFile(migration,"utf8");assert.equal((sql.match(/perform public\.exigir_admin\(\)/g)??[]).length,2);assert.equal((sql.match(/revoke all on function public\.relatorio_/g)??[]).length,2);assert.doesNotMatch(sql,/grant execute[^;]+\bto\s+(?:anon|public)\b/i)});

test("metragem faturada conta a OP Microdata uma vez e exclui parcial",async()=>{const sql=await readFile(migration,"utf8");assert.match(sql,/f\.situacao='total'/);assert.match(sql,/o\.dados_extraidos->>'origem'='microdata_api'/);assert.match(sql,/exists\(select 1 from public\.faturamento_notas/);assert.match(sql,/case when situacao='total' then metros_op_microdata end/);assert.match(sql,/Parcial não é convertido|parcial não é convertido/i)});

test("conciliação mantém proxy local separado da metragem Microdata",async()=>{const sql=await readFile(migration,"utf8");assert.match(sql,/'metros_local_proxy'/);assert.match(sql,/'metros_op_microdata'/);assert.match(sql,/'metros_faturados_microdata'/);assert.match(sql,/p_modo not in\('fluxo','coorte'\)/)});

test("interface expõe faturamento e conciliação sem segredo ERP",async()=>{const [screen,panel,client]=await Promise.all([readFile(new URL("../app/reports-screen.tsx",import.meta.url),"utf8"),readFile(new URL("../app/metering-reports.tsx",import.meta.url),"utf8"),readFile(new URL("../app/supabase.ts",import.meta.url),"utf8")]);assert.match(screen,/Faturamento Microdata/);assert.match(screen,/Apontado × Faturado/);assert.match(panel,/Metragem integral da OP Microdata/);assert.match(client,/relatorio_faturamento_microdata_admin/);assert.match(client,/relatorio_conciliacao_microdata_admin/);assert.doesNotMatch(panel,/opk_/)});
