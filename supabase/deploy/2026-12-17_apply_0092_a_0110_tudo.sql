-- TDP · migrações 0092 a 0110 numa execução só (17/12/2026).
-- Cole tudo no Supabase → SQL Editor e clique em Run. Pode rodar de novo sem problema (cada parte é idempotente).
-- Se der erro, nada a partir da parte com erro é aplicado: me mande a mensagem.


-- ====================================================================
-- 2026-11-14_apply_0092.sql
-- ====================================================================
-- ---------------------------------------------------------------------
-- 0092: products.url / products.imagens were added by hand for an n8n
-- Supabase node. `url` is NOT NULL, so the import endpoint
-- (/api/ingest/product, which uses source_url and images) could not
-- insert products. The system keeps using source_url / images; url is
-- kept, but optional, and old values are copied over.
-- Idempotent / rerun-safe.
-- ---------------------------------------------------------------------
do $$
begin
  if exists (select 1 from information_schema.columns
              where table_schema = 'public' and table_name = 'products' and column_name = 'url') then
    alter table products alter column url drop not null;
    update products set source_url = url
     where coalesce(trim(source_url), '') = '' and coalesce(trim(url), '') <> '';
  end if;
end $$;


-- ====================================================================
-- 2026-11-26_apply_0093.sql
-- ====================================================================
-- ---------------------------------------------------------------------
-- 0093: Action Center items of deleted products
-- Deleting products left their Action Center items open ("Produtos para
-- revisar", "Dados de envio necessários", margem, categoria…); clicking them
-- opened /admin/produtos/<id> of a product that no longer exists (404).
-- * one-time: resolve the open items whose product does not exist anymore
-- * from now on: deleting a product resolves its open items
-- Idempotent / rerun-safe.
-- ---------------------------------------------------------------------
update action_items a
   set status = 'resolved', resolution = 'auto', resolved_at = now(), updated_at = now()
 where a.status = 'open'
   and a.reference_type = 'product'
   and a.reference_id is not null
   and not exists (select 1 from products p where p.id = a.reference_id);

create or replace function products_resolve_actions_on_delete()
returns trigger
language plpgsql
security definer set search_path = public
as $$
begin
  update action_items
     set status = 'resolved', resolution = 'auto', resolved_at = now(), updated_at = now()
   where status = 'open' and reference_type = 'product' and reference_id = old.id;
  return old;
end;
$$;

drop trigger if exists products_resolve_actions_on_delete on products;
create trigger products_resolve_actions_on_delete
  after delete on products
  for each row execute function products_resolve_actions_on_delete();


-- ====================================================================
-- 2026-12-17_apply_0094.sql
-- ====================================================================
-- 0094 — Item 3 (relatório 15/12): produto sem tamanho com estoque não pode ser publicado.
--
-- A trava de publicação (0024) já exige 1 imagem APROVADA como capa. Agora
-- também exige pelo menos 1 variante com tamanho preenchido e estoque > 0.
-- Vale para qualquer caminho (Admin, em massa, importação), porque fica no banco.

create or replace function guard_product_publish()
returns trigger
language plpgsql
as $$
begin
  if new.status = 'published' and (tg_op = 'INSERT' or old.status is distinct from 'published') then
    if not exists (
      select 1 from product_images
      where product_id = new.id and review_status = 'approved' and is_cover
    ) then
      raise exception 'PUBLISH_REQUIRES_COVER: product % needs at least 1 APPROVED image set as MAIN IMAGE/COVER before publishing', new.slug
        using errcode = 'check_violation';
    end if;
    if not exists (
      select 1 from variants
      where product_id = new.id and coalesce(trim(size), '') <> '' and stock > 0
    ) then
      raise exception 'PUBLISH_REQUIRES_SIZE: product % needs at least 1 size with stock before publishing', new.slug
        using errcode = 'check_violation';
    end if;
  end if;
  return new;
end;
$$;


-- ====================================================================
-- 2026-12-17_apply_0095.sql
-- ====================================================================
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


-- ====================================================================
-- 2026-12-17_apply_0096.sql
-- ====================================================================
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


-- ====================================================================
-- 2026-12-17_apply_0097.sql
-- ====================================================================
-- 0097 — Item 11 (relatório 15/12): no cadastro, a caixinha obrigatória
-- "Aceito os Termos de uso, os Termos de atacado e a Política de privacidade"
-- grava a data do aceite em customers.terms_accepted_at.
-- Item 6: o cadastro de atacado dispara o e-mail "cadastro recebido".
-- Pode rodar de novo.

alter table customers add column if not exists terms_accepted_at timestamptz;

CREATE OR REPLACE FUNCTION public.handle_new_customer()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  m jsonb := coalesce(new.raw_user_meta_data, '{}'::jsonb);
  c text := nullif(upper(left(coalesce(m ->> 'country', ''), 2)), '');
  ctype text := coalesce(m ->> 'customer_type', 'individual');
begin
  insert into public.customers (
    id, email, name, locale, customer_type, company_name, tax_id,
    company_address, delivery_address, website, instagram, phone, business_type,
    has_physical_store, store_count, brands_carried, application_message,
    referral_code, applicant_confirmed, country, channel, terms_accepted_at
  ) values (
    new.id,
    new.email,
    m ->> 'name',
    coalesce(m ->> 'locale', 'pt'),
    ctype,
    m ->> 'company_name',
    m ->> 'tax_id',
    m ->> 'company_address',
    m ->> 'delivery_address',
    m ->> 'website',
    m ->> 'instagram',
    m ->> 'phone',
    m ->> 'business_type',
    case when m ->> 'has_physical_store' in ('true', 'false') then (m ->> 'has_physical_store')::boolean end,
    case when (m ->> 'store_count') ~ '^[0-9]+$' then (m ->> 'store_count')::integer end,
    m ->> 'brands_carried',
    m ->> 'application_message',
    m ->> 'referral_code',
    coalesce((m ->> 'applicant_confirmed')::boolean, false),
    c,
    case when ctype = 'business' and c is not null
         then case when c = 'BR' then 'br_b2b' else 'intl_b2b' end end,
    case when coalesce(m ->> 'terms_accepted', '') = 'true' then now() end
  );
  -- item 6: "application received" e-mail for wholesale signups (never blocks the signup)
  if ctype = 'business' then
    begin
      perform queue_notification('wholesale_application_received', new.id, null,
        jsonb_build_object('store_name', coalesce(m ->> 'company_name', '')),
        'wholesale_application_received:' || new.id);
    exception when others then
      null;
    end;
  end if;
  return new;
end;
$function$;


-- ====================================================================
-- 2026-12-17_apply_0098.sql
-- ====================================================================
-- 0098 — Item 21 (relatório 15/12): cartão (Stripe, em modo teste) desligado
-- em todos os canais até a Stripe estar no CNPJ da TDP com as chaves reais.
-- Para religar: Admin › Pagamentos (forma de pagamento "Card / Stripe").
-- Pode rodar de novo.

update payment_methods set active = false where code = 'stripe_card';
update payment_method_rules set enabled = false, updated_at = now() where method_code = 'stripe_card' and enabled;


-- ====================================================================
-- 2026-12-17_apply_0099.sql
-- ====================================================================
-- 0099 · Item 6 (relatório 15/12): e-mails com dados completos.
-- queue_notification passa a incluir store_name (nome da loja do cliente) no
-- payload, e orders_notify inclui subtotal, frete, modo de impostos e incoterm,
-- para que os e-mails de pedido mostrem frete e a frase DAP (impostos na entrega).

CREATE OR REPLACE FUNCTION public.queue_notification(p_event text, p_customer_id uuid, p_order_id uuid DEFAULT NULL::uuid, p_payload jsonb DEFAULT '{}'::jsonb, p_dedupe text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  c customers;
  loc text;
  order_loc text;
  payload jsonb;
  outbox_id uuid;
  ch text;
begin
  select * into c from customers where id = p_customer_id;
  if c.id is null or coalesce(c.email, '') = '' then
    return;
  end if;
  loc := case when c.locale in ('es', 'pt') then c.locale else 'en' end;
  if p_order_id is not null then
    select communication_locale into order_loc from orders where id = p_order_id;
    if order_loc in ('en', 'es', 'pt') then
      loc := order_loc;
    end if;
  end if;
  payload := coalesce(p_payload, '{}'::jsonb) || jsonb_build_object(
    'buyer_name', coalesce(nullif(c.name, ''), nullif(c.company_name, ''), ''),
    'customer_id', c.id
  );
  if coalesce(payload->>'store_name', '') = '' then
    payload := payload || jsonb_build_object(
      'store_name', coalesce(nullif(c.company_name, ''), nullif(c.name, ''), '')
    );
  end if;
  if p_order_id is not null then
    payload := payload || jsonb_build_object('order_id', p_order_id)
      || coalesce((select jsonb_build_object('order_number', o.order_number) from orders o where o.id = p_order_id), '{}'::jsonb);
  end if;

  if p_dedupe is not null and exists (select 1 from notification_log where dedupe_key = p_dedupe) then
    return;
  end if;

  insert into email_outbox (to_email, template, locale, payload)
  values (c.email, p_event, loc, payload)
  returning id into outbox_id;

  insert into notification_log (event, channel, locale, to_address, customer_id, order_id, payload, email_outbox_id, dedupe_key)
  values (p_event, 'email', loc, c.email, c.id, p_order_id, payload, outbox_id, p_dedupe)
  on conflict do nothing;

  if coalesce(c.phone, '') <> '' then
    foreach ch in array array['whatsapp', 'sms'] loop
      if exists (select 1 from notification_templates t where t.event = p_event and t.channel = ch and t.locale in (loc, 'en')) then
        insert into notification_log (event, channel, locale, to_address, customer_id, order_id, payload, dedupe_key)
        values (p_event, ch, loc, c.phone, c.id, p_order_id, payload,
                case when p_dedupe is null then null else p_dedupe || ':' || ch end)
        on conflict do nothing;
      end if;
    end loop;
  end if;
end;
$function$;

CREATE OR REPLACE FUNCTION public.orders_notify()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  base jsonb;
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
    perform queue_notification('stock_confirmed', new.customer_id, new.id, base);
  elsif new.status = 'reserved' then
    perform queue_notification('reserve_confirmed', new.customer_id, new.id, base);
  end if;
  return null;
end;
$function$;


-- ====================================================================
-- 2026-12-17_apply_0100.sql
-- ====================================================================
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


-- ====================================================================
-- 2026-12-17_apply_0101.sql
-- ====================================================================
-- 0101 · Item 48 d/e (relatório 15/12)
-- d) Tamanho que o sistema não sabe ligar: pendência "SIZE MAPPING REVIEW REQUIRED"
--    no Action Center; o site esconde esse tamanho do cliente até alguém ligar
--    o tamanho (ou um apelido) em Admin › Tamanhos. BR 40 = M / US 6 e
--    BR 42 = L / US 8 (tabela da pág. 116).
-- e) Embalagens: Caixa 7 (até 12 vestidos ou 20 kg) e Caixa 8 (até 20 vestidos
--    ou 25 kg), medidas reais dos embarques. Caixas menores ficam desligadas
--    até um teste físico. Tudo editável em Admin › Embalagens.

