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
