"""Testes automáticos do projeto. Sai com código 0 só se tudo passou.

  python scripts/testar.py            tudo
  python scripts/testar.py etl        carga: origem x DW, incremental x completa, qualidade dos dados
  python scripts/testar.py painel     medidas DAX do Power BI x SQL, com e sem filtros (Olist.pbip aberto)

Códigos de saída: 0 passou, 1 falhou, 2 não deu para testar (não conta como aprovado).
"""
import csv, io, json, re, subprocess, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PSQL = ["docker", "compose", "exec", "-T", "db", "psql", "-U", "olist", "-d", "olist", "-q", "-v", "ON_ERROR_STOP=1"]
TMDL = ROOT / "powerbi/Olist.SemanticModel/definition/tables/Medidas.tmdl"


class NaoTestado(Exception):
    pass


def psql(sql=None, file=None, args=()):
    r = subprocess.run(PSQL + list(args) + (["-f", file] if file else []), input=sql, capture_output=True,
                       text=True, encoding="utf-8", cwd=ROOT)
    if r.returncode and re.search(r"not running|docker API|Cannot connect|No such container", r.stderr):
        raise NaoTestado("o banco não está no ar: ligue o Docker Desktop e rode docker compose up -d")
    return r


def tabela(sql):
    r = psql(sql, args=["--csv"])
    if r.returncode:
        raise RuntimeError(r.stderr.strip())
    return list(csv.DictReader(io.StringIO(r.stdout)))


def testar_etl():
    r = psql(file="/sql/05_testes.sql")
    feitos = re.findall(r"(OK \d: .*)", r.stderr)
    out = [(t, None) for t in feitos]
    if r.returncode:
        erro = re.search(r"(?:ERROR|ERRO):\s*(.*)", r.stderr)
        out.append((f"05_testes.sql, depois de {len(feitos)} de 5", erro.group(1) if erro else r.stderr[-300:]))
    elif len(feitos) != 5:
        out.append(("05_testes.sql", f"esperava 5 testes, rodaram {len(feitos)}"))
    q = psql(file="/sql/08_qualidade.sql", args=["--csv"])
    if q.returncode:
        return out + [("08_qualidade.sql", q.stderr.strip()[-300:])]
    return out + [("nenhum caso de " + l["teste"], None if l["falhas"] == "0" else f"{l['falhas']} casos")
                  for l in csv.DictReader(io.StringIO(q.stdout))]


# O esperado sai direto do dw, não das views bi, para um erro nas views também aparecer.
PERIODO = "purchase_date >= '2017-01-01' AND purchase_date < '2018-09-01'"
ENTREGUE = "o.status = 'delivered' AND o.delivered_at IS NOT NULL"
VENDA = "o.status NOT IN ('canceled', 'unavailable') AND o.items_qty > 0"
MEDIDAS = {
    "Receita": f"sum(o.items_value) FILTER (WHERE {VENDA})",
    "Pedidos Vendidos": f"count(*) FILTER (WHERE {VENDA})",
    "Ticket Médio": f"sum(o.items_value) FILTER (WHERE {VENDA}) / nullif(count(*) FILTER (WHERE {VENDA}), 0)",
    "Pedidos Entregues": f"count(*) FILTER (WHERE {ENTREGUE})",
    "% Entregas com Atraso": f"count(*) FILTER (WHERE {ENTREGUE} AND o.delivered_at::date > o.estimated_date)::float8 / nullif(count(*) FILTER (WHERE {ENTREGUE}), 0)",
    "Dias até a Entrega (mediana)": f"percentile_cont(0.5) WITHIN GROUP (ORDER BY o.delivery_days) FILTER (WHERE {ENTREGUE})",
    "Nota Média": f"avg(o.review_score) FILTER (WHERE {ENTREGUE})",
}
RET = ["Clientes da Coorte", "% Clientes que Voltaram", "% Retenção"]
MM = "Receita Média Móvel 3M"
DINHEIRO = {("Itens", "Valor"), ("Pedidos", "Valor Itens")}
FAIXA = ["Pedidos Entregues", "Nota Média"]
FILTROS = {"sem filtro": [], "por ano": ["ano"], "por estado": ["uf"], "por ano e estado": ["ano", "uf"], "por mês": ["mes"]}
SQL_COL = {"ano": "extract(year FROM o.purchase_date)::int", "uf": "c.state", "mes": "date_trunc('month', o.purchase_date)::date"}
DAX_COL = {"ano": "'Calendário'[Ano]", "uf": "Clientes[UF]", "mes": "'Calendário'[Mês]"}

