-- Testes de qualidade. Cada linha é um teste; "falhas" precisa ser 0.
-- É só leitura: pode rodar a qualquer momento.
SELECT * FROM (
SELECT 'raw: preço ou frete negativo ou nulo' AS teste, count(*) AS falhas FROM raw.order_items WHERE price IS NULL OR freight_value IS NULL OR price < 0 OR freight_value < 0
UNION ALL SELECT 'raw: nota fora de 1 a 5', count(*) FROM raw.order_reviews WHERE score IS NULL OR score NOT BETWEEN 1 AND 5
UNION ALL SELECT 'raw: item sem pedido', count(*) FROM raw.order_items i LEFT JOIN raw.orders o USING (order_id) WHERE o.order_id IS NULL
UNION ALL SELECT 'raw: item sem produto ou vendedor', count(*) FROM raw.order_items i LEFT JOIN raw.products p USING (product_id) LEFT JOIN raw.sellers s USING (seller_id) WHERE p.product_id IS NULL OR s.seller_id IS NULL
UNION ALL SELECT 'raw: pedido sem cliente', count(*) FROM raw.orders o LEFT JOIN raw.customers c USING (customer_id) WHERE c.customer_id IS NULL
UNION ALL SELECT 'raw: status desconhecido', count(*) FROM raw.orders WHERE order_status NOT IN ('created','approved','invoiced','processing','shipped','delivered','canceled','unavailable')
UNION ALL SELECT 'raw: tabela vazia', count(*) FROM (VALUES ((SELECT count(*) FROM raw.customers)), ((SELECT count(*) FROM raw.orders)), ((SELECT count(*) FROM raw.order_items)), ((SELECT count(*) FROM raw.order_payments)), ((SELECT count(*) FROM raw.order_reviews)), ((SELECT count(*) FROM raw.products)), ((SELECT count(*) FROM raw.sellers))) t(n) WHERE n = 0
UNION ALL SELECT 'dw: contagem de pedidos diferente da origem', abs((SELECT count(*) FROM raw.orders) - (SELECT count(*) FROM dw.fact_orders))
UNION ALL SELECT 'dw: contagem de itens diferente da origem', abs((SELECT count(*) FROM raw.order_items) - (SELECT count(*) FROM dw.fact_order_items))
UNION ALL SELECT 'dw: pedido com valor diferente da soma dos itens', count(*) FROM dw.fact_orders o LEFT JOIN (SELECT order_id, count(*) q, sum(price) v, sum(freight_value) f FROM dw.fact_order_items GROUP BY order_id) i USING (order_id) WHERE (o.items_qty, o.items_value, o.freight_value) IS DISTINCT FROM (coalesce(i.q, 0)::int, coalesce(i.v, 0), coalesce(i.f, 0))
UNION ALL SELECT 'dw: item com status, data ou cliente diferente do pedido', count(*) FROM dw.fact_order_items i JOIN dw.fact_orders o USING (order_id) WHERE (i.status, i.purchase_date, i.customer_key) IS DISTINCT FROM (o.status, o.purchase_date, o.customer_key)
-- Regras da carga refeitas a partir da origem: a carga incremental e a completa usam a
-- mesma procedure, então comparar uma com a outra não pega um erro na regra.
UNION ALL SELECT 'dw: nota diferente da última avaliação', count(*) FROM dw.fact_orders f LEFT JOIN (SELECT DISTINCT ON (order_id) order_id, score FROM raw.order_reviews ORDER BY order_id, answered_at DESC, review_id) r USING (order_id) WHERE f.review_score IS DISTINCT FROM r.score
UNION ALL SELECT 'dw: data de compra ou prometida diferente da origem', count(*) FROM dw.fact_orders f JOIN raw.orders o USING (order_id) WHERE (f.purchased_at, f.purchase_date, f.estimated_date) IS DISTINCT FROM (o.purchased_at, o.purchased_at::date, o.estimated_at::date)
UNION ALL SELECT 'dw: pagamento do pedido diferente da origem', count(*) FROM dw.fact_orders f LEFT JOIN (SELECT order_id, sum(payment_value) v, max(installments) n FROM raw.order_payments GROUP BY order_id) p USING (order_id) WHERE (f.payment_value, f.max_installments) IS DISTINCT FROM (coalesce(p.v, 0), p.n)
UNION ALL SELECT 'dw: item com produto, vendedor, preço ou frete diferente da origem', count(*) FROM raw.order_items r LEFT JOIN dw.fact_order_items i ON (i.order_id, i.item_number) = (r.order_id, r.order_item_id) LEFT JOIN dw.dim_product p USING (product_key) LEFT JOIN dw.dim_seller s USING (seller_key) WHERE (r.product_id, r.seller_id, r.price, r.freight_value) IS DISTINCT FROM (p.product_id, s.seller_id, i.price, i.freight_value)
UNION ALL SELECT 'dw: categoria do produto diferente da origem', count(*) FROM dw.dim_product d JOIN raw.products p USING (product_id) WHERE d.category IS DISTINCT FROM coalesce(p.category_name, 'sem_categoria')
UNION ALL SELECT 'dw: pedido ligado à pessoa errada', count(*) FROM dw.fact_orders f JOIN dw.dim_customer d USING (customer_key) JOIN raw.orders o USING (order_id) JOIN raw.customers c ON c.customer_id = o.customer_id WHERE d.customer_unique_id <> c.customer_unique_id
UNION ALL SELECT 'dw: endereço diferente do pedido mais recente', count(*) FROM dw.dim_customer d JOIN (SELECT DISTINCT ON (c.customer_unique_id) c.customer_unique_id, c.zip_code_prefix, c.city, c.state FROM raw.orders o JOIN raw.customers c USING (customer_id) ORDER BY c.customer_unique_id, o.purchased_at DESC, c.customer_id) r USING (customer_unique_id) WHERE (d.zip_code_prefix, d.city, d.state) IS DISTINCT FROM (r.zip_code_prefix, r.city, r.state)
UNION ALL SELECT 'dw: entrega antes da compra', count(*) FROM dw.fact_orders WHERE delivered_at < purchased_at
UNION ALL SELECT 'dw: produto sem categoria preenchida', count(*) FROM dw.dim_product WHERE coalesce(category, '') = '' OR coalesce(category_en, '') = ''
UNION ALL SELECT 'dw: cliente com UF inválida', count(*) FROM dw.dim_customer WHERE state IS NULL OR state !~ '^[A-Z]{2}$'
UNION ALL SELECT 'bi: mês faltando entre jan/2017 e ago/2018', 20 - count(DISTINCT date_trunc('month', data_compra)) FROM bi.itens
UNION ALL SELECT 'bi: data fora de jan/2017 a ago/2018', count(*) FROM bi.pedidos WHERE data_compra < '2017-01-01' OR data_compra >= '2018-09-01'
UNION ALL SELECT 'bi: receita dos itens diferente da receita dos pedidos', ((SELECT sum(valor) FROM bi.itens) IS DISTINCT FROM (SELECT sum(valor_itens) FROM bi.pedidos WHERE venda_valida))::int
UNION ALL SELECT 'bi: faixa de atraso incoerente com o atraso', count(*) FROM bi.pedidos WHERE entregue AND (faixa_atraso IS NULL OR atrasado IS DISTINCT FROM (faixa_atraso <> 'No prazo'))
UNION ALL SELECT 'bi: cliente repetido no mesmo mês da retenção', count(*) FROM (SELECT 1 FROM bi.retencao GROUP BY cliente_key, mes_n HAVING count(*) > 1) x
UNION ALL SELECT 'bi: cliente da retenção sem mês zero', count(*) FROM (SELECT 1 FROM bi.retencao GROUP BY cliente_key HAVING min(mes_n) <> 0) x
) t ORDER BY falhas > 0 DESC, teste;
