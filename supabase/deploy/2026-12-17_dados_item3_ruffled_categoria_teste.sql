-- Item 3 (relatório 15/12) — dados. Rodar no SQL Editor do Supabase DEPOIS da 0094.
-- 1) "Ruffled Dress" sai do ar (volta a rascunho) até conferir o custo.
-- 2) Os produtos da categoria de teste passam para "Vestidos", com NCM/HS
--    herdados da categoria (o código fiscal falso é apagado).
-- 3) A categoria de teste é apagada.
-- Confira primeiro com o bloco "PRÉVIA"; o bloco de baixo faz as mudanças.

-- PRÉVIA (só leitura)
select id, tdp_ref, title, category, status, ncm, hs_code
  from products
 where title ilike '%ruffled%' or category ilike '%test%' or category ilike '%teste%';
select category from category_shipping_defaults where category ilike '%test%' or category ilike '%teste%';

-- MUDANÇAS
begin;
update products set status = 'draft', updated_at = now()
 where title ilike '%ruffled%' and status = 'published';

update products
   set category = 'Vestidos', ncm = null, hs_code = null, updated_at = now()
 where category ilike '%test%' or category ilike '%teste%';

delete from category_shipping_defaults
 where (category ilike '%test%' or category ilike '%teste%')
   and not exists (select 1 from products p where p.category = category_shipping_defaults.category);
commit;
