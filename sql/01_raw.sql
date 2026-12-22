-- Camada raw: cópia fiel dos CSVs, já tipada. Os ids são hashes de 32 hex,
-- que cabem em uuid (16 bytes em vez de 33 como texto).
DROP SCHEMA IF EXISTS raw CASCADE;
CREATE SCHEMA raw;

CREATE TABLE raw.customers (
    customer_id uuid PRIMARY KEY, customer_unique_id uuid NOT NULL,
    zip_code_prefix text, city text, state char(2));
CREATE TABLE raw.orders (
    order_id uuid PRIMARY KEY, customer_id uuid NOT NULL, order_status text NOT NULL,
    purchased_at timestamp NOT NULL, approved_at timestamp, shipped_at timestamp,
    delivered_at timestamp, estimated_at timestamp);
CREATE TABLE raw.order_items (
    order_id uuid, order_item_id int, product_id uuid, seller_id uuid,
    shipping_limit_at timestamp, price numeric(12,2), freight_value numeric(12,2),
    PRIMARY KEY (order_id, order_item_id));
CREATE TABLE raw.order_payments (
    order_id uuid, payment_sequential int, payment_type text,
    installments int, payment_value numeric(12,2),
    PRIMARY KEY (order_id, payment_sequential));
CREATE TABLE raw.order_reviews (
    review_id uuid, order_id uuid, score smallint, title text, message text,
    created_at timestamp, answered_at timestamp,
    PRIMARY KEY (order_id, review_id));
CREATE TABLE raw.products (
    product_id uuid PRIMARY KEY, category_name text, name_length int, description_length int,
    photos_qty int, weight_g int, length_cm int, height_cm int, width_cm int);
CREATE TABLE raw.sellers (
    seller_id uuid PRIMARY KEY, zip_code_prefix text, city text, state char(2));
CREATE TABLE raw.category_translation (category_name text PRIMARY KEY, category_name_en text);

COPY raw.customers            FROM '/data/olist_customers_dataset.csv'            (FORMAT csv, HEADER);
COPY raw.orders               FROM '/data/olist_orders_dataset.csv'               (FORMAT csv, HEADER);
COPY raw.order_items          FROM '/data/olist_order_items_dataset.csv'          (FORMAT csv, HEADER);
COPY raw.order_payments       FROM '/data/olist_order_payments_dataset.csv'       (FORMAT csv, HEADER);
COPY raw.order_reviews        FROM '/data/olist_order_reviews_dataset.csv'        (FORMAT csv, HEADER);
COPY raw.products             FROM '/data/olist_products_dataset.csv'             (FORMAT csv, HEADER);
COPY raw.sellers              FROM '/data/olist_sellers_dataset.csv'              (FORMAT csv, HEADER);
COPY raw.category_translation FROM '/data/product_category_name_translation.csv'  (FORMAT csv, HEADER);

-- O dataset é uma foto final. Para exercitar carga incremental de verdade, este log
-- reconstrói QUANDO cada pedido mudou (compra, aprovação, envio, entrega, avaliação),
-- no papel que um CDC ou uma coluna updated_at teria no sistema de origem.
CREATE TABLE raw.order_change_log AS
SELECT order_id, changed_at
FROM raw.orders
CROSS JOIN LATERAL (VALUES (purchased_at), (approved_at), (shipped_at), (delivered_at)) e(changed_at)
WHERE changed_at IS NOT NULL
UNION
SELECT order_id, answered_at FROM raw.order_reviews WHERE answered_at IS NOT NULL;
CREATE INDEX ON raw.order_change_log (changed_at, order_id);
ANALYZE;
