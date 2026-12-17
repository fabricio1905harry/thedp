-- Item 59 (relatório 15-12): horas de reserva temporária por fornecedor.
-- Admin › Automação › fornecedor: "Horas de reserva temporária" (padrão 48; 0 = o fornecedor não reserva).
-- Ao gerar o Confirmed Order, o Admin já vem com a reserva do fornecedor do pedido selecionada
-- (o menor prazo entre os fornecedores das peças; 0 em qualquer um = "não consegue reservar").

alter table connectors add column if not exists stock_hold_hours integer not null default 48
  check (stock_hold_hours between 0 and 720);

create or replace function order_supplier_hold_hours(p_order uuid)
returns integer language sql stable security definer set search_path = public as $$
  select coalesce(min(c.stock_hold_hours), 48)::integer
    from order_items oi
    left join variants v on v.id = oi.variant_id
    join products p on p.id = coalesce(oi.product_id, v.product_id)
    join connectors c on c.id = p.connector_id
   where oi.order_id = p_order
     and coalesce(oi.item_status, 'requested') not in ('removed', 'unavailable_out_of_stock', 'unavailable_order_only');
$$;
grant execute on function order_supplier_hold_hours(uuid) to authenticated, service_role;