update size_chart set letter = 'M', size_us = '6' where size_br = '40';
update size_chart set letter = 'L', size_us = '8' where size_br = '42';

create or replace function refresh_size_mapping_action()
returns integer
language plpgsql
security definer set search_path = public
as $$
declare
  n integer;
  sample text;
begin
  select count(*), string_agg(sz, ', ' order by sz)
    into n, sample
    from (
      select distinct trim(v.size) as sz
        from variants v
        join products p on p.id = v.product_id and p.status <> 'archived'
       where coalesce(trim(v.size), '') <> ''
         and not exists (
           select 1 from size_chart s
            where lower(s.size_br) = lower(trim(v.size))
               or lower(coalesce(s.letter, '')) = lower(trim(v.size))
               or exists (select 1 from unnest(s.aliases) a where lower(a) = lower(trim(v.size)))
         )
       limit 50
    ) x;
  if n > 0 then
    perform raise_action(
      'size_mapping_review', 'size_mapping_review',
      'SIZE MAPPING REVIEW REQUIRED — ' || n || ' tamanho(s) do fornecedor sem par na tabela (escondidos do cliente até revisar em Admin › Tamanhos): ' || left(sample, 120),
      null, null, null, null, null, null, n, '/admin/tamanhos'
    );
  else
    perform resolve_action('size_mapping_review');
  end if;
  return n;
