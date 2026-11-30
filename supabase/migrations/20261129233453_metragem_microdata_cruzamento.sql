-- Relatórios administrativos de faturamento Microdata e conciliação operacional.
-- Contrato Microdata v1 (29/11/2026): faturamento fornece peças e documentos.
-- Regra aprovada: em faturamento TOTAL, contar uma única vez a metragem da própria
-- OP consultada no Microdata; parcial permanece não quantificável em metros.

create index if not exists faturamento_notas_emitida_ativa_idx
 on public.faturamento_notas(emitida_em,ordem_producao_id)
 where cancelada_em is null;
create index if not exists faturamento_notas_cancelada_idx
 on public.faturamento_notas(cancelada_em)
 where cancelada_em is not null;
create index if not exists apontamentos_intervalo_relatorio_idx
 on public.apontamentos(inicio_em,termino_em,operacao_id);

create or replace function public.relatorio_faturamento_microdata_admin(
 p_inicio timestamptz,
 p_fim timestamptz,
 p_pesquisa text default null,
 p_situacao text default null,
 p_pagina integer default 1,
 p_tamanho integer default 25
) returns jsonb
language plpgsql stable security definer set search_path=''
as $$
declare
 v_page integer:=greatest(coalesce(p_pagina,1),1);
 v_size integer:=least(greatest(coalesce(p_tamanho,25),1),200);
 v_result jsonb;
