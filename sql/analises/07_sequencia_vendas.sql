-- Quais vendedores venderam por mais semanas seguidas, sem falhar nenhuma?
-- Técnica: gaps and islands. Semana menos posição na fila é constante dentro de uma sequência.
WITH weeks AS (
    SELECT DISTINCT seller_key, date_trunc('week', purchase_date)::date AS week
    FROM dw.v_sales WHERE purchase_date < '2018-09-01'
), islands AS (
    SELECT seller_key, week,
           week - 7 * (row_number() OVER (PARTITION BY seller_key ORDER BY week))::int AS island
    FROM weeks
), streaks AS (
    SELECT seller_key, count(*) AS weeks_in_a_row, min(week) AS first_week, max(week) AS last_week
    FROM islands GROUP BY seller_key, island
), best AS (
    SELECT DISTINCT ON (seller_key) * FROM streaks ORDER BY seller_key, weeks_in_a_row DESC, last_week DESC
)
SELECT left(s.seller_id::text, 8) AS seller, s.state, b.weeks_in_a_row, b.first_week, b.last_week
FROM best b JOIN dw.dim_seller s USING (seller_key)
ORDER BY b.weeks_in_a_row DESC, seller LIMIT 10;
