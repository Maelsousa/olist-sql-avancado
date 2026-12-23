# Olist: SQL avançado com PostgreSQL

Modelo analítico de 99 mil pedidos reais de e-commerce brasileiro: dos CSVs a um star schema, com carga incremental testada, consultas de negócio, ganhos de desempenho medidos e um painel no Power BI.

| O que foi medido | Antes | Depois |
|---|---:|---:|
| Carga de um dia novo (recarga completa → incremental) | 7.583 ms | 185 ms (**41x**) |
| Histórico de compras de um cliente | 42,2 ms | 0,03 ms (**1.279x**) |
| Últimas 3 vendas de 100 vendedores | 46,3 ms | 0,32 ms (**147x**) |
| Receita diária de um mês | 55,4 ms | 19,58 ms (**3x**) |

A carga usa os dados reais. As consultas usam uma base sintética de 2,25 milhões de linhas, feita repetindo os itens reais 20 vezes, porque no volume original os índices quase não fariam diferença. Método, planos de execução e tamanho dos índices: [docs/benchmark.md](docs/benchmark.md).

## O que os dados mostram

- **Quase ninguém volta.** Em nenhuma coorte mensal mais de 0,71% dos clientes compraram de novo no mês seguinte. O crescimento veio de clientes novos.
- **Atraso e nota baixa andam juntos.** Pedidos no prazo têm nota média de 4,29; com mais de 7 dias de atraso, 1,70, e 69,8% deles recebem nota 1.
- **A receita é concentrada.** 17,7% dos vendedores geram 80% da receita.
- **O crescimento parou em 2018.** A receita mensal foi de R$ 120 mil em janeiro para R$ 742 mil em dezembro de 2017, com pico de R$ 1,0 milhão em novembro, e ficou entre R$ 838 mil e R$ 994 mil por mês de janeiro a agosto de 2018.

Receita aqui é a soma do preço dos itens, sem frete, excluindo pedidos cancelados e indisponíveis.

## Modelo

```mermaid
erDiagram
    dim_customer ||--o{ fact_orders : ""
    dim_date     ||--o{ fact_orders : ""
    fact_orders  ||--o{ fact_order_items : ""
    dim_customer ||--o{ fact_order_items : ""
    dim_product  ||--o{ fact_order_items : ""
    dim_seller   ||--o{ fact_order_items : ""
    dim_date     ||--o{ fact_order_items : ""

    fact_orders {
        uuid order_id PK
        int customer_key FK
        date purchase_date FK
        text status
        timestamp delivered_at
        numeric payment_value
        smallint review_score
        boolean is_late
    }
    fact_order_items {
        uuid order_id PK
        int item_number PK
        int product_key FK
        int seller_key FK
        numeric price
        numeric freight_value
    }
    dim_customer {
        int customer_key PK
        uuid customer_unique_id
        text city
        char state
    }
    dim_product {
        int product_key PK
        uuid product_id
        text category
    }
    dim_seller {
        int seller_key PK
        uuid seller_id
        char state
    }
    dim_date {
        date date_key PK
        date month_start
        int iso_week
    }
```

Decisões que mudam o resultado:

- **Cliente é `customer_unique_id`.** Na origem, `customer_id` é novo a cada pedido; usá-lo faria a retenção dar zero.
- **Duas tabelas fato, dois grãos.** Pagamento e avaliação são do pedido; preço e produto são do item. Juntar tudo em uma tabela duplicaria valores.
- **Pré-agregação antes do join.** Itens e pagamentos são somados por pedido antes de se encontrarem, para um não multiplicar o outro.
- **Uma avaliação por pedido.** 547 pedidos têm mais de uma; vale a última respondida.

## Carga incremental

Um pedido muda depois da compra: é aprovado, enviado, entregue e avaliado. Por isso a carga não só insere, ela atualiza.

1. A marca d'água guarda até quando os dados já foram carregados.
2. A carga pega só os pedidos que mudaram depois dela.
3. `INSERT ... ON CONFLICT DO UPDATE` insere os novos e atualiza os existentes.
4. A marca avança na mesma transação. Se algo falhar, nada fica pela metade.

O dataset é uma foto final, sem histórico de mudanças. O projeto **simula** esse histórico a partir das datas de cada pedido e carrega agosto de 2018 dia a dia.

## Testes automáticos

`python scripts/testar.py` roda 86 testes e termina com erro se algum falhar:

