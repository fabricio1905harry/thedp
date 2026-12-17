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
