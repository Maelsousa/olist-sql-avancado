-- A receita depende de poucos vendedores? Curva ABC: A = até 80%, B = até 95%, C = o resto.
-- Técnica: soma acumulada. A classe usa o acumulado ANTES do vendedor, para quem cruza 80% ficar em A.
WITH sellers AS (
    SELECT seller_key, sum(price) AS revenue FROM dw.v_sales GROUP BY seller_key
), running AS (
    SELECT revenue, sum(revenue) OVER (ORDER BY revenue DESC, seller_key) - revenue AS before,
           sum(revenue) OVER () AS total
    FROM sellers
), classes AS (
    SELECT revenue, total, CASE WHEN before < 0.80 * total THEN 'A' WHEN before < 0.95 * total THEN 'B' ELSE 'C' END AS class
    FROM running
)
SELECT class, count(*) AS sellers, round(100.0 * count(*) / sum(count(*)) OVER (), 1) AS sellers_pct,
       sum(revenue) AS revenue, round(100 * sum(revenue) / max(total), 1) AS revenue_pct
FROM classes GROUP BY class ORDER BY class;
