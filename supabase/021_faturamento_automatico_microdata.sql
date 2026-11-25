-- Sincronização incremental e encerramento seguro de OPs faturadas no Microdata.
-- A chave do ERP permanece somente nos secrets das Edge Functions.

create extension if not exists pg_cron;
create extension if not exists pg_net;

create table if not exists public.faturamento_ops(
 ordem_producao_id uuid primary key references public.ordens_producao(id) on delete cascade,
 empresa text,
 situacao text not null check(situacao in('nao_faturada','parcial','total')),
 faturada_em timestamptz,
 pecas_faturadas numeric not null default 0 check(pecas_faturadas>=0),
 pecas_recebidas numeric not null default 0 check(pecas_recebidas>=0),
 bloqueia_novos_apontamentos boolean not null default false,
 pendencia_encerramento boolean not null default false,
 encerramento_automatico_em timestamptz,
 divergencia text,
 erro text,
 sincronizado_em timestamptz not null default now(),
 atualizado_em timestamptz not null default now()
);

create table if not exists public.faturamento_notas(
 id uuid primary key default gen_random_uuid(),
 ordem_producao_id uuid not null references public.ordens_producao(id) on delete cascade,
 empresa_nf text not null,
 nf_saida text not null,
 serie text not null,
 emitida_em timestamptz,
 pecas numeric not null default 0 check(pecas>=0),
 cancelada_em timestamptz,
 atualizado_em timestamptz not null default now(),
 unique(ordem_producao_id,empresa_nf,nf_saida,serie)
);

create table if not exists public.faturamento_historico(
 id uuid primary key default gen_random_uuid(),
 ordem_producao_id uuid references public.ordens_producao(id) on delete set null,
 numero_op text,
 empresa text,
 evento text not null check(evento in('faturamento','cancelamento','encerramento_automatico','erro')),
 evento_chave text not null unique,
 payload jsonb not null default '{}'::jsonb,
 criado_em timestamptz not null default now()
);

create table if not exists public.faturamento_sync_estado(
 id boolean primary key default true check(id),
 proximo_desde timestamptz not null,
 em_execucao boolean not null default false,
 token_execucao uuid,
 iniciada_em timestamptz,
 ultima_sincronizacao_em timestamptz,
 ultimo_sucesso_em timestamptz,
 ultimo_erro text,
 ultimo_resultado jsonb not null default '{}'::jsonb,
 atualizado_em timestamptz not null default now()
);

insert into public.faturamento_sync_estado(id,proximo_desde)
values(true,now()-interval '30 days') on conflict(id) do nothing;

create index if not exists faturamento_ops_situacao_idx on public.faturamento_ops(situacao,bloqueia_novos_apontamentos,pendencia_encerramento);
create index if not exists faturamento_notas_identificacao_idx on public.faturamento_notas(empresa_nf,nf_saida,serie);
create index if not exists faturamento_historico_ordem_idx on public.faturamento_historico(ordem_producao_id,criado_em desc);

alter table public.faturamento_ops enable row level security;
alter table public.faturamento_notas enable row level security;
alter table public.faturamento_historico enable row level security;
alter table public.faturamento_sync_estado enable row level security;

drop policy if exists "estado de sync restrito ao serviço" on public.faturamento_sync_estado;
create policy "estado de sync restrito ao serviço" on public.faturamento_sync_estado for select to authenticated using(false);

drop policy if exists "admin consulta faturamento de ops" on public.faturamento_ops;
create policy "admin consulta faturamento de ops" on public.faturamento_ops for select to authenticated using(public.usuario_pode_administrar());
drop policy if exists "admin consulta notas de faturamento" on public.faturamento_notas;
create policy "admin consulta notas de faturamento" on public.faturamento_notas for select to authenticated using(public.usuario_pode_administrar());
drop policy if exists "admin consulta historico de faturamento" on public.faturamento_historico;
create policy "admin consulta historico de faturamento" on public.faturamento_historico for select to authenticated using(public.usuario_pode_administrar());

revoke all on public.faturamento_ops,public.faturamento_notas,public.faturamento_historico,public.faturamento_sync_estado from public,anon;
grant select on public.faturamento_ops,public.faturamento_notas,public.faturamento_historico to authenticated;

