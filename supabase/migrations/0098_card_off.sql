-- 0098 — Item 21 (relatório 15/12): cartão (Stripe, em modo teste) desligado
-- em todos os canais até a Stripe estar no CNPJ da TDP com as chaves reais.
-- Para religar: Admin › Pagamentos (forma de pagamento "Card / Stripe").
-- Pode rodar de novo.

update payment_methods set active = false where code = 'stripe_card';
update payment_method_rules set enabled = false, updated_at = now() where method_code = 'stripe_card' and enabled;
