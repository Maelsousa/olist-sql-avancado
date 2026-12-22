DROP SCHEMA IF EXISTS etl CASCADE;
CREATE SCHEMA etl;
CREATE TABLE etl.watermark (id boolean PRIMARY KEY DEFAULT true CHECK (id), loaded_until timestamp NOT NULL);
INSERT INTO etl.watermark VALUES (true, '-infinity');
CREATE TABLE etl.load_run (
    run_id int GENERATED ALWAYS AS IDENTITY PRIMARY KEY, mode text NOT NULL,
    window_from timestamp NOT NULL, window_until timestamp NOT NULL,
    orders_processed int NOT NULL, items_processed int NOT NULL,
    duration_ms numeric(12,1) NOT NULL, finished_at timestamptz NOT NULL DEFAULT clock_timestamp());

-- Estado do pedido como a origem o mostraria no instante p_until:
-- tudo que ainda não tinha acontecido aparece como nulo.
CREATE FUNCTION etl.order_as_of(o raw.orders, p_until timestamp) RETURNS raw.orders
LANGUAGE sql IMMUTABLE AS $$
SELECT o.order_id, o.customer_id,
       CASE WHEN p_until >= greatest(o.purchased_at, o.approved_at, o.shipped_at, o.delivered_at) THEN o.order_status
            WHEN o.delivered_at <= p_until THEN 'delivered'
            WHEN o.shipped_at   <= p_until THEN 'shipped'
            WHEN o.approved_at  <= p_until THEN 'approved'
            ELSE 'created' END,
       o.purchased_at,
       CASE WHEN o.approved_at  <= p_until THEN o.approved_at  END,
       CASE WHEN o.shipped_at   <= p_until THEN o.shipped_at   END,
       CASE WHEN o.delivered_at <= p_until THEN o.delivered_at END,
       o.estimated_at
$$;

