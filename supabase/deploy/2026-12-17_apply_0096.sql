-- 0096 — Reserva (relatório 15/12, itens 5, 54 e 58).
--
-- Item 5: o saldo vence 7 dias antes da data de envio escolhida (antes: 15).
--         Se a data de envio muda, o vencimento acompanha.
-- Item 54: o câmbio usado no sinal fica gravado no pedido (reserve_fx_rate),
--         para o Admin e o site mostrarem sempre o mesmo valor.
-- Item 58: reserva que passou do prazo (180 dias depois da data de envio):
--         a TDP faz 3 tentativas de contato e manda o aviso final de 30 dias
--         (botão no pedido → reserve_final_notice_at). Passados os 30 dias, o
--         Action Center pede para cancelar o pedido, ficar com o sinal e
--         liberar a mercadoria.
-- Pode rodar de novo.

insert into app_settings (key, value) values ('reserve_balance_lead_days', '7'::jsonb)
on conflict (key) do update set value = '7'::jsonb;

alter table orders add column if not exists reserve_fx_rate numeric(14, 6);
alter table orders add column if not exists reserve_final_notice_at timestamptz;

insert into action_types (code, label, priority_group, default_severity, card_href, manual_resolve, sort)
values ('reserve_cancel_release', 'Reserve: cancelar e liberar a mercadoria', 4, 'critical', '/admin/envios-futuros?stage=expired', false, 47)
on conflict (code) do update set label = excluded.label, card_href = excluded.card_href;

create or replace function orders_reserve_lifecycle()
returns trigger
language plpgsql
as $$
declare
  max_days integer := coalesce(get_setting_numeric('reserve_max_days'), 180);
  lead_days integer := coalesce(get_setting_numeric('reserve_balance_lead_days'), 7)::integer;
  base_date timestamptz;
begin
  if new.payment_mode <> 'reserve' then
    return new;
  end if;

  base_date := coalesce(new.reserve_desired_delivery_date::timestamptz, new.reserved_at, now());

  if new.status = 'reserved' and new.reserve_stage is null then
    new.reserve_stage := 'reserved';
    new.reserve_stage_at := now();
    new.reserve_expires_at := coalesce(new.reserve_expires_at, base_date + make_interval(days => max_days));
  elsif new.status in ('paid', 'processing') and new.reserve_stage in ('reserved', 'balance_due', 'overdue') then
    new.reserve_stage := 'ready_to_ship';
    new.reserve_stage_at := now();
  elsif new.status in ('shipped', 'delivered') and new.reserve_stage is distinct from 'completed' and new.reserve_stage is not null then
    new.reserve_stage := 'completed';
    new.reserve_stage_at := now();
  end if;

  -- the storage window and the balance due date follow the shipping date when it changes
  if tg_op = 'UPDATE' and new.reserve_desired_delivery_date is distinct from old.reserve_desired_delivery_date
     and new.reserve_desired_delivery_date is not null then
    if new.reserve_stage in ('reserved', 'balance_due', 'overdue') then
      new.reserve_expires_at := new.reserve_desired_delivery_date::timestamptz + make_interval(days => max_days);
    end if;
    -- a due date typed by hand in the same update wins
    if new.reserve_balance_due_date is not distinct from old.reserve_balance_due_date then
      new.reserve_balance_due_date := new.reserve_desired_delivery_date - lead_days;
    end if;
  end if;

  if new.reserve_balance_due_date is null and new.reserve_desired_delivery_date is not null then
    new.reserve_balance_due_date := new.reserve_desired_delivery_date - lead_days;
  end if;
  return new;
end;
$$;

create or replace function refresh_reserve_stages()
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  r record;
  new_stage text;
  due_n integer := 0;
  overdue_n integer := 0;
  expired_n integer := 0;
  release_n integer := 0;
  action text := coalesce((select trim(both '"' from value::text) from app_settings where key = 'reserve_expiry_action'), 'flag');
  ref text;
  who text;
