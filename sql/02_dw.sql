-- Star schema: 2 fatos e 4 dimensões conformadas.
DROP SCHEMA IF EXISTS dw CASCADE;
CREATE SCHEMA dw;

CREATE TABLE dw.dim_date (
    date_key date PRIMARY KEY, year int NOT NULL, quarter int NOT NULL, month int NOT NULL,
    month_start date NOT NULL, iso_week int NOT NULL, iso_weekday int NOT NULL, is_weekend boolean NOT NULL);
INSERT INTO dw.dim_date
SELECT d::date, extract(year FROM d), extract(quarter FROM d), extract(month FROM d),
       date_trunc('month', d)::date, extract(week FROM d), extract(isodow FROM d), extract(isodow FROM d) >= 6
FROM generate_series(timestamp '2016-01-01', timestamp '2018-12-31', interval '1 day') d;

-- Grão: uma PESSOA (customer_unique_id). O customer_id da origem muda a cada pedido.
-- SCD tipo 1: guarda o endereço do pedido mais recente.
CREATE TABLE dw.dim_customer (
    customer_key int GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    customer_unique_id uuid NOT NULL UNIQUE,
    zip_code_prefix text, city text, state char(2),
    last_order_at timestamp NOT NULL);
CREATE TABLE dw.dim_product (
    product_key int GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    product_id uuid NOT NULL UNIQUE,
    category text NOT NULL, category_en text NOT NULL, weight_g int, volume_cm3 int);
CREATE TABLE dw.dim_seller (
    seller_key int GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    seller_id uuid NOT NULL UNIQUE, city text, state char(2));

-- Grão: um pedido. Fato do tipo "accumulating snapshot": a linha é atualizada
-- conforme o pedido é aprovado, enviado, entregue e avaliado.
CREATE TABLE dw.fact_orders (
    order_id uuid PRIMARY KEY,
    customer_key int NOT NULL REFERENCES dw.dim_customer,
    purchase_date date NOT NULL REFERENCES dw.dim_date,
    status text NOT NULL,
    purchased_at timestamp NOT NULL, approved_at timestamp, shipped_at timestamp, delivered_at timestamp,
    estimated_date date,
    items_qty int NOT NULL, items_value numeric(12,2) NOT NULL, freight_value numeric(12,2) NOT NULL,
    payment_value numeric(12,2) NOT NULL, main_payment_type text, max_installments int,
    review_score smallint,
    delivery_days numeric(8,2) GENERATED ALWAYS AS (extract(epoch FROM delivered_at - purchased_at) / 86400) STORED,
    is_late boolean GENERATED ALWAYS AS (delivered_at::date > estimated_date) STORED);

-- Grão: um item de pedido.
CREATE TABLE dw.fact_order_items (
    order_id uuid NOT NULL REFERENCES dw.fact_orders,
    item_number int NOT NULL,
    customer_key int NOT NULL REFERENCES dw.dim_customer,
    product_key int NOT NULL REFERENCES dw.dim_product,
    seller_key int NOT NULL REFERENCES dw.dim_seller,
    purchase_date date NOT NULL REFERENCES dw.dim_date,
    status text NOT NULL,
    price numeric(12,2) NOT NULL, freight_value numeric(12,2) NOT NULL,
    PRIMARY KEY (order_id, item_number));

CREATE INDEX ON dw.fact_orders (customer_key, purchased_at);
CREATE INDEX ON dw.fact_orders (purchase_date);
CREATE INDEX ON dw.fact_order_items (seller_key, purchase_date DESC);
CREATE INDEX ON dw.fact_order_items (product_key);
CREATE INDEX ON dw.fact_order_items (purchase_date);

-- Regra única de receita: exclui pedidos cancelados e indisponíveis.
CREATE VIEW dw.v_sales AS
SELECT * FROM dw.fact_order_items WHERE status NOT IN ('canceled', 'unavailable');
