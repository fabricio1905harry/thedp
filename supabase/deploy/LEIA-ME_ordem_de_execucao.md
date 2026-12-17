# Ordem de execução (Supabase → SQL Editor)

Rode UM arquivo por vez, nesta ordem. Todos podem ser rodados de novo sem problema.
Se algum já foi rodado antes, pode pular. Ao terminar, avise para o merge.

| # | Arquivo | O que faz |
|---|---|---|
| 1 | 2026-10-22_apply_0036.sql | edição das linhas do pedido (RLS), canal padrão, DHL Quote Required, escalonamento |
| 2 | 2026-10-23_apply_0037.sql | recálculo de preços (WHERE explícito) |
| 3 | 2026-10-24_apply_0038.sql | permissões do CMS |
| 4 | 2026-10-25_apply_0040.sql | país do cliente, cancelamento do pedido, resposta a contatos, alerta de estoque |
| 5 | 2026-10-25_apply_0050.sql | cores normalizadas e tabela de tamanhos |
| 6 | 2026-10-25_apply_0051.sql | marcas, coleções, lookbooks, edits |
| 7 | 2026-10-25_apply_0052.sql | Avise-me e favoritos |
| 8 | 2026-10-25_apply_0053.sql | NCM/HS mestre |
| 9 | 2026-10-25_apply_0060.sql | comprovante de pagamento e tentativas de pagamento |
| 10 | 2026-10-25_apply_0061.sql | pedido mínimo e volume pricing |
| 11 | 2026-10-25_apply_0062.sql | Duties & Taxes por mercado |
| 12 | 2026-10-25_apply_0063.sql | câmbio: fonte e frequência |
| 13 | 2026-10-25_apply_0070_to_0074.sql | notificações, carrinho abandonado, reserva, DHL, invoice |
| 14 | 2026-10-26_apply_0080.sql | leitura pública do CMS (se ainda não rodou) |
| 15 | 2026-10-26_apply_0081.sql | tipos do Action Center sempre presentes (se ainda não rodou) |
| 16 | 2026-10-29_apply_0082.sql | 22 cores TDP, tabela de tamanhos 36–56 com medidas, "Coral-1" = "Coral" |
| 17 | 2026-10-29_apply_0083.sql | precificação: preço fixo USD/EUR, margem por categoria, custo não reprecifica, margem por moeda |
| 18 | 2026-10-29_apply_0084.sql | cadastro completo do produto (descrições, composição, NCM, ref. TDP…), foto por cor |
| 19 | 2026-10-29_apply_0085.sql | newsletter e candidaturas Become a Brand |
| 20 | 2026-10-29_apply_0086.sql | placements (só o destaque expira), alertas de coleção em 2 níveis, armazenagem de 180 dias após o envio, tipos do Action Center |
| 21 | 2026-10-29_apply_0087.sql | idioma da comunicação do pedido |
| 22 | 2026-10-29_apply_0088.sql | regras de NCM/HS por categoria + composição, padrão de Vestidos (1,60 kg, 36×34×11) |
| 23 | 2026-11-04_apply_0089.sql | reteste 03/11: MULTI em ES, categorias "Dresses"/em branco unificadas em "Vestidos" (NCM, embalagens) com o padrão de 1,60 kg e 36×34×11 |
| 24 | **2026-11-10_apply_0088_0089_0090.sql** | **substitui os itens 22 e 23** (0088 + 0089 + 0090 juntas, na ordem): Categorias com subcategorias e herança de NCM/HS/peso/medidas, tamanhos do PDF, importação Vesti, Become a Brand |
| 25 | 2026-11-13_apply_0091.sql | URL do fornecedor (Admin › Automação › Cadastrar fornecedor) |
| 26 | 2026-11-14_apply_0092.sql | colunas url/imagens opcionais nos produtos (importação n8n) — se ainda não rodou |
| 27 | 2026-11-26_apply_0093.sql | Action Center: pendências de produtos excluídos se resolvem sozinhas — se ainda não rodou |
| 28 | 2026-12-17_apply_0094.sql | item 3: produto sem tamanho com estoque não pode ser publicado |
| 29 | 2026-12-17_apply_0095.sql | itens 4/51/52: DAP (imposto pago na chegada) como padrão |
| 30 | 2026-12-17_apply_0096.sql | itens 5/54/58: regras da reserva (sinal, lembretes, vencida) |
| 31 | 2026-12-17_apply_0097.sql | item 11: aceite dos termos no cadastro + e-mail "cadastro recebido" (item 6) |
| 32 | 2026-12-17_apply_0098.sql | item 21: cartão (Stripe) desligado até a conta da TDP |
| 33 | 2026-12-17_apply_0099.sql | item 6: e-mails com nome da loja, subtotal, frete e imposto |
| 34 | 2026-12-17_apply_0100.sql | item 48c: pedido ajustado precisa do aceite do cliente |
| 35 | 2026-12-17_apply_0101.sql | item 48d/e: tamanhos 40/42 e caixas DHL 7 e 8 |
| 36 | 2026-12-17_apply_0102.sql | item 48b: diferença SHA/BEN vai para o próximo pedido |
| 37 | 2026-12-17_apply_0103.sql | item 43: total do pedido = soma das linhas |
| 38 | 2026-12-17_apply_0104.sql | item 17: fila de NCM se atualiza sozinha |
| 39 | 2026-12-17_apply_0105.sql | item 26: guia de tamanhos com polegadas e letra BR |
| 40 | 2026-12-17_apply_0106.sql | item 29: um câmbio só (fixo, atualizado toda semana) |
| 41 | 2026-12-17_apply_0107.sql | item 45: "Compre o look" na Home em português |
| 42 | 2026-12-17_apply_0108.sql | item 57: meta de margem (global e por categoria) com alerta |
| 43 | 2026-12-17_apply_0109.sql | item 59: horas de reserva temporária por fornecedor |
| 44 | 2026-12-17_apply_0110.sql | item 2: registro das sincronizações do fornecedor |

### Scripts de dados (rodar depois das migrações, um de cada vez)

Cada um mostra primeiro o que vai mudar (prévia) e só depois altera. Leia o cabeçalho do arquivo antes.

| # | Arquivo | O que faz |
|---|---|---|
| D1 | 2026-12-17_dados_item3_ruffled_categoria_teste.sql | item 3: Ruffled e categoria de teste |
| D2 | 2026-12-17_dados_item42_marca_unica.sql | item 42: junta as marcas "The Dressing Project" duplicadas |
| D3 | 2026-12-17_dados_item8_limpeza_base_teste.sql | itens 8/43: apaga pedidos e contas de teste (confira as listas no topo do arquivo antes) |

Os itens 1 a 3 e 14 e 15 só precisam rodar se ainda não foram rodados.

**Atenção (10/11):** no banco, 0088 e 0089 não estavam aplicadas — a 0089 depende da 0088 e, rodada sozinha, falhava e era desfeita inteira. Rode o item 24 (que já contém as duas) em vez dos itens 22 e 23.

**Depois da 0110 (item 2):** para o botão "Sincronizar agora" funcionar, cadastre no projeto Admin da Vercel a variável
`N8N_SYNC_WEBHOOK_URL` (URL do Webhook do fluxo de importação no n8n; opcional `N8N_SYNC_WEBHOOK_SECRET`, enviado no
cabeçalho `x-api-key`). O fluxo pode mandar `"sync_finished": true` no último produto para fechar a sincronização na hora.
