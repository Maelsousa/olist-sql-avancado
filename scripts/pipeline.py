"""Executa o projeto. Só usa a biblioteca padrão do Python; o SQL roda no psql do container.

  python scripts/pipeline.py download   baixa a base da Olist do Kaggle (45 MB)
  python scripts/pipeline.py build      cria as camadas, roda a carga e os testes
  python scripts/pipeline.py analyses   salva as consultas de negócio em docs/resultados
  python scripts/pipeline.py bench      mede índices e carga incremental em docs/benchmark.md
"""
import json, re, statistics, subprocess, sys, urllib.request, zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
URL = "https://www.kaggle.com/api/v1/datasets/download/olistbr/brazilian-ecommerce"
PSQL = ["docker", "compose", "exec", "-T", "db", "psql", "-U", "olist", "-d", "olist", "-q", "-v", "ON_ERROR_STOP=1"]
RUNS = 7


def psql(sql=None, file=None, args=()):
    cmd = PSQL + list(args) + (["-f", file] if file else [])
    r = subprocess.run(cmd, input=sql, capture_output=True, text=True, encoding="utf-8", cwd=ROOT)
    if r.returncode:
        sys.exit(f"Falhou: {file or 'consulta'}\n{r.stdout}\n{r.stderr}")
    return r


def download():
    raw = ROOT / "data" / "raw"
    raw.mkdir(parents=True, exist_ok=True)
    zip_path = ROOT / "data" / "olist.zip"
    urllib.request.urlretrieve(URL, zip_path)
    with zipfile.ZipFile(zip_path) as z:
        z.extractall(raw)
    print(f"{len(list(raw.glob('*.csv')))} CSVs em {raw}")


def build():
    subprocess.run(["docker", "compose", "up", "-d", "--wait"], cwd=ROOT, check=True)
    for name in ("01_raw", "02_dw", "03_etl", "04_carga", "05_testes", "07_bi"):
        r = psql(file=f"/sql/{name}.sql")
        print(f"== {name}")
        print(r.stdout.strip() or "\n".join(re.findall(r"OK \d.*", r.stderr)) or "ok")


def analyses():
    out = ROOT / "docs" / "resultados"
    out.mkdir(parents=True, exist_ok=True)
    for f in sorted((ROOT / "sql" / "analises").glob("*.sql")):
        csv = psql(file=f"/sql/analises/{f.name}", args=["--csv"]).stdout
        (out / f"{f.stem}.csv").write_text(csv, encoding="utf-8", newline="\n")
        print(f"{f.stem}: {len(csv.splitlines()) - 1} linhas")


def measure(query):
    """Mediana de RUNS execuções, depois de uma de aquecimento que é descartada."""
    out = psql("".join(f"EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) {query};\n" for _ in range(RUNS + 1)), args=["-At"]).stdout
    plans, pos, dec = [], 0, json.JSONDecoder()
    while pos < len(out.rstrip()):
        obj, end = dec.raw_decode(out, pos)
        plans.append(obj[0])
        pos = end + len(out[end:]) - len(out[end:].lstrip())
    plans = plans[1:]
    nodes = []

    def walk(n):
        nodes.append(n["Node Type"] + (f" ({n['Index Name']})" if "Index Name" in n else ""))
        for c in n.get("Plans", []):
            walk(c)
    walk(plans[-1]["Plan"])
    top = plans[-1]["Plan"]
    scan = next(n for n in reversed(nodes) if "Scan" in n)
    return statistics.median(p["Execution Time"] for p in plans), top["Shared Hit Blocks"] + top["Shared Read Blocks"], scan


def rows(query):
    return psql(f"COPY ({query}) TO STDOUT;").stdout


CASES = [
    ("Histórico de compras de um cliente",
     "SELECT order_id, purchase_date, price FROM bench.items WHERE customer_key = {customer} ORDER BY purchase_date DESC, order_id, item_number",
     None, "CREATE INDEX items_customer ON bench.items (customer_key, purchase_date DESC)", "items_customer"),
    ("Receita diária de um mês",
     "SELECT purchase_date, sum(price) FROM bench.items WHERE purchase_date >= '2018-03-01' AND purchase_date < '2018-04-01' "
     "AND status NOT IN ('canceled','unavailable') GROUP BY purchase_date ORDER BY purchase_date",
     None, "CREATE INDEX items_date_cover ON bench.items (purchase_date) INCLUDE (price) WHERE status NOT IN ('canceled','unavailable')",
     "items_date_cover"),
    ("Últimas 3 vendas de cada vendedor de uma lista",
     "SELECT seller_key, order_id, item_number, purchase_date FROM (SELECT *, row_number() OVER (PARTITION BY seller_key "
     "ORDER BY purchase_date DESC, order_id, item_number) rn FROM bench.items) x WHERE rn <= 3 AND seller_key BETWEEN 1 AND 100 "
     "ORDER BY seller_key, rn",
     "SELECT s.seller_key, i.order_id, i.item_number, i.purchase_date FROM generate_series(1, 100) s(seller_key) CROSS JOIN LATERAL "
     "(SELECT order_id, item_number, purchase_date FROM bench.items b WHERE b.seller_key = s.seller_key "
     "ORDER BY purchase_date DESC, order_id, item_number LIMIT 3) i ORDER BY s.seller_key, i.purchase_date DESC, i.order_id, i.item_number",
     "CREATE INDEX items_seller_recent ON bench.items (seller_key, purchase_date DESC, order_id, item_number)", "items_seller_recent"),
]

