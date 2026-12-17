-- 0095 — Itens 4, 51 e 52 (relatório 15/12): imposto pago pelo cliente na
-- chegada (DAP) é o padrão para todos os países.
--
-- 1) orders.incoterm aceita 'DAP'.
-- 2) As regras de impostos por mercado passam de "pré-pago" para "pago na
--    importação" (padrão '*' e as demais). Continua editável no Admin › Impostos.
-- 3) O incoterm do pedido segue o modo de impostos: pré-pago = DDP; qualquer
--    outro (ou ainda não informado) = DAP. Assim o pedido nunca diz "DDP" e
--    "pago na importação" ao mesmo tempo.
-- 4) O total só soma os impostos quando são pré-pagos (DDP). Em DAP o cliente
--    paga ao transportador na entrega.
-- Pode rodar de novo.

alter table orders drop constraint if exists orders_incoterm_check;
alter table orders add constraint orders_incoterm_check check (incoterm is null or incoterm in ('DDP', 'DDU', 'DAP'));
alter table orders alter column incoterm set default 'DAP';

update duties_taxes_rules
   set mode = 'upon_import',
       note = case when market_type = 'default'
                   then 'Padrão (14/12): impostos pagos pelo cliente ao transportador na entrega (DAP).'
                   else note end,
       updated_at = now()
 where mode = 'prepaid';

insert into duties_taxes_rules (market_type, market, mode, note)
values ('default', '*', 'upon_import', 'Padrão (14/12): impostos pagos pelo cliente ao transportador na entrega (DAP).')
on conflict (market_type, market) do nothing;

create or replace function orders_compute_charges()
returns trigger
language plpgsql
as $$
begin
  new.incoterm := case when new.duties_mode = 'prepaid' then 'DDP' else 'DAP' end;
  new.shipping_cost := new.freight_amount + new.insurance_amount + new.fuel_surcharge_amount
    + new.demand_surcharge_amount + new.export_declaration_amount + new.other_dhl_amount;
  new.duties_estimate := case when new.duties_mode = 'prepaid' then new.duties_taxes_amount else 0 end;
  new.total := round(coalesce(new.subtotal, 0) + new.shipping_cost + new.duties_estimate + new.other_charges_amount, 2);
  return new;
end;
$$;

-- pedidos já existentes ficam coerentes (o gatilho recalcula incoterm e total)
update orders set duties_mode = duties_mode;