end;
$$;

select refresh_size_mapping_action();

-- e) boxes
insert into packaging_types (code, name, length_cm, width_cm, height_cm, empty_weight_kg, max_weight_kg, active)
values ('DHL_BOX_7', 'DHL Caixa 7', 48.1, 40.4, 38.9, 0, 20, true)
on conflict (code) do update set
  name = excluded.name, length_cm = excluded.length_cm, width_cm = excluded.width_cm,
  height_cm = excluded.height_cm, empty_weight_kg = excluded.empty_weight_kg,
  max_weight_kg = excluded.max_weight_kg, active = true;

update packaging_types
   set name = 'DHL Caixa 8', length_cm = 54.1, width_cm = 44.4, height_cm = 40.9,
       empty_weight_kg = 0, max_weight_kg = 25, active = true
 where code = 'DHL_BOX_8';

-- smaller boxes (2 to 6) only after a physical test
update packaging_types set active = false where code not in ('DHL_BOX_7', 'DHL_BOX_8');

-- capacity rules for dresses: Caixa 7 up to 12, Caixa 8 up to 20 (weight limit applies too)
update packaging_capacity_rules set active = false
 where lower(category) in ('vestidos', 'dresses')
   and packaging_type_id in (select id from packaging_types where code not in ('DHL_BOX_7', 'DHL_BOX_8'));