-- Processa só os pedidos que mudaram em (marca d'água, p_until]. Pode rodar de novo sem duplicar.
CREATE PROCEDURE etl.load_until(p_until timestamp, p_mode text DEFAULT 'incremental')
LANGUAGE plpgsql AS $$
DECLARE
    v_from timestamp; v_start timestamptz := clock_timestamp(); v_orders int; v_items int;
BEGIN
    -- O lock na linha impede duas cargas ao mesmo tempo.
    SELECT loaded_until INTO STRICT v_from FROM etl.watermark FOR UPDATE;
    IF p_until < v_from THEN
        RAISE EXCEPTION 'p_until (%) é anterior à marca d''água (%)', p_until, v_from;
    END IF;

    DROP TABLE IF EXISTS pg_temp.changed;
    CREATE TEMP TABLE changed AS
    SELECT s.*, c.customer_unique_id, c.zip_code_prefix, c.city, c.state
    FROM (SELECT DISTINCT order_id FROM raw.order_change_log
          WHERE changed_at > v_from AND changed_at <= p_until) l
    JOIN raw.orders o USING (order_id)
    CROSS JOIN LATERAL etl.order_as_of(o, p_until) s
    JOIN raw.customers c ON c.customer_id = s.customer_id
    WHERE o.purchased_at <= p_until;
    ANALYZE changed;

    INSERT INTO dw.dim_customer AS d (customer_unique_id, zip_code_prefix, city, state, last_order_at)
    SELECT DISTINCT ON (customer_unique_id) customer_unique_id, zip_code_prefix, city, state, purchased_at
    FROM changed ORDER BY customer_unique_id, purchased_at DESC, customer_id
    ON CONFLICT (customer_unique_id) DO UPDATE
    SET zip_code_prefix = excluded.zip_code_prefix, city = excluded.city,
        state = excluded.state, last_order_at = excluded.last_order_at
    WHERE excluded.last_order_at > d.last_order_at;

    INSERT INTO dw.dim_product (product_id, category, category_en, weight_g, volume_cm3)
    SELECT p.product_id, coalesce(p.category_name, 'sem_categoria'),
           coalesce(t.category_name_en, p.category_name, 'uncategorized'),
           p.weight_g, p.length_cm * p.height_cm * p.width_cm
    FROM raw.products p LEFT JOIN raw.category_translation t USING (category_name)
    WHERE p.product_id IN (SELECT i.product_id FROM raw.order_items i JOIN changed USING (order_id))
    ON CONFLICT (product_id) DO NOTHING;

    INSERT INTO dw.dim_seller (seller_id, city, state)
    SELECT seller_id, city, state FROM raw.sellers
    WHERE seller_id IN (SELECT i.seller_id FROM raw.order_items i JOIN changed USING (order_id))
    ON CONFLICT (seller_id) DO NOTHING;

    INSERT INTO dw.fact_orders AS f (order_id, customer_key, purchase_date, status, purchased_at, approved_at,
        shipped_at, delivered_at, estimated_date, items_qty, items_value, freight_value,
        payment_value, main_payment_type, max_installments, review_score)
    SELECT ch.order_id, dc.customer_key, ch.purchased_at::date, ch.order_status, ch.purchased_at, ch.approved_at,
           ch.shipped_at, ch.delivered_at, ch.estimated_at::date,
           coalesce(i.qty, 0), coalesce(i.value, 0), coalesce(i.freight, 0),
           coalesce(p.value, 0), p.main_type, p.installments, r.score
    FROM changed ch
    JOIN dw.dim_customer dc USING (customer_unique_id)
    -- Agrega cada filho ANTES do join: juntar itens e pagamentos direto multiplicaria as linhas.
    LEFT JOIN (SELECT order_id, count(*) qty, sum(price) value, sum(freight_value) freight
               FROM raw.order_items JOIN changed USING (order_id) GROUP BY order_id) i USING (order_id)
    LEFT JOIN (SELECT order_id, sum(payment_value) value, max(installments) installments,
                      (array_agg(payment_type ORDER BY payment_value DESC, payment_sequential))[1] main_type
               FROM raw.order_payments JOIN changed USING (order_id) GROUP BY order_id) p USING (order_id)
    -- Pedido com várias avaliações: vale a última respondida até p_until.
    LEFT JOIN (SELECT DISTINCT ON (order_id) order_id, score
               FROM raw.order_reviews JOIN changed USING (order_id) WHERE answered_at <= p_until
               ORDER BY order_id, answered_at DESC, review_id) r USING (order_id)
    ON CONFLICT (order_id) DO UPDATE
    SET status = excluded.status, approved_at = excluded.approved_at, shipped_at = excluded.shipped_at,
        delivered_at = excluded.delivered_at, review_score = excluded.review_score;
    GET DIAGNOSTICS v_orders = ROW_COUNT;

    INSERT INTO dw.fact_order_items AS f
    SELECT i.order_id, i.order_item_id, dc.customer_key, dp.product_key, ds.seller_key,
           ch.purchased_at::date, ch.order_status, i.price, i.freight_value
    FROM changed ch
    JOIN raw.order_items i USING (order_id)
    JOIN dw.dim_customer dc USING (customer_unique_id)
    JOIN dw.dim_product dp USING (product_id)
    JOIN dw.dim_seller ds USING (seller_id)
    ON CONFLICT (order_id, item_number) DO UPDATE SET status = excluded.status
    WHERE f.status IS DISTINCT FROM excluded.status;
    GET DIAGNOSTICS v_items = ROW_COUNT;

    UPDATE etl.watermark SET loaded_until = p_until;
    INSERT INTO etl.load_run (mode, window_from, window_until, orders_processed, items_processed, duration_ms)
    VALUES (p_mode, v_from, p_until, v_orders, v_items,
            extract(epoch FROM clock_timestamp() - v_start) * 1000);
END $$;

-- Alternativa ingênua, usada como comparação: apaga tudo e recarrega.
CREATE PROCEDURE etl.full_reload(p_until timestamp) LANGUAGE plpgsql AS $$
BEGIN
    TRUNCATE dw.fact_order_items, dw.fact_orders, dw.dim_customer, dw.dim_product, dw.dim_seller RESTART IDENTITY;
    UPDATE etl.watermark SET loaded_until = '-infinity';
    CALL etl.load_until(p_until, 'full');
END $$;