COORTES = """
WITH m AS (SELECT DISTINCT o.customer_key, c.state AS uf, date_trunc('month', o.purchase_date)::date AS mes
           FROM dw.fact_orders o JOIN dw.dim_customer c USING (customer_key)
           WHERE o.status NOT IN ('canceled', 'unavailable') AND o.items_qty > 0 AND o.purchase_date < '2018-09-01'),
     p AS (SELECT customer_key, min(mes) AS coorte FROM m GROUP BY 1),
     a AS (SELECT m.customer_key, m.uf, p.coorte, (extract(year FROM m.mes) - extract(year FROM p.coorte)) * 12
                  + extract(month FROM m.mes) - extract(month FROM p.coorte) AS n
           FROM m JOIN p USING (customer_key) WHERE p.coorte >= '2017-01-01')
"""


def dax_dim(cols, medidas):
    campos = ", ".join(f'"{m}", [{m}]' for m in medidas)
    if not cols:
        return f"EVALUATE ROW ( {campos} )"
    return f"EVALUATE SUMMARIZECOLUMNS ( {', '.join(DAX_COL.get(c, c) for c in cols)}, {campos} )"


def consultar_dax(consultas):
    with tempfile.TemporaryDirectory() as d:
        ent, sai = Path(d) / "q.json", Path(d) / "r.json"
        ent.write_text(json.dumps(consultas, ensure_ascii=False), encoding="utf-8")
        r = subprocess.run(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(ROOT / "scripts/dax.ps1"),
                            "-Queries", str(ent), "-Out", str(sai)], capture_output=True, text=True, errors="replace")
        if r.returncode == 3:
            raise NaoTestado("abra powerbi/Olist.pbip em uma única janela do Power BI Desktop, com os dados carregados")
        if r.returncode:
            raise RuntimeError(r.stderr.strip()[:600])
        # Linhas viram listas na ordem das colunas, porque o nome varia entre [Medida] e Tabela[Coluna].
        return {k: [list(l.values()) for l in v] for k, v in json.loads(sai.read_text(encoding="utf-8")).items()}


def comparar(nome, medidas, nchaves, dax, sql):
    """Uma linha de resultado por medida. Vazio e zero são equivalentes: o Power BI omite combinações sem linhas."""
    chave = lambda l: tuple(str(x) for x in l[:nchaves])
    d, s = {chave(l): l[nchaves:] for l in dax}, {chave(l): l[nchaves:] for l in sql}
    if not s:
        return [(nome, "o SQL não devolveu nenhuma linha")]
    out = []
    for i, m in enumerate(medidas):
        tol = 1e-7 if m.startswith("%") else 1e-3
        dif = []
        for k in sorted(d.keys() | s.keys()):
            a, b = (float(x[k][i] or 0) if k in x else 0.0 for x in (d, s))
            if abs(a - b) > tol:
                dif.append(f"{' '.join(k) or 'total'}: painel {a:.10g}, SQL {b:.10g}")
        out.append((f"{m} {nome} ({len(s)} valores)", f"{len(dif)} diferentes; ex.: {'; '.join(dif[:3])}" if dif else None))
    return out


def medidas_do_arquivo():
    """Nome -> expressão, sem espaços, das medidas gravadas no projeto."""
    out, nome = {}, None
    for l in TMDL.read_text(encoding="utf-8").splitlines():
        m = re.match(r"\tmeasure (?:'((?:[^']|'')+)'|(\S+)) =(.*)", l)
        if m:
            nome = (m[1] or m[2]).replace("''", "'")
            out[nome] = m[3]
        elif nome and l.startswith("\t\t\t"):
            out[nome] += l
        else:
            nome = None
    return {k: re.sub(r"\s|```", "", v) for k, v in out.items()}


def tipos_do_arquivo():
    """Tipo gravado no projeto para cada coluna de dinheiro."""
    out = {}
    for t, c in DINHEIRO:
        m = re.search(rf"^\tcolumn '?{c}'?\s*\n(?:\t\t.*\n)*?\t\tdataType: (\w+)", (TMDL.parent / f"{t}.tmdl").read_text(encoding="utf-8"), re.M)
        out[t, c] = m[1] if m else "não encontrada"
    return out


