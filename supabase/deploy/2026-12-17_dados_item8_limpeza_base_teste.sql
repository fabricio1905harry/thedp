-- =====================================================================
-- Item 8 + 43 (relatório 15/12): limpar a base de teste antes do lançamento
-- e fazer a 1ª invoice real sair como INV-<ano>-0001.
--
-- COMO USAR (SQL Editor do Supabase):
--   1) Preencha as duas listas do PASSO 1 com o que a TDP aprovou apagar:
--      - pedidos de teste (número do pedido), ex.: TD-457642 (item 43);
--      - contas de teste (e-mail). Contas de equipe NUNCA são apagadas aqui.
--   2) Rode só o PASSO 1 + PASSO 2 (prévia) e confira a lista.
--   3) Rode o PASSO 3 (transação). Se algo sair diferente do esperado,
--      troque o COMMIT por ROLLBACK.
-- Pedidos de contas de teste entram na limpeza sozinhos.
-- =====================================================================

-- ---------- PASSO 1: listas aprovadas pela TDP ----------
drop table if exists _cleanup_orders;
drop table if exists _cleanup_emails;
create temp table _cleanup_orders (order_number text primary key);
create temp table _cleanup_emails (email text primary key);

insert into _cleanup_orders values
  ('TD-457642');            -- item 43: 0 peças e total US$ 209
  -- ,('TD-000000')         -- outros pedidos de teste

insert into _cleanup_emails values
  ('teste@exemplo.com');    -- troque pela lista aprovada
  -- ,('outro.teste@exemplo.com')

-- ---------- PASSO 2: prévia ----------
select 'conta' as tipo, c.email, c.name, c.role, c.status
  from customers c join _cleanup_emails e on lower(e.email) = lower(c.email)
 where c.role = 'customer';

select 'pedido' as tipo, o.order_number, o.status, o.currency, o.total, c.email
  from orders o
  left join customers c on c.id = o.customer_id
 where o.order_number in (select order_number from _cleanup_orders)
    or (c.role = 'customer' and lower(c.email) in (select lower(email) from _cleanup_emails))
 order by o.created_at;

select 'invoice' as tipo, i.number, o.order_number
  from invoices i join orders o on o.id = i.order_id
 where o.order_number in (select order_number from _cleanup_orders)
    or o.customer_id in (select c.id from customers c where c.role = 'customer' and lower(c.email) in (select lower(email) from _cleanup_emails));

select 'invoices que ficam' as tipo, count(*) from invoices;

-- ---------- PASSO 3: limpeza ----------
begin;

create temp table _del_orders on commit drop as
select o.id
  from orders o
  left join customers c on c.id = o.customer_id
 where o.order_number in (select order_number from _cleanup_orders)
    or (c.role = 'customer' and lower(c.email) in (select lower(email) from _cleanup_emails));

create temp table _del_customers on commit drop as
select c.id from customers c
 where c.role = 'customer' and lower(c.email) in (select lower(email) from _cleanup_emails);

-- pendências do Action Center que apontam para o que sai
delete from action_items where reference_id in (select id from _del_orders) or reference_id in (select id from _del_customers);

-- filhos com "restrict"
delete from invoices where order_id in (select id from _del_orders);
delete from payments where order_id in (select id from _del_orders);
-- referências opcionais
update contact_messages set order_id = null where order_id in (select id from _del_orders);
update notification_log set order_id = null where order_id in (select id from _del_orders);
update carts set order_id = null where order_id in (select id from _del_orders);
update lost_sales set recovered_order_id = null where recovered_order_id in (select id from _del_orders);
-- itens, envios, eventos etc. saem em cascata
delete from orders where id in (select id from _del_orders);

-- contas de teste (auth apaga o cadastro, endereços, carrinhos, favoritos em cascata)
delete from email_outbox where lower(to_email) in (select lower(email) from _cleanup_emails);
update notification_log set customer_id = null where customer_id in (select id from _del_customers);
update contact_messages set customer_id = null where customer_id in (select id from _del_customers);
update lost_sales set customer_id = null where customer_id in (select id from _del_customers);
delete from customers where id in (select id from _del_customers);
delete from auth.users where id in (select id from _del_customers);

-- 1ª invoice real = INV-<ano>-0001: zera a numeração se não sobrou invoice
delete from invoice_counters where not exists (select 1 from invoices);

select 'pedidos que ficam' as tipo, count(*) from orders;
select 'invoices que ficam' as tipo, count(*) from invoices;
select 'contas de cliente que ficam' as tipo, count(*) from customers where role = 'customer';

commit;