create or replace function ibicolors_private.tentar_encerrar_op_faturada(p_ordem_id uuid)
returns boolean language plpgsql security definer set search_path='' as $$
declare v_op public.ordens_producao%rowtype;v_fat public.faturamento_ops%rowtype;
begin
 select * into v_fat from public.faturamento_ops where ordem_producao_id=p_ordem_id and situacao='total' and bloqueia_novos_apontamentos for update;
 if v_fat.ordem_producao_id is null then return false;end if;
 select * into v_op from public.ordens_producao where id=p_ordem_id for update;
 if v_op.id is null then return false;end if;
 if v_op.encerrada_em is not null then
  update public.faturamento_ops set pendencia_encerramento=false,atualizado_em=now() where ordem_producao_id=p_ordem_id;
  return false;
 end if;
 if exists(select 1 from public.apontamentos a join public.operacoes o on o.id=a.operacao_id where o.ordem_producao_id=p_ordem_id and a.termino_em is null) then
  update public.faturamento_ops set pendencia_encerramento=true,atualizado_em=now() where ordem_producao_id=p_ordem_id;
  return false;
 end if;
 update public.ordens_producao set encerrada_em=now(),encerrada_por=null,motivo_encerramento='Encerramento automático por faturamento total no Microdata',status='finalizada'::public.status_op,atualizado_em=now() where id=p_ordem_id;
 update public.faturamento_ops set pendencia_encerramento=false,encerramento_automatico_em=coalesce(encerramento_automatico_em,now()),atualizado_em=now() where ordem_producao_id=p_ordem_id;
 insert into public.faturamento_historico(ordem_producao_id,numero_op,empresa,evento,evento_chave,payload)
 values(p_ordem_id,v_op.numero_op,v_fat.empresa,'encerramento_automatico','encerramento:'||p_ordem_id::text,jsonb_build_object('faturada_em',v_fat.faturada_em,'origem','microdata_api'))
 on conflict(evento_chave) do nothing;
 return true;
end;$$;

create or replace function ibicolors_private.bloquear_apontamento_op_faturada()
returns trigger language plpgsql security definer set search_path='' as $$
declare v_ordem uuid;
begin
 select ordem_producao_id into v_ordem from public.operacoes where id=new.operacao_id;
 if exists(select 1 from public.faturamento_ops where ordem_producao_id=v_ordem and bloqueia_novos_apontamentos) then
  raise exception 'OP totalmente faturada e bloqueada para novos apontamentos.';
 end if;
 return new;
end;$$;

drop trigger if exists bloquear_apontamento_op_faturada on public.apontamentos;
create trigger bloquear_apontamento_op_faturada before insert on public.apontamentos for each row execute function ibicolors_private.bloquear_apontamento_op_faturada();

create or replace function ibicolors_private.encerrar_op_faturada_apos_apontamento()
returns trigger language plpgsql security definer set search_path='' as $$
declare v_ordem uuid;
begin
 if old.termino_em is null and new.termino_em is not null then
  select ordem_producao_id into v_ordem from public.operacoes where id=new.operacao_id;
  perform ibicolors_private.tentar_encerrar_op_faturada(v_ordem);
 end if;
 return new;
end;$$;

drop trigger if exists encerrar_op_faturada_apos_apontamento on public.apontamentos;
create trigger encerrar_op_faturada_apos_apontamento after update of termino_em on public.apontamentos for each row execute function ibicolors_private.encerrar_op_faturada_apos_apontamento();

create or replace function public.validar_segredo_sync_faturamento(p_secret text)
returns boolean language sql stable security definer set search_path='' as $$
 select coalesce(p_secret=(select decrypted_secret from vault.decrypted_secrets where name='ibicolors_faturamento_cron_secret' limit 1),false)
$$;

create or replace function public.iniciar_sync_faturamento()
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_estado public.faturamento_sync_estado%rowtype;v_token uuid:=gen_random_uuid();
begin
 if not pg_try_advisory_xact_lock(hashtextextended('ibicolors:faturamento:sync',0)) then return null;end if;
 select * into v_estado from public.faturamento_sync_estado where id for update;
 if v_estado.em_execucao and v_estado.iniciada_em>now()-interval '10 minutes' then return null;end if;
 update public.faturamento_sync_estado set em_execucao=true,token_execucao=v_token,iniciada_em=now(),ultima_sincronizacao_em=now(),ultimo_erro=null,atualizado_em=now() where id;
 return jsonb_build_object('token',v_token,'desde',to_char(v_estado.proximo_desde at time zone 'America/Sao_Paulo','YYYY-MM-DD"T"HH24:MI:SS')||'-03:00');
