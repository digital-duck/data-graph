# data-graph user guide

data-graph (`dgr`) reads a semantic model written in [Apache Ossie](https://ossie.apache.org/) and turns it into a lineage
graph: source tables and columns at the bottom, datasets and fields above them, metrics on top. With the graph you can check the
model for gaps, ask what a metric is made of and what a change would break, profile the data behind it (read-only), and, with an
LLM, draft a model from a database or ask it questions. The design record is [docs/DEV/plan.md](../DEV/plan.md); this guide is for
using it.

## 1. Install and environment

```bash
pip install -e ".[dev]"      # from a checkout; registers the `dgr` command
pytest                       # 100+ tests; no network, no LLM
```

The package and its dependencies must be importable by the Python that runs `dgr` and `pytest`. On the author's machine that is the
`graf` conda environment (`conda activate graf`). Under another Python, `pytest` stops at collection with
`ModuleNotFoundError: datagraf`, then `zinet`, until `pip install -e ".[dev]"` has run there.

Every command takes a model file. Both Ossie shapes are read: the released 0.1.1 and the 0.3.0 draft. The examples below use
`tests/fixtures/ossie/tpcds_semantic_model.yaml` and `examples/chinook.semantic_model.yaml`, and run from the repository root.

## 2. Reading a model

```bash
dgr show examples/chinook.semantic_model.yaml
```

Prints the counts (datasets, fields, metrics, joins) and each dataset with its source, key and metrics. Joins are many-to-one:
the `from` side holds the foreign key.

```bash
dgr lineage tests/fixtures/ossie/tpcds_semantic_model.yaml total_sales
```

What a metric or field is made of, down to the source columns:

```
metric:total_sales  = SUM(store_sales.ss_ext_sales_price)
  field:store_sales.ss_ext_sales_price
    column:tpcds.public.store_sales.ss_ext_sales_price
    ...
1 source column(s): tpcds.public.store_sales.ss_ext_sales_price
```

```bash
dgr impact tests/fixtures/ossie/tpcds_semantic_model.yaml store_sales.ss_quantity
```

The other direction: what depends on a column, field or dataset, and how many metrics a change to it can break.

A name can be a metric (`total_sales`), a dataset-scoped metric or field (`store_sales.total_quantity`), a dataset, or a node id
(`column:tpcds.public.store_sales.ss_quantity`). A name that matches several nodes is refused, listing them.

## 3. Checking a model

```bash
dgr validate tests/fixtures/ossie/tpcds_semantic_model.yaml     # the JSON Schema for the file's version, then the checks
dgr check tests/fixtures/ossie/flights.semantic_model.yaml      # the checks only, without the schema
```

Each problem is printed as `severity CODE node: message`. `--strict` on `validate` makes warnings fail too.

**Exit codes.** `0` ok; `1` the model has errors (or, for `ask`, an unchecked answer; for `profile`, a field or metric that does
not run); `2` a usage or load error.

**Problem codes.** An error means the model is wrong; a warning means a gap.

| Code | Severity | Meaning, and what to do |
|---|---|---|
| `SCHEMA` | error | The document breaks the Ossie JSON Schema for its version; the message says where. Fix the field named. |
| `UNKNOWN_VERSION` | warning | No bundled schema for this `version`; the schema was not checked. |
| `UNKNOWN_REFERENCE` | error | An expression names a field, metric or dataset that does not exist. Fix the name, or declare what it names. |
| `OPAQUE_EXPRESSION` | warning | An expression is in a SQL dialect that is not read here, so its lineage is unknown. Add an `ANSI_SQL` or `sql` form. |
| `SQL_PARSE` | warning | An expression does not parse as SQL; its lineage is incomplete. |
| `DUPLICATE_NAME` | error | A dataset, a field of one dataset, or a model metric is declared twice. |
| `UNKNOWN_KEY` | error (0.1.x: warning) | A `primary_key` names something that is not a field of the dataset. |
| `UNKNOWN_DATASET` | error | A relationship's `from` or `to` names a dataset that is not declared. |
| `UNKNOWN_FIELD` | error | A relationship's `from_columns` or `to_columns` names a field the dataset does not have. |
| `JOIN_ARITY` | error | A relationship has a different number of `from_columns` and `to_columns`. |
| `JOIN_NOT_ON_KEY` | warning | A relationship's `to_columns` are not the target's primary key; the join may multiply rows. |
| `NO_JOIN_PATH` | error | A model metric uses two datasets that no chain of relationships joins. Add the relationship. |
| `METRIC_CYCLE` | error | Metrics depend on one another in a cycle (`m1` uses `m2`, `m2` uses `m1`); the message lists them. Break the loop. |
| `AMBIGUOUS_SOURCE` | warning | Two datasets have different sources with the same last name (`sales.orders`, `archive.orders`); `ask` and `profile` would read both as one table. Rename or qualify one. |
| `UNDESCRIBED` | warning | A metric has no description or `ai_context`. |
| `UNJOINED_DATASET` | warning | A dataset takes part in no relationship, so it cannot be joined to the others. |
| `NO_METRICS` | warning | The model defines no metrics. |

## 4. Exporting and drawing

```bash
dgr export examples/chinook.semantic_model.yaml --format zinet -o /tmp/chinook.graph.yaml    # or --format json
dgr render examples/chinook.semantic_model.yaml --format mermaid                              # or ascii; html, svg and png need -o
```

`export` writes the graph for [zinet](https://github.com/digital-duck/zinet): sources and columns as primitives, the rest as
concepts, the model as the one application. `render` draws it; `svg` and `png` need Graphviz.

## 5. Profiling the data

`profile` runs against a SQLite file, opened read-only. To try it, build a small database:

```bash
python - <<'EOF'
import sqlite3
con = sqlite3.connect("/tmp/shop.sqlite3")
con.executescript("""
CREATE TABLE IF NOT EXISTS customers (id INTEGER PRIMARY KEY, name TEXT NOT NULL, country TEXT);
CREATE TABLE IF NOT EXISTS orders (id INTEGER PRIMARY KEY, customer_id INTEGER REFERENCES customers(id), qty INTEGER);
INSERT OR REPLACE INTO customers VALUES (1,'Ann','FR'), (2,'Bo','US');
INSERT OR REPLACE INTO orders VALUES (1,1,2), (2,1,1), (3,2,4);
""")
con.commit()
EOF
dgr draft --sqlite /tmp/shop.sqlite3 -o /tmp/shop.semantic_model.yaml     # a skeleton from the catalogue
dgr profile /tmp/shop.semantic_model.yaml --sqlite /tmp/shop.sqlite3      # rows, nulls, distinct values, ranges
```

`draft` without a model writes datasets, fields (with types), keys and one relationship per foreign key, and no descriptions or
metrics. `profile` gives, per dataset, the row count; per field the distinct count, nulls, minimum and maximum; and each
dataset-scoped metric's value. A field or metric whose SQL does not run reports its error and makes the command exit 1.
Distinct counts, minimum and maximum look at the first million rows of a larger table.

**Limits.** Every query data-graph runs (a model's SQL, a benchmark's, a semantic model's own expressions) is bounded: at most
`row_limit` rows are fetched, a query is stopped after 30 seconds, and it is stopped when less than 1 GiB is free where
SQLite writes temporary files. A recursive CTE with no stop condition is refused before it runs.

## 6. With a model: `draft --enrich` and `ask`

These run GraphLang recipes and call a model (`--llm ADAPTER[:MODEL]`, default `claude_cli`; `ollama:llama3.2` runs locally).
They are not run by the tests, which use a scripted model.

```bash
dgr draft --sqlite /tmp/shop.sqlite3 --enrich -o /tmp/shop.enriched.semantic_model.yaml    # needs a model
dgr ask /tmp/shop.enriched.semantic_model.yaml "units ordered per country" --sqlite /tmp/shop.sqlite3    # needs a model
```

**`draft --enrich`.** The model may add descriptions, synonyms, dimensions and metrics. It may not change datasets, sources,
fields, keys or relationships; a program checks that, checks the schema and the model, and runs every dataset metric on the data.
A failed check goes back to the model up to `--max-repairs` times. The file is written only if it passes, and only where the
policy allows: an absolute `.yaml` or `.yml` path under your home or the temporary folder, none of whose parts below it starts
with a dot (so not `~/.bashrc`), and never over an existing file unless you pass `--overwrite`. The same rules are checked again
when the file is written.

**`ask`.** The model sees only the datasets the question needs: the ones it names, plus the datasets on the join paths between
them (`--scope all` shows everything). Its SQL must be one read-only statement over real tables and columns, and it must run.
Joins that are not declared relationships are shown as warnings. A failure goes back to the model, and the report says `CHECKED`
or `FAILED`; a program decides which, never the model. Exit `0` means `CHECKED`.

**`bench`.** `dgr bench benchmarks/chinook/questions.yaml --sqlite chinook.sqlite3` runs `ask` on each question of a file and
scores each answer by running it against the reference queries. Results on Chinook are in
[benchmarks/chinook](../../benchmarks/chinook/README.md).

## 7. From Python

```python
import datagraf as dg

model = dg.load("examples/chinook.semantic_model.yaml")
G = dg.build(model)                        # a networkx DiGraph; G.graph["problems"] holds what could not be resolved
```

See the README for more.
