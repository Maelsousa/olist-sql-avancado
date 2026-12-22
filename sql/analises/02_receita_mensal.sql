-- Como a receita evolui mês a mês, sem o ruído de um mês isolado?
-- Técnicas: LAG (variação), média móvel com frame ROWS, acumulado por ano.
-- Só meses completos: jan/2017 a ago/2018.
WITH monthly AS (
    SELECT d.month_start, d.year, sum(s.price) AS revenue, count(DISTINCT s.order_id) AS orders
    FROM dw.v_sales s JOIN dw.dim_date d ON d.date_key = s.purchase_date
    WHERE s.purchase_date >= '2017-01-01' AND s.purchase_date < '2018-09-01'
    GROUP BY d.month_start, d.year
)
SELECT to_char(month_start, 'YYYY-MM') AS month, revenue, orders, round(revenue / orders, 2) AS avg_ticket,
       round(100 * (revenue / lag(revenue) OVER w - 1), 1) AS growth_pct,
       CASE WHEN count(*) OVER last3 = 3 THEN round(avg(revenue) OVER last3, 2) END AS moving_avg_3m,
       sum(revenue) OVER (PARTITION BY year ORDER BY month_start) AS revenue_ytd
FROM monthly
WINDOW w AS (ORDER BY month_start), last3 AS (ORDER BY month_start ROWS BETWEEN 2 PRECEDING AND CURRENT ROW)
ORDER BY month_start;