delete from packaging_capacity_rules
 where lower(category) in ('vestidos', 'dresses')
   and packaging_type_id in (select id from packaging_types where code in ('DHL_BOX_7', 'DHL_BOX_8'));

insert into packaging_capacity_rules (packaging_type_id, category, min_quantity, max_quantity, active)
select id, 'Vestidos', 1, case code when 'DHL_BOX_7' then 12 else 20 end, true
  from packaging_types where code in ('DHL_BOX_7', 'DHL_BOX_8');


-- ====================================================================
-- 2026-12-17_apply_0102.sql
-- ====================================================================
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


-- ====================================================================
-- 2026-12-17_apply_0103.sql
-- ====================================================================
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


-- ====================================================================
-- 2026-12-17_apply_0104.sql
-- ====================================================================
-- 0104 · Item 17 (relatório 15/12): fila de NCM que se atualiza sozinha.
-- Antes, todo produto com algum dado herdado da categoria ficava "pendente",
-- mesmo com NCM, HS, peso e medidas preenchidos. Agora fica na fila só o
-- produto que ainda não tem algum desses dados, e ele sai sozinho quando passa
-- a ter (digitado, por regra de composição ou pela categoria).

CREATE OR REPLACE FUNCTION public.products_inherit_shipping()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  cat category_shipping_defaults;
  par category_shipping_defaults;
  sup category_supplier_defaults;
  r hs_rules;
  m hs_codes_master;
  inherited text[] := coalesce(new.shipping_inherited, '{}');
  catkey text := tdp_category_key(new.category);
  ckey text := tdp_composition_key(new.composition);
  refresh boolean;
  v_ncm text; v_hs text; v_w integer; v_d jsonb;
  ncm_rule boolean := false; hs_rule boolean := false; w_rule boolean := false; d_rule boolean := false;
  empty_d boolean;
