-- Quais são as 3 categorias que mais faturam em cada estado, e quanto pesam nele?
-- Técnicas: DENSE_RANK e participação com SUM() OVER sobre um GROUP BY.
WITH ranked AS (
    SELECT c.state, p.category, sum(s.price) AS revenue,
           dense_rank() OVER (PARTITION BY c.state ORDER BY sum(s.price) DESC) AS position,
           round(100 * sum(s.price) / sum(sum(s.price)) OVER (PARTITION BY c.state), 1) AS state_share_pct
    FROM dw.v_sales s
    JOIN dw.dim_customer c USING (customer_key)
    JOIN dw.dim_product p USING (product_key)
    GROUP BY c.state, p.category
)
SELECT * FROM ranked WHERE position <= 3 ORDER BY state, position;
