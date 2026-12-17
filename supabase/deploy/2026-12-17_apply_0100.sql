-- 0100 · Item 48c (relatório 15/12): pedido ajustado precisa do aceite do cliente.
-- Quando a TDP retira uma peça ou muda quantidade/preço/peça antes do pagamento,
-- o pedido confirmado fica com "adjustment_required": o pagamento só abre depois
-- que o cliente aceita (adjustment_accepted_at). O cliente recebe o e-mail
-- "order_adjusted" com o que mudou e o novo total. O pedido original continua
-- guardado (original_qty / original_unit_price / original_subtotal).

alter table orders
  add column if not exists adjustment_required boolean not null default false,
  add column if not exists adjustment_accepted_at timestamptz;

-- true when the confirmed order differs from the Original Request
create or replace function order_is_adjusted(p_order_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from order_items i
    where i.order_id = p_order_id
      and (
        coalesce(i.added_by_tdp, false)
        or (i.original_qty is not null and i.item_status not in ('available', 'requested'))
        or (i.original_qty is not null and i.qty <> i.original_qty)
        or (i.original_unit_price is not null and i.unit_price <> i.original_unit_price)
      )
  );
$$;

-- short, human list of the changes, in the e-mail language
create or replace function order_adjustment_summary(p_order_id uuid, p_locale text)
returns text
language sql
stable
security definer
set search_path = public
as $$
  select coalesce(string_agg(line, E'\n' order by ord, title), '')
  from (
    select
      case
        when coalesce(i.added_by_tdp, false) then 3
        when i.item_status not in ('available', 'requested') then 1
        else 2
      end as ord,
      coalesce(i.product_title, '') as title,
      (case
        when coalesce(i.added_by_tdp, false) then
          case p_locale when 'pt' then '+ Incluído: ' when 'es' then '+ Agregado: ' else '+ Added: ' end
        when i.item_status not in ('available', 'requested') then
          case p_locale when 'pt' then '− Retirado: ' when 'es' then '− Retirado: ' else '− Removed: ' end
        else
          case p_locale when 'pt' then '~ Alterado: ' when 'es' then '~ Modificado: ' else '~ Changed: ' end
      end)
      || coalesce(
           nullif(case p_locale when 'en' then pr.title_en when 'es' then pr.title_es end, ''),
           nullif(i.product_title, ''), 'Item')
      || coalesce(' · ' || nullif(i.color, ''), '')
      || coalesce(' · ' || nullif(i.size, ''), '')
      || case
           when i.item_status not in ('available', 'requested') then ' × ' || coalesce(i.original_qty, i.qty)
           when coalesce(i.added_by_tdp, false) or i.original_qty is null or i.original_qty = i.qty then ' × ' || i.qty
           else ' × ' || i.original_qty || ' → ' || i.qty
         end
      || case
           when i.original_unit_price is not null and i.unit_price <> i.original_unit_price
                and i.item_status in ('available', 'requested')
             then ' (' || i.original_unit_price || ' → ' || i.unit_price || ')'
           else ''
         end as line
    from order_items i
    left join products pr on pr.id = i.product_id
    where i.order_id = p_order_id
      and (
        coalesce(i.added_by_tdp, false)
        or (i.original_qty is not null and i.item_status not in ('available', 'requested'))
        or (i.original_qty is not null and i.qty <> i.original_qty)
        or (i.original_unit_price is not null and i.unit_price <> i.original_unit_price)
      )
  ) x;
$$;

-- BEFORE UPDATE: an adjusted order cannot be paid until the buyer accepts it
create or replace function orders_adjustment_gate()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if new.status = 'confirmed_awaiting_payment'
     and old.status is distinct from 'confirmed_awaiting_payment'
     and new.adjustment_accepted_at is null
     and order_is_adjusted(new.id) then
    new.adjustment_required := true;
  end if;
  if new.adjustment_required and new.adjustment_accepted_at is null then
    new.payment_released_at := null;
  end if;
  return new;
end;
$$;

drop trigger if exists orders_adjustment_gate on orders;
create trigger orders_adjustment_gate
  before update on orders
  for each row execute function orders_adjustment_gate();

-- e-mail: "order_adjusted" (with the list of changes) instead of "stock_confirmed"
CREATE OR REPLACE FUNCTION public.orders_notify()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  base jsonb;
  loc text;
begin
  if tg_op = 'UPDATE' and new.status is not distinct from old.status then
    return null;
  end if;

  base := jsonb_build_object(
    'currency', new.currency,
    'subtotal', new.subtotal,
    'freight', new.shipping_cost,
    'duties_mode', new.duties_mode,
    'incoterm', new.incoterm,
    'total', new.total,
    'stock_hold_until', new.stock_hold_until,
    'reserve_amount', new.reserve_amount
  );

  if tg_op = 'INSERT' and new.status in ('order_request', 'created') then
    perform queue_notification('order_request_received', new.customer_id, new.id, base);
  elsif new.status = 'confirmed_awaiting_payment' then
    if new.adjustment_required and new.adjustment_accepted_at is null then
      select coalesce(case when new.communication_locale in ('en', 'es', 'pt') then new.communication_locale end,
                      case when c.locale in ('es', 'pt') then c.locale else 'en' end)
        into loc from customers c where c.id = new.customer_id;
      perform queue_notification('order_adjusted', new.customer_id, new.id,
        base || jsonb_build_object(
          'original_subtotal', new.original_subtotal,
          'changes', order_adjustment_summary(new.id, coalesce(loc, 'en'))
        ));
    else
      perform queue_notification('stock_confirmed', new.customer_id, new.id, base);
    end if;
  elsif new.status = 'reserved' then
    perform queue_notification('reserve_confirmed', new.customer_id, new.id, base);
  end if;
  return null;
end;
$function$;