begin
  refresh := tg_op = 'INSERT'
    or new.category is distinct from old.category
    or new.connector_id is distinct from old.connector_id
    or new.composition is distinct from old.composition
    or coalesce(current_setting('tdp.reapply_category', true), '') = 'on';

  -- a value edited by hand is no longer inherited
  if tg_op = 'UPDATE' then
    if new.ncm is distinct from old.ncm then inherited := array_remove(inherited, 'ncm'); end if;
    if new.hs_code is distinct from old.hs_code then inherited := array_remove(inherited, 'hs_code'); end if;
    if new.weight_g is distinct from old.weight_g then inherited := array_remove(inherited, 'weight_g'); end if;
    if new.dims_cm is distinct from old.dims_cm then inherited := array_remove(inherited, 'dims_cm'); end if;
  end if;
  inherited := array_remove(inherited, 'composition');

  if catkey <> '' then
    select * into cat from category_shipping_defaults where tdp_category_key(category) = catkey limit 1;
    if cat.category is not null and cat.parent_category is not null then
      select * into par from category_shipping_defaults where category = cat.parent_category;
    end if;
    if new.connector_id is not null then
      select * into sup from category_supplier_defaults s where s.connector_id = new.connector_id and tdp_category_key(s.category) = catkey limit 1;
    end if;
    if ckey is not null then
      select * into r from hs_rules where category_key = catkey and composition_key = ckey and active;
    end if;
  end if;

  -- candidate values
  if r.id is not null and regexp_replace(coalesce(r.hs_code, ''), '\D', '', 'g') ~ '^\d{8}$' then
    v_ncm := regexp_replace(r.hs_code, '\D', '', 'g'); ncm_rule := true;
  else
    v_ncm := coalesce(nullif(cat.ncm, ''), nullif(par.ncm, ''));
  end if;
  if r.id is not null and r.hs_code is not null then
    v_hs := r.hs_code; hs_rule := true;
  else
    v_hs := coalesce(nullif(cat.hs_code, ''), nullif(left(cat.ncm, 6), ''), nullif(par.hs_code, ''), nullif(left(par.ncm, 6), ''));
  end if;
  select * into m from hs_codes_master where code = coalesce(nullif(trim(new.hs_code), ''), v_hs);
  if sup.weight_g is not null then v_w := sup.weight_g;
  elsif r.id is not null and r.weight_g is not null then v_w := r.weight_g; w_rule := true;
  else v_w := coalesce(cat.weight_g, par.weight_g, m.default_weight_g);
  end if;
  if sup.dims_cm is not null and sup.dims_cm <> '{}'::jsonb then v_d := sup.dims_cm;
  elsif r.id is not null and r.dims_cm is not null and r.dims_cm <> '{}'::jsonb then v_d := r.dims_cm; d_rule := true;
  else
    v_d := case
      when cat.dims_cm is not null and cat.dims_cm <> '{}'::jsonb then cat.dims_cm
      when par.dims_cm is not null and par.dims_cm <> '{}'::jsonb then par.dims_cm
      when m.default_dims_cm is not null and m.default_dims_cm <> '{}'::jsonb then m.default_dims_cm
    end;
  end if;

  -- NCM
  if coalesce(trim(new.ncm), '') = '' or (refresh and 'ncm' = any(inherited)) then
    new.ncm := v_ncm;
    inherited := array_remove(inherited, 'ncm');
    if v_ncm is not null and not ncm_rule then inherited := array_append(inherited, 'ncm'); end if;
  end if;
  -- HS
  if coalesce(trim(new.hs_code), '') = '' or (refresh and 'hs_code' = any(inherited)) then
    new.hs_code := v_hs;
    inherited := array_remove(inherited, 'hs_code');
    if v_hs is not null and not hs_rule then inherited := array_append(inherited, 'hs_code'); end if;
  end if;
  -- weight
  if new.weight_g is null or (refresh and 'weight_g' = any(inherited)) then
    new.weight_g := v_w;
    inherited := array_remove(inherited, 'weight_g');
    if v_w is not null and not w_rule then inherited := array_append(inherited, 'weight_g'); end if;
  end if;
  -- dimensions
  -- the Admin form used to save empty dimensions as {"length": null, ...}: that is empty too
  empty_d := new.dims_cm is null or jsonb_typeof(new.dims_cm) <> 'object'
    or coalesce(nullif(new.dims_cm ->> 'length', ''), '0')::numeric <= 0;
  if empty_d or (refresh and 'dims_cm' = any(inherited)) then
    new.dims_cm := v_d;
    inherited := array_remove(inherited, 'dims_cm');
    if v_d is not null and not d_rule then inherited := array_append(inherited, 'dims_cm'); end if;
  end if;

  -- new composition: there is no rule for this category + composition yet
  if catkey <> '' and ckey is not null and r.id is null and cardinality(inherited) > 0 then
    inherited := array_append(inherited, 'composition');
  end if;

  new.shipping_inherited := inherited;
  -- item 17: the NCM queue lists only products that still MISS data; a product that has NCM, HS,
  -- weight and dimensions (typed, from a rule or from its category) leaves the queue by itself
  new.hs_review_status := case
    when coalesce(trim(new.ncm), '') = '' or coalesce(trim(new.hs_code), '') = '' or new.weight_g is null
      or new.dims_cm is null or jsonb_typeof(new.dims_cm) <> 'object'
      or coalesce(nullif(new.dims_cm ->> 'length', ''), '0')::numeric <= 0
    then 'needs_review' else 'ok' end;
  return new;