begin
 perform public.exigir_admin();
 if p_inicio is null or p_fim is null or p_fim<=p_inicio then
  raise exception 'Período de faturamento inválido.';
 end if;

 with base as (
  select o.id,o.numero_op,o.cliente,o.codigo_artigo,o.artigo,o.metros as metros_local,
   case when o.dados_extraidos->>'origem'='microdata_api' then o.metros end as metros_op_microdata,
   f.situacao,f.faturada_em,f.pecas_faturadas,f.pecas_recebidas,f.divergencia,f.erro,f.sincronizado_em,
   count(n.id) filter(where n.cancelada_em is null and n.emitida_em>=p_inicio and n.emitida_em<p_fim) docs_validos,
   count(n.id) filter(where n.cancelada_em is not null and n.cancelada_em>=p_inicio and n.cancelada_em<p_fim) docs_cancelados,
   coalesce(jsonb_agg(jsonb_build_object('empresa_nf',n.empresa_nf,'nf_saida',n.nf_saida,'serie',n.serie,
    'emitida_em',n.emitida_em,'pecas',n.pecas,'cancelada_em',n.cancelada_em)
    order by n.emitida_em) filter(where (n.emitida_em>=p_inicio and n.emitida_em<p_fim)
      or (n.cancelada_em>=p_inicio and n.cancelada_em<p_fim)),'[]'::jsonb) documentos
  from public.faturamento_ops f
  join public.ordens_producao o on o.id=f.ordem_producao_id
  left join public.faturamento_notas n on n.ordem_producao_id=o.id
  where (exists(select 1 from public.faturamento_notas nx where nx.ordem_producao_id=o.id
          and ((nx.emitida_em>=p_inicio and nx.emitida_em<p_fim) or (nx.cancelada_em>=p_inicio and nx.cancelada_em<p_fim))))
   and (coalesce(trim(p_pesquisa),'')='' or o.numero_op ilike '%'||trim(p_pesquisa)||'%'
    or o.cliente ilike '%'||trim(p_pesquisa)||'%' or coalesce(o.codigo_artigo,'') ilike '%'||trim(p_pesquisa)||'%'
    or o.artigo ilike '%'||trim(p_pesquisa)||'%'
    or exists(select 1 from public.faturamento_notas ns where ns.ordem_producao_id=o.id
      and (ns.nf_saida ilike '%'||trim(p_pesquisa)||'%' or ns.serie ilike '%'||trim(p_pesquisa)||'%')))
   and (coalesce(nullif(p_situacao,''),'todas')='todas' or f.situacao=p_situacao
    or (p_situacao='cancelada' and exists(select 1 from public.faturamento_notas nc where nc.ordem_producao_id=o.id
      and nc.cancelada_em>=p_inicio and nc.cancelada_em<p_fim)))
  group by o.id,f.ordem_producao_id,f.situacao,f.faturada_em,f.pecas_faturadas,f.pecas_recebidas,
   f.divergencia,f.erro,f.sincronizado_em
 ), ordered as (
  select *,count(*) over() total from base
  order by faturada_em desc nulls last,numero_op
  offset (v_page-1)*v_size limit v_size
 ), month_series as (
  select date_trunc('month',n.emitida_em at time zone 'America/Sao_Paulo')::date mes,
   count(*) documentos,count(distinct n.ordem_producao_id) ops,coalesce(sum(n.pecas),0) pecas
  from public.faturamento_notas n
  where n.cancelada_em is null and n.emitida_em>=p_inicio and n.emitida_em<p_fim
  group by 1 order by 1
 )
 select jsonb_build_object(
  'contrato',jsonb_build_object('versao','1','metros_disponiveis',true,'metodo','metragem_integral_da_op_quando_faturamento_total',
   'mensagem','A rota de faturamento não traz metros. Pela regra aprovada, usa-se uma vez a metragem da OP Microdata quando o faturamento é total; parcial não é convertido em metros.'),
  'kpis',jsonb_build_object(
   'metros_faturados',(select coalesce(sum(o.metros),0) from public.faturamento_ops f
    join public.ordens_producao o on o.id=f.ordem_producao_id
    where f.situacao='total' and o.dados_extraidos->>'origem'='microdata_api'
     and exists(select 1 from public.faturamento_notas n where n.ordem_producao_id=o.id and n.cancelada_em is null and n.emitida_em>=p_inicio and n.emitida_em<p_fim)),
   'ops_faturadas',(select count(distinct ordem_producao_id) from public.faturamento_notas where cancelada_em is null and emitida_em>=p_inicio and emitida_em<p_fim),
   'documentos_validos',(select count(*) from public.faturamento_notas where cancelada_em is null and emitida_em>=p_inicio and emitida_em<p_fim),
   'pecas_faturadas',(select coalesce(sum(pecas),0) from public.faturamento_notas where cancelada_em is null and emitida_em>=p_inicio and emitida_em<p_fim),
   'ops_parciais',(select count(*) from public.faturamento_ops f where f.situacao='parcial' and exists(select 1 from public.faturamento_notas n where n.ordem_producao_id=f.ordem_producao_id and n.emitida_em>=p_inicio and n.emitida_em<p_fim)),
   'documentos_cancelados',(select count(*) from public.faturamento_notas where cancelada_em>=p_inicio and cancelada_em<p_fim),
   'eventos_sem_vinculo',(select count(*) from public.faturamento_historico h where h.ordem_producao_id is null and h.criado_em>=p_inicio and h.criado_em<p_fim)),
  'sync',(select jsonb_build_object('ultimo_sucesso_em',ultimo_sucesso_em,'ultimo_erro',ultimo_erro,'em_execucao',em_execucao,'proximo_desde',proximo_desde) from public.faturamento_sync_estado where id),
  'evolucao',coalesce((select jsonb_agg(to_jsonb(month_series) order by mes) from month_series),'[]'::jsonb),
  'total',coalesce((select max(total) from ordered),0),'pagina',v_page,'tamanho',v_size,
  'items',coalesce((select jsonb_agg(jsonb_build_object('ordem_id',id,'numero_op',numero_op,'cliente',cliente,
    'codigo_artigo',codigo_artigo,'artigo',artigo,'metros_local_proxy',metros_local,'metros_op_microdata',metros_op_microdata,
    'metros_faturados_microdata',case when situacao='total' then metros_op_microdata end,'situacao',situacao,'faturada_em',faturada_em,'pecas_faturadas',pecas_faturadas,
    'pecas_recebidas',pecas_recebidas,'documentos_validos',docs_validos,'documentos_cancelados',docs_cancelados,
    'divergencia',divergencia,'erro',erro,'sincronizado_em',sincronizado_em,'documentos',documentos)
    order by faturada_em desc nulls last,numero_op) from ordered),'[]'::jsonb),
  'atualizado_em',now()
 ) into v_result;
 return v_result;
end;$$;

create or replace function public.relatorio_conciliacao_microdata_admin(
 p_faturamento_inicio timestamptz,
 p_faturamento_fim timestamptz,
 p_apontamento_inicio timestamptz,
 p_apontamento_fim timestamptz,
 p_modo text default 'coorte',
 p_pesquisa text default null,
 p_marcador text default null,
 p_pagina integer default 1,
 p_tamanho integer default 25
) returns jsonb
language plpgsql stable security definer set search_path=''
as $$
declare
 v_page integer:=greatest(coalesce(p_pagina,1),1);
 v_size integer:=least(greatest(coalesce(p_tamanho,25),1),200);
 v_result jsonb;
