-- Quanto o atraso na entrega derruba a nota do cliente?
-- Técnicas: faixas com CASE, FILTER, mediana com PERCENTILE_CONT.
WITH delivered AS (
    SELECT review_score, delivery_days, delivered_at::date - estimated_date AS days_late
    FROM dw.fact_orders
    WHERE status = 'delivered' AND delivered_at IS NOT NULL AND review_score IS NOT NULL
), buckets AS (
    SELECT *, CASE WHEN days_late <= 0 THEN '1. no prazo' WHEN days_late <= 3 THEN '2. 1 a 3 dias'
                   WHEN days_late <= 7 THEN '3. 4 a 7 dias' ELSE '4. mais de 7 dias' END AS delay
    FROM delivered
)
SELECT delay, count(*) AS orders, round(100.0 * count(*) / sum(count(*)) OVER (), 1) AS orders_pct,
       round(avg(review_score), 2) AS avg_score,
       round(100.0 * count(*) FILTER (WHERE review_score = 1) / count(*), 1) AS score_1_pct,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY delivery_days)::numeric, 1) AS median_delivery_days
FROM buckets GROUP BY delay ORDER BY delay;