end;
$function$;

-- re-evaluate every product now
update products set shipping_inherited = shipping_inherited;


-- ====================================================================
-- 2026-12-17_apply_0105.sql
-- ====================================================================
-- 0105 · Item 26 (relatório 15/12): guia de tamanhos com as polegadas da
-- pág. 116 da apresentação TDP EXP (digitadas no Admin › Tamanhos, sem
-- conversão automática quando preenchidas) e com a letra BR (PP, P, M, G, GG).

alter table size_chart
  add column if not exists letter_br text,
  add column if not exists bust_in text,
  add column if not exists waist_in text,
  add column if not exists hip_in text;

-- BR letter from the aliases the table already has (PP / P / G / GG…), M stays M
update size_chart s
   set letter_br = coalesce(
         (select a from unnest(s.aliases) a where a ~ '^[A-Za-z]+$' order by length(a) limit 1),
         s.letter)
 where letter_br is null;


-- ====================================================================
-- 2026-12-17_apply_0106.sql
-- ====================================================================
-- Item 29 (relatório 15-12): um único câmbio valendo em todo o sistema.
-- Antes: "Fixo" (pricing_rules.usd_rate/eur_rate, 5,60) e "Automático" (última linha de fx_rates, 5,70)
-- conviviam — a precificação usava o fixo e pagamentos/taxa bancária/conversões o automático.
-- Agora: Fixo, com atualização automática semanal.
--   * Toda nova cotação em fx_rates (automática ou digitada em Admin › Câmbio) passa a ser o câmbio fixo
--     em pricing_rules (modo manual) — e editar o câmbio em Admin › Precificação grava a mesma cotação
--     em fx_rates. Os dois lados ficam sempre iguais; latest_brl_rate() e a precificação usam o mesmo número.
--   * A atualização automática passa a ser semanal (app_settings.fx_auto.frequency = 'weekly').

create or replace function fx_rates_sync_pricing()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.base <> 'BRL' or new.quote not in ('USD', 'EUR') or new.rate <= 0 then
    return null;
  end if;
  if new.quote = 'USD' then
    update pricing_rules set usd_rate = round(new.rate, 4), updated_at = now()
     where id = 1 and fx_mode = 'manual' and usd_rate is distinct from round(new.rate, 4);
  else
    update pricing_rules set eur_rate = round(new.rate, 4), updated_at = now()
     where id = 1 and fx_mode = 'manual' and eur_rate is distinct from round(new.rate, 4);
  end if;
  return null;
end;
$$;

drop trigger if exists fx_rates_sync_pricing on fx_rates;
create trigger fx_rates_sync_pricing after insert on fx_rates
  for each row execute function fx_rates_sync_pricing();

create or replace function pricing_rules_sync_fx()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.fx_mode <> 'manual' then
    return null;
  end if;
  if new.usd_rate > 0 and new.usd_rate is distinct from round(coalesce(latest_brl_rate('USD'), 0), 4) then
    insert into fx_rates (base, quote, rate, source, provider, updated_by, fetched_at)
    values ('BRL', 'USD', new.usd_rate, 'manual', 'pricing_rules', new.updated_by, clock_timestamp());
  end if;
  if new.eur_rate > 0 and new.eur_rate is distinct from round(coalesce(latest_brl_rate('EUR'), 0), 4) then
    insert into fx_rates (base, quote, rate, source, provider, updated_by, fetched_at)
    values ('BRL', 'EUR', new.eur_rate, 'manual', 'pricing_rules', new.updated_by, clock_timestamp());
  end if;
  return null;
