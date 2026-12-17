-- 0102 · Item 48b (relatório 15/12): diferença de SHA/BEN vai para o próximo pedido.
-- Quando a TDP confirma uma transferência com valor recebido MENOR que o esperado
-- (o cliente escolheu SHA ou BEN em vez de OUR), a diferença fica registrada no
-- cadastro do cliente (customers.carryover_amount) e entra sozinha no próximo
-- pedido dele, em "Outras cobranças" (orders.prior_shortfall_amount mostra quanto).
-- Pedido cancelado antes de qualquer pagamento devolve a diferença ao cadastro.

alter table customers
  add column if not exists carryover_amount numeric(12, 2) not null default 0,
  add column if not exists carryover_currency text;

alter table orders
  add column if not exists prior_shortfall_amount numeric(12, 2) not null default 0;

alter table payments
  add column if not exists shortfall_recorded numeric(12, 2) not null default 0;

-- converts an amount between currencies through the BRL rates of the Admin
create or replace function convert_amount(p_amount numeric, p_from text, p_to text)
returns numeric
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  r_from numeric;
  r_to numeric;
begin
  if p_amount is null or p_amount = 0 or upper(p_from) = upper(p_to) then
    return coalesce(p_amount, 0);
  end if;
  r_from := case when upper(p_from) = 'BRL' then 1 else latest_brl_rate(upper(p_from)) end;
  r_to := case when upper(p_to) = 'BRL' then 1 else latest_brl_rate(upper(p_to)) end;
  if coalesce(r_from, 0) <= 0 or coalesce(r_to, 0) <= 0 then
    return null;
  end if;
  return round(p_amount * r_from / r_to, 2);
end;
$$;

-- payments: record the shortfall on the customer (only the part not recorded yet)
create or replace function payments_record_shortfall()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  cust uuid;
  short numeric;
  delta numeric;
  cur text;
  conv numeric;
begin
  if new.status <> 'confirmed' or new.method_code <> 'bank_transfer' or new.received_amount is null then
    return null;
  end if;
  short := greatest(0, round(new.amount - new.received_amount, 2));
  delta := short - coalesce(new.shortfall_recorded, 0);
  if abs(delta) < 0.01 then
    return null;
  end if;
  select customer_id into cust from orders where id = new.order_id;
  if cust is null then
    return null;
  end if;
  select coalesce(carryover_currency, new.currency) into cur from customers where id = cust;
  conv := convert_amount(delta, new.currency, cur);
  if conv is null then
    cur := new.currency;
    conv := delta;
  end if;
  update customers
     set carryover_amount = greatest(0, round(case when coalesce(carryover_currency, cur) = cur then carryover_amount else 0 end + conv, 2)),
         carryover_currency = cur
   where id = cust;
  update payments set shortfall_recorded = short where id = new.id;
  insert into order_events (order_id, event_type, summary)
  values (new.order_id, 'payment_shortfall',
          'Recebido a menor (SHA/BEN): ' || short || ' ' || new.currency || ' — somado ao próximo pedido do cliente');
  return null;
end;
$$;

drop trigger if exists payments_record_shortfall on payments;
create trigger payments_record_shortfall
  after insert or update of status, received_amount on payments
  for each row execute function payments_record_shortfall();

-- orders: a new order carries the customer's open difference into "other charges"
create or replace function orders_carry_shortfall()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  c customers;
  conv numeric;
begin
  if tg_op = 'INSERT' then
    select * into c from customers where id = new.customer_id;
    if c.id is not null and c.carryover_amount > 0 then
      conv := convert_amount(c.carryover_amount, coalesce(c.carryover_currency, new.currency), new.currency);
      if conv is not null and conv > 0 then
        new.prior_shortfall_amount := conv;
        new.other_charges_amount := coalesce(new.other_charges_amount, 0) + conv;
        update customers set carryover_amount = 0 where id = c.id;
      end if;
    end if;
  elsif new.status = 'canceled' and old.status is distinct from 'canceled' and new.prior_shortfall_amount > 0
        and not exists (select 1 from payments p where p.order_id = new.id and p.status = 'confirmed') then
    -- canceled before payment: the difference goes back to the customer
    select * into c from customers where id = new.customer_id;
    conv := convert_amount(new.prior_shortfall_amount, new.currency, coalesce(c.carryover_currency, new.currency));
    update customers
       set carryover_amount = carryover_amount + coalesce(conv, new.prior_shortfall_amount),
           carryover_currency = coalesce(carryover_currency, new.currency)
     where id = new.customer_id;
    new.other_charges_amount := greatest(0, new.other_charges_amount - new.prior_shortfall_amount);
    new.prior_shortfall_amount := 0;
  end if;
  return new;
end;
$$;

drop trigger if exists orders_carry_shortfall on orders;
create trigger orders_carry_shortfall
  before insert or update of status on orders
  for each row execute function orders_carry_shortfall();