begin
  for r in
    select o.*, c.email as c_email,
           coalesce(nullif(c.company_name, ''), nullif(c.name, ''), c.email) as c_who
    from orders o left join customers c on c.id = o.customer_id
    where o.payment_mode = 'reserve' and o.status = 'reserved'
  loop
    ref := coalesce(r.order_number, left(r.id::text, 8));
    who := r.c_who;
    new_stage := r.reserve_stage;

    if r.reserve_expires_at is not null and r.reserve_expires_at <= now() then
      new_stage := 'expired';
    elsif r.reserve_balance_due_date is not null then
      if current_date > r.reserve_balance_due_date then
        new_stage := 'overdue';
      elsif current_date >= r.reserve_balance_due_date - 14 then
        new_stage := 'balance_due';
      else
        new_stage := 'reserved';
      end if;
    end if;

    if new_stage is distinct from r.reserve_stage then
      update orders set reserve_stage = new_stage, reserve_stage_at = now() where id = r.id;
    end if;

    -- Action Center
    if new_stage = 'balance_due' then
      due_n := due_n + 1;
      perform raise_action('reserve_balance_due', 'reserve_balance_due:' || r.id,
        'Saldo da reserva vence em ' || to_char(r.reserve_balance_due_date, 'DD/MM/YYYY'),
        'order', r.id, ref, who, r.total - coalesce(r.reserve_amount, 0), r.currency, 1, '/admin/pedidos/' || r.id);
    else
      perform resolve_action('reserve_balance_due:' || r.id);
    end if;

    if new_stage = 'overdue' then
      overdue_n := overdue_n + 1;
      perform resolve_action('reserve_balance_due:' || r.id);
      perform raise_action('reserve_overdue', 'reserve_overdue:' || r.id,
        'SALDO EM ATRASO desde ' || to_char(r.reserve_balance_due_date, 'DD/MM/YYYY') || ' — falar com o comprador (mudar a data?)',
        'order', r.id, ref, who, r.total - coalesce(r.reserve_amount, 0), r.currency, 1, '/admin/pedidos/' || r.id);
      perform queue_notification('reserve_overdue', r.customer_id, r.id,
        jsonb_build_object('due_date', r.reserve_balance_due_date, 'currency', r.currency),
        'reserve_overdue:' || r.id);
    elsif new_stage = 'expired' then
      expired_n := expired_n + 1;
      if r.reserve_final_notice_at is null then
        perform raise_action('reserve_overdue', 'reserve_overdue:' || r.id,
          'RESERVA VENCIDA — fazer 3 tentativas de contato; sem resposta, enviar o aviso final de 30 dias (botão no pedido)',
          'order', r.id, ref, who, r.total - coalesce(r.reserve_amount, 0), r.currency, 1, '/admin/pedidos/' || r.id, 'critical');
        perform queue_notification('reserve_expired', r.customer_id, r.id,
          jsonb_build_object('currency', r.currency), 'reserve_expired:' || r.id);
      elsif r.reserve_final_notice_at + interval '30 days' <= now() then
        release_n := release_n + 1;
        perform resolve_action('reserve_overdue:' || r.id);
        perform raise_action('reserve_cancel_release', 'reserve_cancel_release:' || r.id,
          'Aviso final de ' || to_char(r.reserve_final_notice_at, 'DD/MM/YYYY') || ' venceu — cancelar o pedido, ficar com o sinal e liberar a mercadoria',
          'order', r.id, ref, who, coalesce(r.reserve_amount, 0), r.currency, 1, '/admin/pedidos/' || r.id, 'critical');
      else
        -- final notice sent: waiting the 30 days
        perform resolve_action('reserve_overdue:' || r.id);
      end if;
      if action = 'cancel' and r.reserve_final_notice_at is not null and r.reserve_final_notice_at + interval '30 days' <= now() then
        update orders set status = 'canceled' where id = r.id and status = 'reserved';
      end if;
    else
      perform resolve_action('reserve_overdue:' || r.id);
    end if;
  end loop;

  -- close items of orders that are no longer open reserves
  update action_items set status = 'resolved', resolution = 'auto', resolved_at = now(), updated_at = now()
  where status = 'open' and action_type in ('reserve_balance_due', 'reserve_overdue', 'reserve_cancel_release') and reference_type = 'order'
    and not exists (select 1 from orders o where o.id = action_items.reference_id and o.payment_mode = 'reserve' and o.status = 'reserved');

  return jsonb_build_object('balance_due', due_n, 'overdue', overdue_n, 'expired', expired_n, 'cancel_release', release_n);
end;
$$;

-- reservas abertas: vencimento do saldo recalculado com 7 dias
update orders
   set reserve_balance_due_date = reserve_desired_delivery_date - 7
 where payment_mode = 'reserve' and status = 'reserved'
   and reserve_desired_delivery_date is not null;