begin
 perform public.exigir_admin();
 if p_modo not in('fluxo','coorte') then raise exception 'Modo de análise inválido.';end if;
 if p_faturamento_fim<=p_faturamento_inicio or p_apontamento_fim<=p_apontamento_inicio then raise exception 'Período inválido.';end if;

 with faturadas as (
  select n.ordem_producao_id,min(n.emitida_em) primeira_fatura,max(n.emitida_em) ultima_fatura,
   count(*) documentos,coalesce(sum(n.pecas),0) pecas
  from public.faturamento_notas n where n.cancelada_em is null
   and n.emitida_em>=p_faturamento_inicio and n.emitida_em<p_faturamento_fim group by n.ordem_producao_id
 ), atividade_periodo as (
  select distinct o.ordem_producao_id
  from public.apontamentos a join public.operacoes o on o.id=a.operacao_id
  where a.inicio_em<p_apontamento_fim and coalesce(a.termino_em,now())>=p_apontamento_inicio
 ), universo as (
  select ordem_producao_id from faturadas
  union
  select ordem_producao_id from atividade_periodo where p_modo='fluxo'
 ), base as (
  select op.id,op.numero_op,op.cliente,op.codigo_artigo,op.artigo,op.metros metros_local_proxy,
   case when op.dados_extraidos->>'origem'='microdata_api' then op.metros end metros_op_microdata,
   op.status::text status_local,f.situacao faturamento_situacao,fat.primeira_fatura,fat.ultima_fatura,
   coalesce(fat.documentos,0) documentos,coalesce(fat.pecas,0) pecas_faturadas,
   hist.primeiro_apontamento,hist.ultimo_apontamento,coalesce(hist.execucoes,0) execucoes,
   coalesce(hist.segundos_fechados,0) segundos_fechados,coalesce(hist.segundos_abertos,0) segundos_abertos,
   coalesce(hist.apontamento_aberto,false) apontamento_aberto,hist.operacao_recente,
   case when fat.ordem_producao_id is not null and hist.execucoes>0 then 'faturada_apontada'
        when fat.ordem_producao_id is not null then 'faturada_sem_apontamento'
        else 'apontada_sem_faturamento' end marcador,
   case when fat.ultima_fatura is not null and hist.ultimo_apontamento is not null
    then floor(extract(epoch from (fat.ultima_fatura-hist.ultimo_apontamento))/86400)::integer end dias_ultimo_apontamento_faturamento
  from universo u join public.ordens_producao op on op.id=u.ordem_producao_id
  left join faturadas fat on fat.ordem_producao_id=op.id
  left join public.faturamento_ops f on f.ordem_producao_id=op.id
  left join lateral (
   select min(a.inicio_em) primeiro_apontamento,max(coalesce(a.termino_em,a.inicio_em)) ultimo_apontamento,
    count(*) execucoes,
    coalesce(sum(case when a.termino_em is null then 0
     when p_modo='coorte' and a.grupo_id is not null and a.duracao_rateada_segundos is not null then a.duracao_rateada_segundos
     when p_modo='coorte' then extract(epoch from a.termino_em-a.inicio_em)
     when a.grupo_id is not null and a.duracao_rateada_segundos is not null then
      round(a.duracao_rateada_segundos*extract(epoch from least(a.termino_em,p_apontamento_fim)-greatest(a.inicio_em,p_apontamento_inicio))/greatest(1,extract(epoch from a.termino_em-a.inicio_em)))
     else extract(epoch from least(a.termino_em,p_apontamento_fim)-greatest(a.inicio_em,p_apontamento_inicio)) end),0)::bigint segundos_fechados,
    coalesce(sum(case when a.termino_em is null then
     extract(epoch from (case when p_modo='coorte' then now() else least(now(),p_apontamento_fim) end)-
      (case when p_modo='coorte' then a.inicio_em else greatest(a.inicio_em,p_apontamento_inicio) end)) else 0 end),0)::bigint segundos_abertos,
    bool_or(a.termino_em is null) apontamento_aberto,
    (array_agg(oo.codigo||' · '||oo.descricao order by a.inicio_em desc))[1] operacao_recente
   from public.apontamentos a join public.operacoes oo on oo.id=a.operacao_id where oo.ordem_producao_id=op.id
    and (p_modo='coorte' or (a.inicio_em<p_apontamento_fim and coalesce(a.termino_em,now())>=p_apontamento_inicio))
  ) hist on true
  where (coalesce(trim(p_pesquisa),'')='' or op.numero_op ilike '%'||trim(p_pesquisa)||'%'
   or op.cliente ilike '%'||trim(p_pesquisa)||'%' or coalesce(op.codigo_artigo,'') ilike '%'||trim(p_pesquisa)||'%'
   or op.artigo ilike '%'||trim(p_pesquisa)||'%')
 ), filtered as (
  select *,count(*) over() total from base
  where coalesce(nullif(p_marcador,''),'todos')='todos' or marcador=p_marcador
  order by ultima_fatura desc nulls last,ultimo_apontamento desc nulls last,numero_op
  offset (v_page-1)*v_size limit v_size
 )
 select jsonb_build_object(
  'modo',p_modo,
  'contrato',jsonb_build_object('metros_microdata_disponiveis',true,'metodo','metragem_integral_da_op_quando_faturamento_total',
   'mensagem','Metros faturados usam uma vez a metragem da OP Microdata somente em faturamento total. A metragem de OPs apontadas continua sendo proxy, não produção física.'),
  'kpis',jsonb_build_object(
   'ops_com_atividade',(select count(*) from base where execucoes>0),
   'metros_ops_com_atividade_proxy',(select coalesce(sum(metros_local_proxy),0) from base where execucoes>0),
   'ops_faturadas',(select count(*) from base where primeira_fatura is not null),
   'ops_faturadas_apontadas',(select count(*) from base where marcador='faturada_apontada'),
   'ops_faturadas_sem_apontamento',(select count(*) from base where marcador='faturada_sem_apontamento'),
   'ops_apontadas_sem_faturamento',(select count(*) from base where marcador='apontada_sem_faturamento'),
   'segundos_fechados',(select coalesce(sum(segundos_fechados),0) from base),
   'segundos_abertos',(select coalesce(sum(segundos_abertos),0) from base),
   'metros_faturados_microdata',(select coalesce(sum(metros_op_microdata),0) from base where primeira_fatura is not null and faturamento_situacao='total')),
  'total',coalesce((select max(total) from filtered),0),'pagina',v_page,'tamanho',v_size,
  'items',coalesce((select jsonb_agg(jsonb_build_object('ordem_id',id,'numero_op',numero_op,'cliente',cliente,
   'codigo_artigo',codigo_artigo,'artigo',artigo,'metros_local_proxy',metros_local_proxy,'metros_op_microdata',metros_op_microdata,
   'metros_faturados_microdata',case when faturamento_situacao='total' then metros_op_microdata end,'status_local',status_local,'faturamento_situacao',faturamento_situacao,
   'primeira_fatura',primeira_fatura,'ultima_fatura',ultima_fatura,'documentos',documentos,'pecas_faturadas',pecas_faturadas,
   'primeiro_apontamento',primeiro_apontamento,'ultimo_apontamento',ultimo_apontamento,'execucoes',execucoes,
   'segundos_fechados',segundos_fechados,'segundos_abertos',segundos_abertos,'apontamento_aberto',apontamento_aberto,
   'operacao_recente',operacao_recente,'marcador',marcador,'dias_ultimo_apontamento_faturamento',dias_ultimo_apontamento_faturamento)
   order by ultima_fatura desc nulls last,ultimo_apontamento desc nulls last,numero_op) from filtered),'[]'::jsonb),
  'atualizado_em',now()
 ) into v_result;
 return v_result;
end;$$;

revoke all on function public.relatorio_faturamento_microdata_admin(timestamptz,timestamptz,text,text,integer,integer) from public,anon;
revoke all on function public.relatorio_conciliacao_microdata_admin(timestamptz,timestamptz,timestamptz,timestamptz,text,text,text,integer,integer) from public,anon;
grant execute on function public.relatorio_faturamento_microdata_admin(timestamptz,timestamptz,text,text,integer,integer) to authenticated;
grant execute on function public.relatorio_conciliacao_microdata_admin(timestamptz,timestamptz,timestamptz,timestamptz,text,text,text,integer,integer) to authenticated;

comment on function public.relatorio_faturamento_microdata_admin(timestamptz,timestamptz,text,text,integer,integer)
 is 'Admin-only. Faturamento Microdata; metragem integral da OP contada uma vez quando faturamento total.';
comment on function public.relatorio_conciliacao_microdata_admin(timestamptz,timestamptz,timestamptz,timestamptz,text,text,text,integer,integer)
 is 'Admin-only. Cruza faturamento Microdata com histórico de apontamentos; metragem local é proxy cadastral.';
