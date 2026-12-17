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