end;$$;

create or replace function public.falhar_sync_faturamento(p_token uuid,p_erro text)
returns void language plpgsql security definer set search_path='' as $$
begin
 update public.faturamento_sync_estado set em_execucao=false,token_execucao=null,ultimo_erro=left(coalesce(p_erro,'Erro não informado'),2000),atualizado_em=now() where id and token_execucao=p_token;
end;$$;

create or replace function public.processar_sync_faturamento(p_token uuid,p_payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_estado public.faturamento_sync_estado%rowtype;v_event jsonb;v_note jsonb;v_op public.ordens_producao%rowtype;v_order_id uuid;v_event_key text;v_count_fat integer:=0;v_count_cancel integer:=0;v_count_unlinked integer:=0;v_affected record;v_active_pieces numeric;v_new_status text;v_next timestamptz;
begin
 select * into v_estado from public.faturamento_sync_estado where id for update;
 if not v_estado.em_execucao or v_estado.token_execucao is distinct from p_token then raise exception 'Lease de sincronização inválido ou expirado.';end if;
 if jsonb_typeof(coalesce(p_payload->'faturadas','[]'::jsonb))<>'array' or jsonb_typeof(coalesce(p_payload->'canceladas','[]'::jsonb))<>'array' then raise exception 'Contrato de faturamento inválido.';end if;
 begin v_next=(p_payload->>'proximo_desde')::timestamptz;exception when others then raise exception 'Cursor proximo_desde inválido.';end;

 for v_event in select value from jsonb_array_elements(coalesce(p_payload->'faturadas','[]'::jsonb)) loop
  if coalesce(v_event->>'situacao','') not in('nao_faturada','parcial','total') or coalesce(v_event->>'numero_op','')!~'^\d{1,20}$' then raise exception 'Evento de faturamento inválido.';end if;
  v_order_id=null;
  select * into v_op from public.ordens_producao where numero_op=v_event->>'numero_op' order by criado_em desc limit 1;
  if v_op.id is null then select * into v_op from public.ordens_producao where regexp_replace(numero_op,'^0+','')=regexp_replace(v_event->>'numero_op','^0+','') order by criado_em desc limit 1;end if;
  v_order_id=v_op.id;v_event_key='faturamento:'||coalesce(v_event->>'empresa','')||':'||(v_event->>'numero_op')||':'||md5(v_event::text);
  insert into public.faturamento_historico(ordem_producao_id,numero_op,empresa,evento,evento_chave,payload)
  values(v_order_id,v_event->>'numero_op',nullif(v_event->>'empresa',''),'faturamento',v_event_key,v_event) on conflict(evento_chave) do nothing;
  if v_order_id is null then v_count_unlinked=v_count_unlinked+1;continue;end if;
  insert into public.faturamento_ops(ordem_producao_id,empresa,situacao,faturada_em,pecas_faturadas,pecas_recebidas,bloqueia_novos_apontamentos,pendencia_encerramento,sincronizado_em,atualizado_em,erro)
  values(v_order_id,nullif(v_event->>'empresa',''),v_event->>'situacao',nullif(v_event->>'faturada_em','')::timestamptz,coalesce((v_event->>'pecas_faturadas')::numeric,0),coalesce((v_event->>'pecas_recebidas')::numeric,0),(v_event->>'situacao')='total',false,now(),now(),null)
  on conflict(ordem_producao_id) do update set empresa=excluded.empresa,situacao=excluded.situacao,faturada_em=excluded.faturada_em,pecas_faturadas=excluded.pecas_faturadas,pecas_recebidas=excluded.pecas_recebidas,bloqueia_novos_apontamentos=excluded.bloqueia_novos_apontamentos,pendencia_encerramento=false,sincronizado_em=now(),atualizado_em=now(),erro=null;
  for v_note in select value from jsonb_array_elements(coalesce(v_event->'notas','[]'::jsonb)) loop
   if nullif(v_note->>'empresa_nf','') is null or nullif(v_note->>'nf_saida','') is null or (v_note->>'serie') is null then raise exception 'Nota de faturamento sem identificação completa.';end if;
   insert into public.faturamento_notas(ordem_producao_id,empresa_nf,nf_saida,serie,emitida_em,pecas,cancelada_em,atualizado_em)
   values(v_order_id,v_note->>'empresa_nf',v_note->>'nf_saida',v_note->>'serie',nullif(v_note->>'emitida_em','')::timestamptz,coalesce((v_note->>'pecas')::numeric,0),null,now())
   on conflict(ordem_producao_id,empresa_nf,nf_saida,serie) do update set emitida_em=excluded.emitida_em,pecas=excluded.pecas,cancelada_em=null,atualizado_em=now();
  end loop;
  if v_event->>'situacao'='total' then perform ibicolors_private.tentar_encerrar_op_faturada(v_order_id);end if;
  v_count_fat=v_count_fat+1;
 end loop;

 for v_event in select value from jsonb_array_elements(coalesce(p_payload->'canceladas','[]'::jsonb)) loop
  if nullif(v_event->>'empresa_nf','') is null or nullif(v_event->>'nf_saida','') is null or (v_event->>'serie') is null then raise exception 'Cancelamento sem identificação completa.';end if;
  for v_affected in select distinct ordem_producao_id from public.faturamento_notas where empresa_nf=v_event->>'empresa_nf' and nf_saida=v_event->>'nf_saida' and serie=v_event->>'serie' loop
   update public.faturamento_notas set cancelada_em=coalesce(nullif(v_event->>'cancelada_em','')::timestamptz,now()),atualizado_em=now() where ordem_producao_id=v_affected.ordem_producao_id and empresa_nf=v_event->>'empresa_nf' and nf_saida=v_event->>'nf_saida' and serie=v_event->>'serie';
   select coalesce(sum(pecas),0) into v_active_pieces from public.faturamento_notas where ordem_producao_id=v_affected.ordem_producao_id and cancelada_em is null;
   select case when v_active_pieces<=0 then 'nao_faturada' when pecas_recebidas>0 and v_active_pieces>=pecas_recebidas then 'total' else 'parcial' end into v_new_status from public.faturamento_ops where ordem_producao_id=v_affected.ordem_producao_id;
   update public.faturamento_ops set situacao=v_new_status,pecas_faturadas=v_active_pieces,bloqueia_novos_apontamentos=v_new_status='total',pendencia_encerramento=false,divergencia=case when encerramento_automatico_em is not null and v_new_status<>'total' then 'NF cancelada após encerramento automático; revisar sem reabertura automática.' else divergencia end,sincronizado_em=now(),atualizado_em=now() where ordem_producao_id=v_affected.ordem_producao_id;
   select numero_op into v_event_key from public.ordens_producao where id=v_affected.ordem_producao_id;
   insert into public.faturamento_historico(ordem_producao_id,numero_op,evento,evento_chave,payload)
   values(v_affected.ordem_producao_id,v_event_key,'cancelamento','cancelamento:'||(v_event->>'empresa_nf')||':'||(v_event->>'nf_saida')||':'||(v_event->>'serie')||':'||coalesce(v_event->>'cancelada_em','sem-data'),v_event) on conflict(evento_chave) do nothing;
   if v_new_status='total' then perform ibicolors_private.tentar_encerrar_op_faturada(v_affected.ordem_producao_id);end if;
  end loop;
  if not found then
   insert into public.faturamento_historico(evento,evento_chave,payload)
   values('cancelamento','cancelamento-sem-vinculo:'||(v_event->>'empresa_nf')||':'||(v_event->>'nf_saida')||':'||(v_event->>'serie')||':'||coalesce(v_event->>'cancelada_em','sem-data'),v_event) on conflict(evento_chave) do nothing;
   v_count_unlinked=v_count_unlinked+1;
  end if;
  v_count_cancel=v_count_cancel+1;
 end loop;

 update public.faturamento_sync_estado set proximo_desde=v_next,em_execucao=false,token_execucao=null,ultimo_sucesso_em=now(),ultimo_erro=null,ultimo_resultado=jsonb_build_object('faturadas',v_count_fat,'canceladas',v_count_cancel,'nao_vinculadas',v_count_unlinked),atualizado_em=now() where id and token_execucao=p_token;
 return jsonb_build_object('faturadas',v_count_fat,'canceladas',v_count_cancel,'nao_vinculadas',v_count_unlinked,'proximo_desde',v_next);
end;$$;

create or replace function public.listar_faturamento_admin()
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 perform public.exigir_admin();
 return jsonb_build_object(
  'sync',(select jsonb_build_object('proximo_desde',proximo_desde,'em_execucao',em_execucao,'iniciada_em',iniciada_em,'ultima_sincronizacao_em',ultima_sincronizacao_em,'ultimo_sucesso_em',ultimo_sucesso_em,'ultimo_erro',ultimo_erro,'ultimo_resultado',ultimo_resultado) from public.faturamento_sync_estado where id),
  'itens',coalesce((select jsonb_agg(jsonb_build_object('ordem_id',o.id,'numero_op',o.numero_op,'cliente',o.cliente,'situacao',f.situacao,'faturada_em',f.faturada_em,'pecas_faturadas',f.pecas_faturadas,'pecas_recebidas',f.pecas_recebidas,'bloqueada',f.bloqueia_novos_apontamentos,'pendencia',f.pendencia_encerramento,'encerrada_em',o.encerrada_em,'encerramento_automatico_em',f.encerramento_automatico_em,'divergencia',f.divergencia,'erro',f.erro,'sincronizado_em',f.sincronizado_em,'notas',coalesce((select jsonb_agg(jsonb_build_object('empresa_nf',n.empresa_nf,'nf_saida',n.nf_saida,'serie',n.serie,'emitida_em',n.emitida_em,'pecas',n.pecas,'cancelada_em',n.cancelada_em) order by n.emitida_em) from public.faturamento_notas n where n.ordem_producao_id=o.id),'[]'::jsonb)) order by f.atualizado_em desc) from public.faturamento_ops f join public.ordens_producao o on o.id=f.ordem_producao_id),'[]'::jsonb)
 );
end;$$;

revoke all on function ibicolors_private.tentar_encerrar_op_faturada(uuid),ibicolors_private.bloquear_apontamento_op_faturada(),ibicolors_private.encerrar_op_faturada_apos_apontamento() from public,anon,authenticated;
revoke all on function public.validar_segredo_sync_faturamento(text),public.iniciar_sync_faturamento(),public.falhar_sync_faturamento(uuid,text),public.processar_sync_faturamento(uuid,jsonb) from public,anon,authenticated;
grant execute on function public.validar_segredo_sync_faturamento(text),public.iniciar_sync_faturamento(),public.falhar_sync_faturamento(uuid,text),public.processar_sync_faturamento(uuid,jsonb) to service_role;
revoke all on function public.listar_faturamento_admin() from public,anon;
grant execute on function public.listar_faturamento_admin() to authenticated;

do $$begin
 if not exists(select 1 from vault.secrets where name='ibicolors_project_url') then perform vault.create_secret('https://qwmgcyfxxgfiffdpidlc.supabase.co','ibicolors_project_url','URL do projeto para o cron de faturamento');end if;
 if not exists(select 1 from vault.secrets where name='ibicolors_faturamento_cron_secret') then perform vault.create_secret(gen_random_uuid()::text||gen_random_uuid()::text,'ibicolors_faturamento_cron_secret','Segredo interno do cron de faturamento');end if;
end$$;

do $$declare v_job bigint;begin
 select jobid into v_job from cron.job where jobname='ibicolors-sync-faturamento-microdata';
 if v_job is not null then perform cron.unschedule(v_job);end if;
 perform cron.schedule('ibicolors-sync-faturamento-microdata','*/5 * * * *',$cron$
  select net.http_post(
   url:=(select decrypted_secret from vault.decrypted_secrets where name='ibicolors_project_url')||'/functions/v1/sincronizar-faturamento-microdata',
   headers:=jsonb_build_object('Content-Type','application/json','x-cron-secret',(select decrypted_secret from vault.decrypted_secrets where name='ibicolors_faturamento_cron_secret')),
   body:='{}'::jsonb,
   timeout_milliseconds:=30000
  );
 $cron$);
end$$;