def bench_load():
    """Um dia novo (15/08/2018): incremental contra recarga completa. Cada medição é desfeita com ROLLBACK."""
    def timed(call, n):
        block = f"BEGIN;\n{call}\nSELECT duration_ms, orders_processed FROM etl.load_run ORDER BY run_id DESC LIMIT 1;\nROLLBACK;\n"
        got = [l.split("|") for l in psql(block * (n + 1), args=["-At"]).stdout.split()]
        return statistics.median(float(ms) for ms, _ in got[1:]), int(got[0][1])
    psql("CALL etl.full_reload('2018-08-14 23:59:59');")
    psql("VACUUM ANALYZE;")
    until = "'2018-08-15 23:59:59'"
    try:
        inc = timed(f"CALL etl.load_until({until});", RUNS)
        full = timed(f"CALL etl.full_reload({until});", 3)
    finally:  # devolve o DW ao estado final
        psql("CALL etl.load_until('2018-12-31 23:59:59');")
        psql("VACUUM ANALYZE;")
    return inc, full


def bench():
    psql(file="/sql/06_bench_setup.sql")
    n = int(rows("SELECT count(*) FROM bench.items"))
    # Cliente com mais itens, para a consulta não ser trivial.
    customer = rows("SELECT customer_key FROM bench.items GROUP BY 1 ORDER BY count(*) DESC, 1 LIMIT 1").strip()
    table = []
    for title, before, after, ddl, index in CASES:
        before = before.format(customer=customer)
        after = (after or before).format(customer=customer)
        expected = rows(before)
        t0, b0, s0 = measure(before)
        psql(ddl + ";")
        psql("VACUUM ANALYZE bench.items;")
        t1, b1, s1 = measure(after)
        if rows(after) != expected:
            sys.exit(f"Resultado mudou depois da otimização: {title}")
        size = rows(f"SELECT pg_size_pretty(pg_relation_size('bench.{index}'))").strip()
        table.append((title, t0, t1, b0, b1, s0, s1, size, ddl))
        print(f"{title}: {t0:.2f} ms -> {t1:.2f} ms")
    psql("DROP SCHEMA bench CASCADE;")
    (inc, inc_n), (full, full_n) = bench_load()
    print(f"carga de um dia: completa {full:.0f} ms, incremental {inc:.0f} ms")

    fmt = lambda v, d=1: f"{v:,.{d}f}".replace(",", "_").replace(".", ",").replace("_", ".")
    md = ["# Medições de desempenho", "",
          "Gerado por `python scripts/pipeline.py bench`. Os tempos variam conforme a máquina.", "",
          "## Índices", "",
          f"Base sintética de {fmt(n, 0)} linhas (itens reais repetidos 20 vezes). Antes: só a chave primária. "
          f"Tempo: mediana de {RUNS} execuções do `EXPLAIN ANALYZE`, com cache aquecido. "
          "O script confere que o resultado da consulta é idêntico antes e depois.", "",
          "| Consulta | Antes | Depois | Ganho | Blocos lidos | Acesso antes | Acesso depois | Tamanho do índice |",
          "|---|---:|---:|---:|---:|---|---|---:|"]
    for t, t0, t1, b0, b1, s0, s1, size, _ in table:
        md.append(f"| {t} | {fmt(t0)} ms | {fmt(t1, 2)} ms | {fmt(t0 / t1, 0)}x | {fmt(b0, 0)} → {fmt(b1, 0)} | {s0} | {s1} | {size} |")
    md += ["", "Índices criados:", "", "```sql"] + [r[-1] + ";" for r in table] + ["```", "",
           "Na terceira consulta mudou também o SQL: de `row_number()` sobre a tabela para `LATERAL ... LIMIT 3` por vendedor.", "",
           "## Carga incremental", "", "Dados reais, chegada de um dia novo (15/08/2018).", "",
           "| Estratégia | Pedidos processados | Tempo (mediana) |", "|---|---:|---:|",
           f"| Recarga completa | {fmt(full_n, 0)} | {fmt(full, 0)} ms |",
           f"| Incremental | {fmt(inc_n, 0)} | {fmt(inc, 0)} ms |", "", f"Ganho: {fmt(full / inc, 0)}x.", ""]
    (ROOT / "docs" / "benchmark.md").write_text("\n".join(md), encoding="utf-8", newline="\n")


if __name__ == "__main__":
    steps = {f.__name__: f for f in (download, build, analyses, bench)}
    if len(sys.argv) != 2 or sys.argv[1] not in steps:
        sys.exit(__doc__)
    sys.stdout.reconfigure(encoding="utf-8")
    steps[sys.argv[1]]()
