-- Camada consumida pelo Power BI: nomes de negócio, chaves inteiras e só meses completos
-- (jan/2017 a ago/2018). O painel não repete regra de negócio que já está no SQL.
DROP SCHEMA IF EXISTS bi CASCADE;
CREATE SCHEMA bi;

CREATE VIEW bi.calendario AS
SELECT date_key AS data, year AS ano, month_start AS mes
FROM dw.dim_date WHERE year IN (2017, 2018);

CREATE VIEW bi.clientes AS
SELECT customer_key AS cliente_key, state::text AS uf FROM dw.dim_customer;

CREATE VIEW bi.produtos AS
SELECT product_key AS produto_key, replace(category, '_', ' ') AS categoria FROM dw.dim_product;

-- Grão: um pedido. "venda_valida" é a mesma regra de dw.v_sales.
CREATE VIEW bi.pedidos AS
SELECT customer_key AS cliente_key, purchase_date AS data_compra, items_value AS valor_itens,
       status NOT IN ('canceled', 'unavailable') AND items_qty > 0 AS venda_valida,
       status = 'delivered' AND delivered_at IS NOT NULL AS entregue,
       is_late AS atrasado, delivery_days AS dias_entrega, review_score AS nota,
       CASE WHEN status <> 'delivered' OR delivered_at IS NULL THEN NULL
            WHEN delivered_at::date <= estimated_date THEN 'No prazo'
            WHEN delivered_at::date - estimated_date <= 3 THEN '1 a 3 dias'
            WHEN delivered_at::date - estimated_date <= 7 THEN '4 a 7 dias'
            ELSE 'Mais de 7 dias' END AS faixa_atraso,
       CASE WHEN status <> 'delivered' OR delivered_at IS NULL THEN NULL
            WHEN delivered_at::date <= estimated_date THEN 1
            WHEN delivered_at::date - estimated_date <= 3 THEN 2
            WHEN delivered_at::date - estimated_date <= 7 THEN 3
            ELSE 4 END AS faixa_ordem
FROM dw.fact_orders
WHERE purchase_date >= '2017-01-01' AND purchase_date < '2018-09-01';

-- Grão: um item de venda válida.
CREATE VIEW bi.itens AS
SELECT customer_key AS cliente_key, product_key AS produto_key, purchase_date AS data_compra, price AS valor
FROM dw.v_sales
WHERE purchase_date >= '2017-01-01' AND purchase_date < '2018-09-01';

-- Grão: um cliente em um mês em que comprou. mes_n = meses desde a primeira compra.
CREATE VIEW bi.retencao AS
WITH purchases AS (
    SELECT DISTINCT customer_key, date_trunc('month', purchase_date)::date AS month
    FROM dw.v_sales WHERE purchase_date < '2018-09-01'
), cohorts AS (
    SELECT customer_key, month, min(month) OVER (PARTITION BY customer_key) AS cohort FROM purchases
)
SELECT customer_key AS cliente_key, cohort AS coorte,
       (extract(year FROM age(month, cohort)) * 12 + extract(month FROM age(month, cohort)))::int AS mes_n
FROM cohorts WHERE cohort >= '2017-01-01';
