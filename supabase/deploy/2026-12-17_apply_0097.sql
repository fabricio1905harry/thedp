-- 0097 — Item 11 (relatório 15/12): no cadastro, a caixinha obrigatória
-- "Aceito os Termos de uso, os Termos de atacado e a Política de privacidade"
-- grava a data do aceite em customers.terms_accepted_at.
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
  return new;
end;
$function$;