- **Carga (5):** contagens e valores iguais aos da origem, estado final dos pedidos, reexecução sem efeito e carga incremental idêntica à recarga completa.
- **Qualidade dos dados (27):** valores inválidos, registros órfãos, meses faltando e incoerências entre tabelas. Nota, datas, pagamento, categoria e cliente são refeitos a partir da origem, sem passar pela carga.
- **Painel (54):** cada medida DAX comparada com o SQL, no total e com os filtros de cada página, e valores em reais guardados em decimal exato. Uma medida nova sem teste também é falha.

A parte do painel precisa do `Olist.pbip` aberto no Power BI Desktop, no Windows. Sem ele, o resultado é "não testado", nunca "passou".

## Consultas de negócio

| Pergunta | Técnica | Resultado |
|---|---|---|
| [Quantos clientes voltam?](sql/analises/01_coorte_retencao.sql) | Coorte com window function e `FILTER` | [csv](docs/resultados/01_coorte_retencao.csv) |
| [Como a receita evolui?](sql/analises/02_receita_mensal.sql) | `LAG`, média móvel, acumulado | [csv](docs/resultados/02_receita_mensal.csv) |
| [O que mais vende em cada estado?](sql/analises/03_ranking_categoria_uf.sql) | `DENSE_RANK`, participação | [csv](docs/resultados/03_ranking_categoria_uf.csv) |
| [A receita depende de poucos vendedores?](sql/analises/04_curva_abc_vendedores.sql) | Soma acumulada (curva ABC) | [csv](docs/resultados/04_curva_abc_vendedores.csv) |
| [Quanto o atraso pesa na nota?](sql/analises/05_atraso_vs_nota.sql) | `PERCENTILE_CONT`, faixas | [csv](docs/resultados/05_atraso_vs_nota.csv) |
| [Que grupos de clientes existem?](sql/analises/06_rfm_clientes.sql) | RFM com `NTILE` | [csv](docs/resultados/06_rfm_clientes.csv) |
| [Quem vende toda semana sem falhar?](sql/analises/07_sequencia_vendas.sql) | Gaps and islands | [csv](docs/resultados/07_sequencia_vendas.csv) |

## Painel no Power BI

![Página de vendas do painel](docs/painel/vendas.png)

Três páginas sobre o mesmo modelo: vendas, [retenção](docs/painel/retencao.png) e [entrega](docs/painel/entrega.png). O painel lê views do schema `bi`, que já trazem as regras de negócio, então os números são os mesmos do SQL. Está em formato PBIP, com medidas DAX e páginas em texto, para as mudanças aparecerem no Git.

Para abrir, rode `build` e abra [powerbi/Olist.pbip](powerbi/Olist.pbip) no Power BI Desktop. Os dados não vão no arquivo: clique em Atualizar e entre com o usuário e a senha do banco.

O painel cobre só os meses completos (jan/2017 a ago/2018).

## Como rodar

Precisa de Docker e Python 3.9 ou mais novo. Não há pacotes para instalar.

```bash
python scripts/pipeline.py download   # baixa a base do Kaggle (45 MB)
python scripts/pipeline.py build      # sobe o banco, carrega e testa
python scripts/testar.py etl          # testa a carga e a qualidade dos dados
python scripts/pipeline.py analyses   # gera docs/resultados
python scripts/pipeline.py bench      # refaz as medições
```

Para abrir no DBeaver ou no Power BI: servidor `localhost`, porta `5433`, banco `olist`, usuário `olist`. A senha de teste está em [.env.example](.env.example).

## Limites

- A base vai de setembro de 2016 a outubro de 2018, mas só o período de janeiro de 2017 a agosto de 2018 tem meses completos. As análises mensais usam esse intervalo.
- `dim_customer` guarda só o endereço mais recente (SCD tipo 1). Afeta 250 das 96.096 pessoas, que compraram com mais de um CEP.
- Itens mais frete diferem do valor pago em mais de R$ 0,05 em 260 pedidos na origem. O modelo mantém os dois valores, sem corrigir.
- A relação entre atraso e nota é uma associação; os dados não provam a causa.

## Fonte

[Brazilian E-Commerce Public Dataset by Olist](https://www.kaggle.com/datasets/olistbr/brazilian-ecommerce), licença CC BY-NC-SA 4.0. Os CSVs originais não estão neste repositório.
