-- Carga histórica até julho/2018, um lote por dia em agosto e um lote final com o restante.
CALL etl.load_until('2018-07-31 23:59:59', 'historical');
SELECT format('CALL etl.load_until(%L)', d + interval '1 day' - interval '1 second')
FROM generate_series(timestamp '2018-08-01', timestamp '2018-08-31', interval '1 day') d \gexec
CALL etl.load_until('2018-12-31 23:59:59');
VACUUM ANALYZE;
SELECT mode, count(*) AS runs, sum(orders_processed) AS orders, sum(items_processed) AS items,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY duration_ms)::numeric, 1) AS median_ms
FROM etl.load_run GROUP BY mode ORDER BY mode DESC;
