-- Item 2 (relatório 15-12): registro de cada sincronização do fornecedor (Admin › Automação).
-- O n8n envia um produto por chamada ao /api/ingest/product; as chamadas do mesmo fornecedor são agrupadas
-- numa sincronização (sync_runs) enquanto chegam com menos de 15 minutos entre si. A execução é encerrada
-- pelo cron de hora em hora (close_stale_sync_runs) — ou na hora, se o n8n mandar "sync_finished": true.
-- Conta: novos, alterados (atualizados), sem mudança, protegidos (aprovados) e erros (com a mensagem).

alter table sync_runs
  add column if not exists last_activity_at timestamptz not null default now(),
  add column if not exists unchanged integer not null default 0,
  add column if not exists protected integer not null default 0,
  add column if not exists trigger text;

create or replace function sync_run_touch(
  p_connector uuid,
  p_outcome text,           -- 'created' | 'updated' | 'unchanged' | 'protected' | 'failed'
  p_error text default null,
  p_ref text default null,
  p_finish boolean default false
)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  rid uuid;
begin
  select id into rid from sync_runs
   where connector_id is not distinct from p_connector
     and finished_at is null
     and last_activity_at > now() - interval '15 minutes'
   order by started_at desc limit 1
   for update;
  if rid is null then
    insert into sync_runs (connector_id, started_at, last_activity_at) values (p_connector, now(), now())
    returning id into rid;
  end if;
  update sync_runs set
    created = created + (p_outcome = 'created')::int,
    updated = updated + (p_outcome = 'updated')::int,
    unchanged = unchanged + (p_outcome = 'unchanged')::int,
    protected = protected + (p_outcome = 'protected')::int,
    failed = failed + (p_outcome = 'failed')::int,
    error_log = case when p_outcome = 'failed' and coalesce(jsonb_array_length(coalesce(error_log, '[]'::jsonb)), 0) < 50
      then coalesce(error_log, '[]'::jsonb) || jsonb_build_array(jsonb_build_object('at', now(), 'ref', p_ref, 'error', left(coalesce(p_error, ''), 300)))
      else error_log end,
    last_activity_at = now(),
    finished_at = case when p_finish then now() else finished_at end
  where id = rid;
  return rid;
end;
$$;
revoke execute on function sync_run_touch(uuid, text, text, text, boolean) from public;
grant execute on function sync_run_touch(uuid, text, text, text, boolean) to service_role;

create or replace function close_stale_sync_runs()
returns integer language sql security definer set search_path = public as $$
  with closed as (
    update sync_runs set finished_at = last_activity_at
     where finished_at is null and last_activity_at <= now() - interval '15 minutes'
    returning 1
  )
  select count(*)::int from closed;
$$;
grant execute on function close_stale_sync_runs() to service_role;
