# Energy Transition Tracker

**Will countries deliver the renewable power they promised for 2030?**

Most energy dashboards describe the past: how much of a country's electricity came from solar or wind last year. This project asks a forward-looking, decision-relevant question. It combines each country's national 2030 renewable target with probabilistic forecasts built from monthly generation data, and estimates the **probability that each country meets its own target**, with honest uncertainty.

> **Live site:** <https://tucoteixeira.github.io/projects/energy-transition/> (rebuilt monthly from this pipeline).
>
> Status: **work in progress**. Pipeline, models and the first dashboard pages are live; Power BI report is next (see [Roadmap](#roadmap)).

## What it delivers

| Output | Question it answers |
| --- | --- |
| Global overview | How is the world's electricity mix changing, month by month? |
| Target tracker | Which countries are on track for their 2030 renewable targets, and how likely are they to make it? |
| Country pages | Mix, carbon intensity, seasonality, structural breaks and a 2030 forecast with prediction intervals |
| Technical report | Methods, assumptions, model diagnostics and limitations |

## Architecture

```mermaid
flowchart LR
    A[Ember API<br/>OWID, World Bank] -->|Python ingestion<br/>monthly| B[(Bronze<br/>Parquet)]
    B -->|dbt-duckdb<br/>tested models| C[(Silver / Gold<br/>DuckDB)]
    C --> D[Statistical models<br/>R + Quarto]
    D --> E[Dashboard<br/>Quarto on GitHub Pages]
    C --> F[Power BI report<br/>.pbix]
```

- **Orchestration:** GitHub Actions runs the pipeline on a monthly schedule. The same steps are also defined as an Apache Airflow DAG (`airflow/`) that runs locally with Docker Compose. Business logic lives in plain Python functions, so the orchestrator is swappable.
- **Storage:** immutable Parquet snapshots partitioned by load date (every published number is traceable to the API snapshot it came from), modelled in DuckDB.
- **Transformation and data quality:** dbt-duckdb with schema and business-rule tests. A failed test stops the publish step, so the dashboard keeps the last good version.
- **Ingestion safeguards:** retries with exponential backoff, response-contract validation (schema drift fails loudly), atomic writes, refusal to overwrite data with empty snapshots, API key read from the environment and never logged.

## Statistical approach (planned)

- STL decomposition to separate trend from seasonality (solar peaks in summer, hydro follows rainfall).
- Change-point detection to date when each country's solar and wind build-out accelerated.
- ETS / ARIMA forecasts to 2030 with 80% and 95% prediction intervals, validated with time-series cross-validation.
- Probability of meeting each national target, estimated from simulated forecast paths.

## Data sources

| Source | Content | License |
| --- | --- | --- |
| [Ember](https://ember-energy.org/data/api) | Monthly and yearly electricity generation, demand, emissions and carbon intensity | CC BY 4.0 |
| [Ember 2030 Global Renewable Target Tracker](https://ember-energy.org/data/2030-global-renewable-target-tracker/) | National 2030 renewable targets | CC BY 4.0 |
| [Our World in Data](https://github.com/owid/energy-data) | Long-run energy series | CC BY 4.0 |
| [World Bank Open Data](https://data.worldbank.org/) | Population, GDP | CC BY 4.0 |

Code is MIT licensed. Data belongs to its publishers and is used under their licenses.

## Run it locally

Requirements: Python 3.11+, [uv](https://docs.astral.sh/uv/), a free [Ember API key](https://ember-energy.org/data/api).

```bash
git clone https://github.com/TucoTeixeira/energy-transition-tracker.git
cd energy-transition-tracker
cp .env.example .env            # then paste your EMBER_API_KEY into .env
uv sync --extra transform
set -a && source .env && set +a
uv run ett ingest               # bronze layer -> data/bronze/
uv run dbt build --project-dir dbt --profiles-dir dbt   # tested models -> data/warehouse.duckdb
uv run pytest                   # unit tests
```

### With Airflow (local)

```bash
cd airflow
docker compose up               # UI at http://localhost:8080 (credentials printed in the logs)
```

## Repository layout

```
src/ett/        Python package: Ember client, bronze ingestion, CLI
dbt/            dbt-duckdb project: staging and mart models with tests
airflow/        Airflow DAG + Docker Compose for local runs
analysis/       R scripts (STL, forecast v2) and the Quarto technical report
site/           Quarto site source (published from TucoTeixeira/TucoTeixeira.github.io)
tests/          pytest suite (HTTP mocked, no network needed)
```

## Roadmap

- [x] Repository, CI, ingestion with tests
- [x] dbt staging and mart models
- [x] Target data and country mapping
- [x] Statistical models and technical report
- [x] Dashboard on GitHub Pages and monthly schedule
- [ ] Power BI report

## Author

**Arthur Teixeira** · Data Analyst with a background in applied statistics · [GitHub](https://github.com/TucoTeixeira)
