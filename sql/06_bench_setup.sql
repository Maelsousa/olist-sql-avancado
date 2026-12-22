-- Base SINTÉTICA para medir índices: os itens reais repetidos 20 vezes (~2,25 milhões de linhas),
-- com clientes, vendedores e pedidos distintos em cada cópia. Serve só para desempenho, nunca para análise.
-- As linhas entram em ordem de data, como chegariam numa operação real.
DROP SCHEMA IF EXISTS bench CASCADE;
CREATE SCHEMA bench;
CREATE TABLE bench.items AS
SELECT md5(i.order_id::text || g)::uuid AS order_id, i.item_number,
       i.customer_key + g * 1000000 AS customer_key, i.product_key,
       i.seller_key + g * 10000 AS seller_key, i.purchase_date, i.status, i.price, i.freight_value
FROM dw.fact_order_items i CROSS JOIN generate_series(0, 19) g
ORDER BY i.purchase_date, g, i.order_id;
ALTER TABLE bench.items ADD PRIMARY KEY (order_id, item_number);
VACUUM ANALYZE bench.items;
