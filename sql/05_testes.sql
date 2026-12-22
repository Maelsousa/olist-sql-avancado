-- Cada teste interrompe o script se falhar. Rode depois da carga.
CREATE TEMP VIEW o_nat AS   -- comparação por chave natural: as surrogate keys mudam entre recargas
SELECT f.order_id, c.customer_unique_id, c.zip_code_prefix, c.city, c.state, f.purchase_date, f.status, f.approved_at,
       f.shipped_at, f.delivered_at, f.estimated_date, f.items_qty, f.items_value, f.freight_value,
       f.payment_value, f.main_payment_type, f.max_installments, f.review_score
FROM dw.fact_orders f JOIN dw.dim_customer c USING (customer_key);
CREATE TEMP VIEW i_nat AS
SELECT f.order_id, f.item_number, c.customer_unique_id, p.product_id, p.category, s.seller_id,
       f.purchase_date, f.status, f.price, f.freight_value
FROM dw.fact_order_items f JOIN dw.dim_customer c USING (customer_key)
JOIN dw.dim_product p USING (product_key) JOIN dw.dim_seller s USING (seller_key);

DO $$
DECLARE a numeric; b numeric; n int;
BEGIN
    SELECT count(*) INTO a FROM raw.orders;      SELECT count(*) INTO b FROM dw.fact_orders;
    ASSERT a = b, format('pedidos: raw %s, dw %s', a, b);
    SELECT count(*) INTO a FROM raw.order_items; SELECT count(*) INTO b FROM dw.fact_order_items;
    ASSERT a = b, format('itens: raw %s, dw %s', a, b);
    SELECT count(DISTINCT customer_unique_id) INTO a FROM raw.customers; SELECT count(*) INTO b FROM dw.dim_customer;
    ASSERT a = b, format('pessoas: raw %s, dw %s', a, b);
    RAISE NOTICE 'OK 1: contagens iguais às da origem';

    SELECT sum(price + freight_value) INTO a FROM raw.order_items;
    SELECT sum(price + freight_value) INTO b FROM dw.fact_order_items;
    ASSERT a = b, format('valor dos itens: raw %s, dw %s', a, b);
    SELECT sum(items_value + freight_value) INTO b FROM dw.fact_orders;
    ASSERT a = b, format('valor nos pedidos: raw %s, dw %s', a, b);
    SELECT sum(payment_value) INTO a FROM raw.order_payments; SELECT sum(payment_value) INTO b FROM dw.fact_orders;
    ASSERT a = b, format('pagamentos: raw %s, dw %s', a, b);
    RAISE NOTICE 'OK 2: valores iguais aos da origem, centavo a centavo';

    SELECT count(*) INTO n FROM raw.orders r JOIN dw.fact_orders f USING (order_id)
    WHERE (r.order_status, r.approved_at, r.shipped_at, r.delivered_at)
          IS DISTINCT FROM (f.status, f.approved_at, f.shipped_at, f.delivered_at);
    ASSERT n = 0, format('%s pedidos com estado final diferente da origem', n);
    SELECT count(*) INTO n FROM dw.fact_order_items i JOIN dw.fact_orders o USING (order_id) WHERE i.status <> o.status;
    ASSERT n = 0, format('%s itens com status diferente do pedido', n);
    RAISE NOTICE 'OK 3: estado final dos pedidos igual ao da origem';
END $$;

CREATE TEMP TABLE o_inc AS TABLE o_nat;
CREATE TEMP TABLE i_inc AS TABLE i_nat;
CALL etl.load_until('2018-12-31 23:59:59', 'rerun');
DO $$
DECLARE n int;
BEGIN
    SELECT orders_processed + items_processed INTO n FROM etl.load_run ORDER BY run_id DESC LIMIT 1;
    ASSERT n = 0, format('rodar de novo processou %s linhas', n);
    RAISE NOTICE 'OK 4: rodar a mesma janela de novo não altera nada';
END $$;

CALL etl.full_reload('2018-12-31 23:59:59');
DO $$
DECLARE n int;
BEGIN
    SELECT count(*) INTO n FROM ((TABLE o_nat EXCEPT ALL TABLE o_inc) UNION ALL (TABLE o_inc EXCEPT ALL TABLE o_nat)) x;
    ASSERT n = 0, format('%s diferenças em pedidos', n);
    SELECT count(*) INTO n FROM ((TABLE i_nat EXCEPT ALL TABLE i_inc) UNION ALL (TABLE i_inc EXCEPT ALL TABLE i_nat)) x;
    ASSERT n = 0, format('%s diferenças em itens', n);
    RAISE NOTICE 'OK 5: carga incremental e recarga completa dão o mesmo resultado';
END $$;
VACUUM ANALYZE;
