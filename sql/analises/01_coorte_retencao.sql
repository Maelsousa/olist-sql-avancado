-- Dos clientes que compraram pela primeira vez no mês X, quantos % voltaram 1, 2, 3 e 6 meses depois?
-- Técnicas: window function para achar a primeira compra, FILTER para pivotar.
-- Célula vazia = mês ainda não observado (não é zero).
WITH purchases AS (
    SELECT DISTINCT customer_key, date_trunc('month', purchase_date)::date AS month
    FROM dw.v_sales WHERE purchase_date < '2018-09-01'
), cohorts AS (
    SELECT customer_key, month, min(month) OVER (PARTITION BY customer_key) AS cohort FROM purchases
), activity AS (
    SELECT cohort, customer_key,
           (extract(year FROM age(month, cohort)) * 12 + extract(month FROM age(month, cohort)))::int AS n
    FROM cohorts WHERE cohort >= '2017-01-01'
)
SELECT to_char(cohort, 'YYYY-MM') AS cohort, count(*) FILTER (WHERE n = 0) AS customers,
       CASE WHEN cohort + interval '1 month'  < '2018-09-01' THEN round(100.0 * count(*) FILTER (WHERE n = 1) / count(*) FILTER (WHERE n = 0), 2) END AS m1_pct,
       CASE WHEN cohort + interval '2 months' < '2018-09-01' THEN round(100.0 * count(*) FILTER (WHERE n = 2) / count(*) FILTER (WHERE n = 0), 2) END AS m2_pct,
       CASE WHEN cohort + interval '3 months' < '2018-09-01' THEN round(100.0 * count(*) FILTER (WHERE n = 3) / count(*) FILTER (WHERE n = 0), 2) END AS m3_pct,
       CASE WHEN cohort + interval '6 months' < '2018-09-01' THEN round(100.0 * count(*) FILTER (WHERE n = 6) / count(*) FILTER (WHERE n = 0), 2) END AS m6_pct
FROM activity GROUP BY cohort ORDER BY cohort;
