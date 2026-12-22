-- Quais grupos de clientes merecem ação diferente? Segmentação por recência, frequência e valor.
-- Técnicas: NTILE para recência e valor. Frequência usa regra fixa, porque ~97% compraram uma vez só
-- e um NTILE dividiria clientes idênticos em grupos diferentes.
WITH customers AS (
    SELECT customer_key, date '2018-09-01' - max(purchase_date) AS recency_days,
           count(DISTINCT order_id) AS frequency, sum(price) AS monetary
    FROM dw.v_sales WHERE purchase_date < '2018-09-01' GROUP BY customer_key
), scored AS (
    SELECT *, ntile(4) OVER (ORDER BY recency_days, customer_key) AS r,       -- 1 = mais recente
              ntile(4) OVER (ORDER BY monetary DESC, customer_key) AS m       -- 1 = maior valor
    FROM customers
), segments AS (
    SELECT *, CASE WHEN frequency > 1 AND r <= 2 THEN 'recorrente ativo'
                   WHEN frequency > 1 THEN 'recorrente em risco'
                   WHEN r <= 2 AND m = 1 THEN 'novo de alto valor'
                   WHEN r <= 2 THEN 'novo'
                   WHEN m = 1 THEN 'alto valor inativo'
                   ELSE 'inativo' END AS segment
    FROM scored
)
SELECT segment, count(*) AS customers, round(100.0 * count(*) / sum(count(*)) OVER (), 1) AS customers_pct,
       round(avg(monetary), 2) AS avg_revenue, round(100 * sum(monetary) / sum(sum(monetary)) OVER (), 1) AS revenue_pct
FROM segments GROUP BY segment ORDER BY revenue_pct DESC;
