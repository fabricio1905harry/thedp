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
