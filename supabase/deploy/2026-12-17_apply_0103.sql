-- 0103 · Item 43 (relatório 15/12): total do pedido = soma das linhas.
-- O subtotal era recalculado só por algumas ações do Admin; qualquer outra
-- mudança nas linhas (status, quantidade, remoção) deixava o valor velho
-- (ex.: TD-457642 com 0 peças e total de US$ 209). Agora o banco recalcula
-- o subtotal sempre que uma linha muda, enquanto o pedido não foi pago.
-- Frete, impostos e total continuam vindo de orders_compute_charges.

create or replace function order_items_sync_subtotal()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  oid uuid := coalesce(new.order_id, old.order_id);
  s numeric;
begin
  select round(coalesce(sum(i.qty * i.unit_price), 0), 2) into s
    from order_items i
   where i.order_id = oid
     and i.item_status in ('available', 'requested');
  update orders
     set subtotal = s
   where id = oid
     and status not in ('paid', 'processing', 'shipped', 'delivered', 'canceled', 'reserved')
     and subtotal is distinct from s;
  return null;
end;
$$;

drop trigger if exists order_items_sync_subtotal on order_items;
create trigger order_items_sync_subtotal
  after insert or update of qty, unit_price, item_status or delete on order_items
  for each row execute function order_items_sync_subtotal();

-- fix the open orders now
update orders o
   set subtotal = x.s
  from (
    select o2.id, round(coalesce(sum(i.qty * i.unit_price) filter (where i.item_status in ('available', 'requested')), 0), 2) as s
      from orders o2
      left join order_items i on i.order_id = o2.id
     where o2.status not in ('paid', 'processing', 'shipped', 'delivered', 'canceled', 'reserved')
     group by o2.id
  ) x
 where x.id = o.id
   and o.subtotal is distinct from x.s;