end;
$$;

drop trigger if exists pricing_rules_sync_fx on pricing_rules;
create trigger pricing_rules_sync_fx after insert or update of usd_rate, eur_rate, fx_mode on pricing_rules
  for each row execute function pricing_rules_sync_fx();

-- Alinha hoje: o câmbio fixo vale (vira a última cotação de fx_rates).
insert into fx_rates (base, quote, rate, source, provider)
select 'BRL', q.quote, q.rate, 'manual', 'pricing_rules'
  from pricing_rules p
  cross join lateral (values ('USD', p.usd_rate), ('EUR', p.eur_rate)) as q(quote, rate)
 where p.id = 1 and p.fx_mode = 'manual' and q.rate > 0
   and q.rate is distinct from round(coalesce(latest_brl_rate(q.quote), 0), 4);

-- Atualização automática semanal.
update app_settings
   set value = jsonb_set(coalesce(value, '{}'::jsonb), '{frequency}', '"weekly"')
 where key = 'fx_auto';


-- ====================================================================
-- 2026-12-17_apply_0107.sql
-- ====================================================================
-- Item 45: "Shop the look" aparecia em inglês na Home em português (título salvo no CMS).
update cms_blocks
   set content = jsonb_set(content, '{title,pt}', '"Compre o look"'), updated_at = now()
 where scope = 'home' and block_key = 'featured_lookbooks'
   and jsonb_typeof(content->'title') = 'object'
   and lower(trim(content->'title'->>'pt')) = 'shop the look';
update cms_blocks
   set content = jsonb_set(content, '{title,es}', '"Compra el look"'), updated_at = now()
 where scope = 'home' and block_key = 'featured_lookbooks'
   and jsonb_typeof(content->'title') = 'object'
   and lower(trim(content->'title'->>'es')) = 'shop the look';


-- ====================================================================
-- 2026-12-17_apply_0108.sql
-- ====================================================================
-- Item 57 (relatório 15-12): meta de margem com alerta.
-- Antes a meta do alerta era a própria margem de precificação, então um produto com preço calculado pela regra
-- nunca ficava "abaixo da meta". Agora há uma META separada (definida pelo Afonso):
--   * pricing_rules.margin_goal_pct  — meta global (vazio = usa a margem desejada da precificação, como antes)
--   * category_pricing.margin_goal_pct — meta por categoria (vazio = meta global)
-- tdp_product_margin() compara a margem real (USD e EUR) com essa meta; o produto abaixo dela entra no
-- Action Center ("Margem abaixo da meta"). Mudar uma meta reavalia o alerta de todos os produtos na hora.

alter table pricing_rules add column if not exists margin_goal_pct numeric(6,2)
  check (margin_goal_pct is null or (margin_goal_pct >= 0 and margin_goal_pct < 95));
alter table category_pricing add column if not exists margin_goal_pct numeric(6,2)
  check (margin_goal_pct is null or (margin_goal_pct >= 0 and margin_goal_pct < 95));