def testar_painel(prefixo_dax=""):
    arquivo = medidas_do_arquivo()
    cobertas = set(MEDIDAS) | set(RET) | {MM}
    out = [("toda medida do modelo tem teste", None if set(arquivo) == cobertas else
            f"sem teste: {sorted(set(arquivo) - cobertas)}; teste sem medida: {sorted(cobertas - set(arquivo))}")]
    q = {n: dax_dim(c, MEDIDAS) for n, c in FILTROS.items()}
    q["mm"] = dax_dim(["mes"], [MM])
    q["mm_uf"] = dax_dim(["uf", "mes"], [MM])
    q["categoria"] = dax_dim(["Produtos[Categoria]"], ["Receita"])
    q["categoria_filtros"] = dax_dim(["Produtos[Categoria]", "ano", "uf"], ["Receita"])
    q["faixa"] = dax_dim(["Pedidos[Faixa de Atraso]"], FAIXA)
    q["faixa_filtros"] = dax_dim(["Pedidos[Faixa de Atraso]", "ano", "uf"], FAIXA)
    q["ret_total"] = dax_dim([], RET[:2])
    q["ret_uf"] = dax_dim(["uf"], RET[:2])
    q["ret_n"] = dax_dim(["'Retenção'[Meses Depois]"], RET[2:])
    q["ret_celula"] = dax_dim(["'Retenção'[Coorte]", "'Retenção'[Meses Depois]"], RET[2:])
    q["ret_uf_n"] = dax_dim(["uf", "'Retenção'[Meses Depois]"], RET[2:])
    q["ret_uf_celula"] = dax_dim(["uf", "'Retenção'[Coorte]", "'Retenção'[Meses Depois]"], RET[2:])
    q = {k: prefixo_dax + v for k, v in q.items()}
    q["modelo"] = "SELECT [Name], [Expression] FROM $SYSTEM.TMSCHEMA_MEASURES"
    q["tabelas"] = "SELECT [ID], [Name] FROM $SYSTEM.TMSCHEMA_TABLES"
    q["colunas"] = "SELECT [TableID], [ExplicitName], [ExplicitDataType] FROM $SYSTEM.TMSCHEMA_COLUMNS"
    dax = consultar_dax(q)

    aberto = {n: re.sub(r"\s", "", e) for n, e in dax["modelo"]}
    dif = sorted(k for k in arquivo.keys() | aberto.keys() if arquivo.get(k) != aberto.get(k))
    out.append(("medidas abertas no Power BI iguais às do arquivo", f"diferentes: {dif}" if dif else None))

    # Dinheiro em decimal exato (código 10 no modelo), nunca em double: o Power BI já trocou o tipo sozinho ao salvar.
    tabelas = dict(dax["tabelas"])
    aberto = {(tabelas.get(t), c): "decimal" if tipo == 10 else f"código {tipo}" for t, c, tipo in dax["colunas"]}
    erros = [f"{t}[{c}] no {onde}: {tipos.get((t, c), 'não encontrada')}" for onde, tipos in (("arquivo", tipos_do_arquivo()), ("Power BI", aberto))
             for t, c in sorted(DINHEIRO) if tipos.get((t, c)) != "decimal"]
    out.append(("colunas de dinheiro em decimal exato", "; ".join(erros) or None))

    linhas = lambda sql: [[v if v != "" else None for v in l.values()] for l in tabela(sql)]
    base = "FROM dw.fact_orders o JOIN dw.dim_customer c USING (customer_key) WHERE o." + PERIODO.replace("AND purchase", "AND o.purchase")
    for n, cols in FILTROS.items():
        sel = [f"{SQL_COL[c]} AS {c}" for c in cols] + [f"{e} AS m{i}" for i, e in enumerate(MEDIDAS.values())]
        grupo = f" GROUP BY {', '.join(str(i + 1) for i in range(len(cols)))}" if cols else ""
        out += comparar(n, list(MEDIDAS), len(cols), dax[n], linhas(f"SELECT {', '.join(sel)} {base}{grupo}"))
    out += comparar("por mês", [MM], 1, dax["mm"], linhas(
        f"SELECT mes, CASE WHEN count(*) OVER w = 3 THEN avg(r) OVER w END FROM (SELECT {SQL_COL['mes']} AS mes, sum(o.items_value) FILTER (WHERE {VENDA}) AS r {base} GROUP BY 1) x "
        "WINDOW w AS (ORDER BY mes ROWS BETWEEN 2 PRECEDING AND CURRENT ROW)"))
    out += comparar("por estado e mês", [MM], 2, dax["mm_uf"], linhas(
        f"SELECT uf, mes, CASE WHEN count(*) OVER w = 3 THEN avg(r) OVER w END FROM (SELECT c.state AS uf, {SQL_COL['mes']} AS mes, sum(o.items_value) FILTER (WHERE {VENDA}) AS r {base} GROUP BY 1, 2) x "
        "WINDOW w AS (PARTITION BY uf ORDER BY mes RANGE BETWEEN interval '2 months' PRECEDING AND CURRENT ROW)"))
    categoria = ("SELECT replace(category, '_', ' ') AS cat{} , sum(price) FROM dw.v_sales JOIN dw.dim_product USING (product_key) "
                 f"JOIN dw.dim_customer USING (customer_key) WHERE {PERIODO} GROUP BY {{}}")
    out += comparar("por categoria", ["Receita"], 1, dax["categoria"], linhas(categoria.format("", "1")))
    out += comparar("por categoria, ano e estado", ["Receita"], 3, dax["categoria_filtros"], linhas(
        categoria.format(", extract(year FROM purchase_date)::int AS ano, state", "1, 2, 3")))
    faixa = ("SELECT CASE WHEN d <= 0 THEN 'No prazo' WHEN d <= 3 THEN '1 a 3 dias' WHEN d <= 7 THEN '4 a 7 dias' ELSE 'Mais de 7 dias' END AS faixa{}, count(*), avg(review_score) "
             f"FROM (SELECT o.review_score, o.delivered_at::date - o.estimated_date AS d, {SQL_COL['ano']} AS ano, c.state AS uf {base} AND {ENTREGUE}) x GROUP BY {{}}")
    out += comparar("por faixa de atraso", FAIXA, 1, [l for l in dax["faixa"] if l[0]], linhas(faixa.format("", "1")))
    out += comparar("por faixa, ano e estado", FAIXA, 3, [l for l in dax["faixa_filtros"] if l[0]], linhas(faixa.format(", ano, uf", "1, 2, 3")))
    ret = "count(*) FILTER (WHERE n = 0), count(DISTINCT customer_key) FILTER (WHERE n > 0)::float8 / count(DISTINCT customer_key) AS v"
    out += comparar("sem filtro", RET[:2], 0, dax["ret_total"], linhas(f"{COORTES} SELECT {ret} FROM a"))
    out += comparar("por estado", RET[:2], 1, dax["ret_uf"], linhas(f"{COORTES} SELECT uf, {ret} FROM a GROUP BY 1"))
    grade = COORTES + """, b AS (SELECT uf, coorte, count(*) AS n0 FROM a WHERE n = 0 GROUP BY 1, 2),
      v AS (SELECT uf, coorte, n, count(*) AS v FROM a GROUP BY 1, 2, 3),
      g AS (SELECT b.uf, b.coorte, k.n, n0, coalesce(v.v, 0) AS v
            FROM b CROSS JOIN generate_series(0, 19) k(n) LEFT JOIN v ON (v.uf, v.coorte, v.n) = (b.uf, b.coorte, k.n)
            WHERE b.coorte + make_interval(months => k.n) < '2018-09-01') """
    out += comparar("por meses depois", RET[2:], 1, dax["ret_n"], linhas(grade + "SELECT n, sum(v)::float8 / sum(n0) FROM g GROUP BY 1"))
    out += comparar("por coorte e mês", RET[2:], 2, dax["ret_celula"], linhas(grade + "SELECT coorte, n, sum(v)::float8 / sum(n0) FROM g GROUP BY 1, 2"))
    out += comparar("por estado e meses depois", RET[2:], 2, dax["ret_uf_n"], linhas(grade + "SELECT uf, n, sum(v)::float8 / sum(n0) FROM g GROUP BY 1, 2"))
    out += comparar("por estado, coorte e mês", RET[2:], 3, dax["ret_uf_celula"], linhas(grade + "SELECT uf, coorte, n, v::float8 / n0 FROM g"))
    return out


def main(partes):
    falhas = pendencias = total = 0
    for nome, f in partes:
        print(f"\n== {nome}")
        try:
            res = f()
        except NaoTestado as e:
            print(f"NÃO TESTADO  {e}")
            pendencias += 1
            continue
        except Exception as e:
            res = [("execução dos testes", str(e))]
        for t, erro in res:
            print(f"FALHOU  {t}: {erro}" if erro else f"ok      {t}")
        total += len(res)
        falhas += sum(1 for _, e in res if e)
    print(f"\n{total - falhas} de {total} testes passaram" + (f"; {pendencias} parte(s) NÃO testada(s)" if pendencias else ""))
    return 1 if falhas else 2 if pendencias else 0


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8")
    opcoes = {"etl": testar_etl, "painel": testar_painel}
    if any(a not in opcoes for a in sys.argv[1:]):
        sys.exit(__doc__)
    sys.exit(main([(k, f) for k, f in opcoes.items() if k in sys.argv[1:] or len(sys.argv) == 1]))
