# Medições de desempenho

Gerado por `python scripts/pipeline.py bench`. Os tempos variam conforme a máquina.

## Índices

Base sintética de 2.253.000 linhas (itens reais repetidos 20 vezes). Antes: só a chave primária. Tempo: mediana de 7 execuções do `EXPLAIN ANALYZE`, com cache aquecido. O script confere que o resultado da consulta é idêntico antes e depois.

| Consulta | Antes | Depois | Ganho | Blocos lidos | Acesso antes | Acesso depois | Tamanho do índice |
|---|---:|---:|---:|---:|---|---|---:|
| Histórico de compras de um cliente | 42,2 ms | 0,03 ms | 1.279x | 25.600 → 7 | Seq Scan | Index Scan (items_customer) | 46 MB |
| Receita diária de um mês | 55,4 ms | 19,58 ms | 3x | 25.588 → 635 | Seq Scan | Index Only Scan (items_date_cover) | 67 MB |
| Últimas 3 vendas de cada vendedor de uma lista | 46,3 ms | 0,32 ms | 147x | 25.714 → 302 | Seq Scan | Index Only Scan (items_seller_recent) | 107 MB |

Índices criados:

```sql
CREATE INDEX items_customer ON bench.items (customer_key, purchase_date DESC);
CREATE INDEX items_date_cover ON bench.items (purchase_date) INCLUDE (price) WHERE status NOT IN ('canceled','unavailable');
CREATE INDEX items_seller_recent ON bench.items (seller_key, purchase_date DESC, order_id, item_number);
```

Na terceira consulta mudou também o SQL: de `row_number()` sobre a tabela para `LATERAL ... LIMIT 3` por vendedor.

## Carga incremental

Dados reais, chegada de um dia novo (15/08/2018).

| Estratégia | Pedidos processados | Tempo (mediana) |
|---|---:|---:|
| Recarga completa | 97.241 | 7.583 ms |
| Incremental | 1.331 | 185 ms |

Ganho: 41x.