CREATE OR REPLACE FUNCTION public.tdp_product_margin(p_product uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  p products;
  r pricing_rules;
  fixed numeric;
  cost numeric;
  other_pct numeric;
  target numeric;
  cat_margin numeric;
  cat_goal numeric;
  goal numeric;
  usd_rate numeric;
  eur_rate numeric;
  m_usd numeric;
  m_eur numeric;
  worst numeric;
begin
  select * into p from products where id = p_product;
  select * into r from pricing_rules where id = 1;
  if p.id is null or r is null then return null; end if;

  select coalesce(sum(nullif(e ->> 'amount', '')::numeric), 0) into fixed from jsonb_array_elements(r.fixed_costs) e;
  cost := coalesce(p.original_price, 0) + fixed + coalesce(p.extra_cost_brl, 0);
  other_pct := coalesce(p.commission_pct_override, r.commission_pct) + r.icms_pct + r.pis_cofins_pct + r.card_fee_pct;
  select cp.margin_pct, cp.margin_goal_pct into cat_margin, cat_goal from category_pricing cp where cp.category = p.category;
  target := coalesce(p.margin_pct_override, cat_margin, r.margin_pct);
  -- item 57: the alert goal (category goal → global goal → the pricing margin itself)
  goal := coalesce(cat_goal, r.margin_goal_pct, target);

  if r.fx_mode = 'auto' then
    select f.rate into usd_rate from fx_rates f where f.base = 'BRL' and f.quote = 'USD' order by f.fetched_at desc limit 1;
    select f.rate into eur_rate from fx_rates f where f.base = 'BRL' and f.quote = 'EUR' order by f.fetched_at desc limit 1;
  end if;
  usd_rate := coalesce(nullif(usd_rate, 0), r.usd_rate);
  eur_rate := coalesce(nullif(eur_rate, 0), r.eur_rate);

  if p.price_usd > 0 and cost > 0 then
    m_usd := ((p.price_usd * usd_rate) * (1 - other_pct / 100) - cost) / (p.price_usd * usd_rate) * 100;
  end if;
  if p.price_eur > 0 and cost > 0 then
    m_eur := ((p.price_eur * eur_rate) * (1 - other_pct / 100) - cost) / (p.price_eur * eur_rate) * 100;
  end if;
  worst := least(coalesce(m_usd, m_eur), coalesce(m_eur, m_usd));

  return jsonb_build_object(
    'cost_brl', round(cost, 2),
    'fixed_brl', round(fixed, 2),
    'usd_rate', usd_rate,
    'eur_rate', eur_rate,
    'margin_usd', round(m_usd, 1),
    'margin_eur', round(m_eur, 1),
    'target', goal,
    'pricing_margin', target,
    'status', case when worst is null then 'NO_PRICE' when worst < goal - 0.05 then 'MARGIN_BELOW_TARGET' else 'OK' end
  );
end;
$function$;

create or replace function recheck_margin_alerts(p_category text default null)
returns integer language plpgsql security definer set search_path = public as $$
declare
  pr record;
  info jsonb;
  worst numeric;
  n integer := 0;
begin
  for pr in
    select id, slug, title, price_brl from products
     where status <> 'archived' and coalesce(price_brl, 0) > 0
       and (p_category is null or category = p_category)
  loop
    info := tdp_product_margin(pr.id);
    if info is not null and info ->> 'status' = 'MARGIN_BELOW_TARGET' then
      worst := least(coalesce((info ->> 'margin_usd')::numeric, 999), coalesce((info ->> 'margin_eur')::numeric, 999));
      perform raise_action('margin_below_target', 'margin_below_target:' || pr.id,
        'Margin ' || worst || '% (target ' || (info ->> 'target') || '%)', 'product', pr.id, pr.slug,
        pr.title, pr.price_brl, 'BRL', 1, '/admin/produtos/' || pr.id);
      n := n + 1;
    else
      perform resolve_action('margin_below_target:' || pr.id);
    end if;
  end loop;
  return n;
end;
$$;
grant execute on function recheck_margin_alerts(text) to service_role;

create or replace function margin_goal_changed()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_table_name = 'pricing_rules' then
    perform recheck_margin_alerts(null);
  elsif tg_op = 'DELETE' then
    perform recheck_margin_alerts(old.category);
  else
    perform recheck_margin_alerts(new.category);
  end if;
  return null;
end;
$$;

drop trigger if exists pricing_rules_margin_goal on pricing_rules;
create trigger pricing_rules_margin_goal after update of margin_goal_pct on pricing_rules
  for each row when (old.margin_goal_pct is distinct from new.margin_goal_pct)
  execute function margin_goal_changed();

drop trigger if exists category_pricing_margin_goal on category_pricing;
create trigger category_pricing_margin_goal after insert or update of margin_goal_pct or delete on category_pricing
  for each row execute function margin_goal_changed();


-- ====================================================================
-- 2026-12-17_apply_0109.sql
-- ====================================================================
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


-- ====================================================================
-- 2026-12-17_apply_0110.sql
-- ====================================================================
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

