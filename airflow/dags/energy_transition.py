"""Monthly Energy Transition pipeline as an Airflow DAG (local runs via Docker Compose).

Production scheduling uses GitHub Actions (.github/workflows/pipeline.yml). Both orchestrators call
the same Python functions and dbt commands, so behaviour is identical.
"""

from __future__ import annotations

import pendulum
from airflow.providers.standard.operators.bash import BashOperator
from airflow.sdk import dag, task

DBT = "dbt build --project-dir /opt/project/dbt --profiles-dir /opt/project/dbt"


@dag(
    dag_id="energy_transition_monthly",
    schedule="0 6 20 * *",  # 20th of each month: Ember publishes the previous month by then
    start_date=pendulum.datetime(2026, 1, 1, tz="UTC"),
    catchup=False,
    max_active_runs=1,
    default_args={"retries": 2, "retry_delay": pendulum.duration(minutes=10)},
    tags=["portfolio", "energy"],
)
def energy_transition_monthly():
    @task
    def ingest_bronze() -> dict[str, int]:
        from ett.config import load_settings
        from ett.ingest import ingest

        return ingest(load_settings())

    @task
    def ingest_targets_bronze() -> dict[str, int]:
        from ett.config import load_settings
        from ett.targets import ingest_targets

        return ingest_targets(load_settings())

    transform = BashOperator(task_id="dbt_build", bash_command=DBT, cwd="/opt/project")

    [ingest_bronze(), ingest_targets_bronze()] >> transform


energy_transition_monthly()
