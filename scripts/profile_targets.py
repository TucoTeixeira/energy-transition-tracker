"""Diagnostic: what is inside Ember's 2030 renewable targets spreadsheet?

Downloads the public XLSX (CC BY 4.0), prints each sheet's shape, columns and a sample, and a few
summaries. Read-only: nothing is stored.
"""

from __future__ import annotations

import io
import sys

import httpx
import pandas as pd

URL = "https://files.ember-energy.org/public-downloads/res_tracker/outputs/targets_download.xlsx"


def main() -> int:
    resp = httpx.get(URL, timeout=60, follow_redirects=True)
    resp.raise_for_status()
    print(f"Downloaded {len(resp.content):,} bytes from {URL}")
    sheets = pd.read_excel(io.BytesIO(resp.content), sheet_name=None)
    for name, df in sheets.items():
        print(f"\n### Sheet `{name}`: {df.shape[0]} rows x {df.shape[1]} columns\n")
        print(
            pd.DataFrame(
                {
                    "column": df.columns.astype(str),
                    "dtype": df.dtypes.astype(str).values,
                    "non_null": df.notna().sum().values,
                    "distinct": df.nunique().values,
                    "example": [
                        df[c].dropna().iloc[0] if df[c].notna().any() else None for c in df
                    ],
                }
            ).to_markdown(index=False)
        )
        print("\nFirst 8 rows:\n")
        print(df.head(8).to_markdown(index=False))
        for col in df.columns:
            if df[col].dtype == object and 1 < df[col].nunique() <= 15:
                print(f"\nValues of `{col}`:\n")
                print(df[col].value_counts(dropna=False).to_frame().to_markdown())
        brazil = df[df.apply(lambda r: r.astype(str).str.contains("Brazil").any(), axis=1)]
        if not brazil.empty:
            print("\nRows mentioning Brazil:\n")
            print(brazil.to_markdown(index=False))
    investigate(sheets)
    return 0


def investigate(sheets: dict[str, pd.DataFrame]) -> None:
    share = sheets["share_target_wide"]
    long = sheets["raw_data_long"]
    sources = sheets["sources"]

    print("\n## Anomaly investigation\n")
    print("### Distribution of res_share_target\n")
    print(share["res_share_target"].describe().to_frame().to_markdown())

    odd = share[(share["res_share_target"] > 100) | (share["res_share_target"] <= 1)]
    print("\n### Share targets above 100% or at most 1%\n")
    print(odd.drop(columns=["ember_region", "target_year", "unit"]).to_markdown(index=False))

    print("\n### Metrics in raw_data_long\n")
    print(long["METRIC"].value_counts().to_frame().to_markdown())

    extra = ["HUN", "GBR", "TZA", "SVN"]  # flagged by the rebuilt-vs-summary cross-check
    codes = list(dict.fromkeys([*odd["country_code"], *extra]))
    print("\n### Share-of-generation records, 2030, all vintages, for reviewed countries\n")
    rows = long[
        long["COUNTRY_CODE"].isin(extra)
        & (long["TARGET_YEAR"] == 2030)
        & (long["METRIC"] == "share_of_generation_pct")
    ]
    print(
        rows.sort_values(["COUNTRY_CODE", "NUMBER_OF_UPDATES", "FUEL_CATEGORY"]).to_markdown(
            index=False
        )
    )
    print("\n### Summary-sheet rows for reviewed countries\n")
    print(
        share[share["country_code"].isin(extra)]
        .drop(columns=["ember_region", "unit"])
        .to_markdown(index=False)
    )
    print("\n### INCLUDE_IN_TOOL for reviewed countries' sources\n")
    print(
        sources[sources["COUNTRY_CODE"].isin(extra)][
            [
                "SOURCE_ID",
                "COUNTRY_CODE",
                "SOURCE_NAME",
                "PUBLISHER",
                "SOURCE_TYPE",
                "ANNOUNCEMENT_DATE",
                "INCLUDE_IN_TOOL",
                "LINK",
                "SOURCE_SUMMARY",
            ]
        ].to_markdown(index=False)
    )

    for code in codes:
        print(f"\n### raw_data_long for {code} (target year 2030)\n")
        rows = long[(long["COUNTRY_CODE"] == code) & (long["TARGET_YEAR"] == 2030)]
        print(rows.sort_values(["METRIC", "FUEL_CATEGORY"]).to_markdown(index=False))
        ids = rows["SOURCE_ID"].unique()
        print(f"\n### Sources for {code}\n")
        cols = [
            "SOURCE_ID",
            "SOURCE_NAME",
            "PUBLISHER",
            "SOURCE_TYPE",
            "ANNOUNCEMENT_DATE",
            "LINK",
            "SOURCE_SUMMARY",
            "NOTES",
        ]
        print(sources[sources["SOURCE_ID"].isin(ids)][cols].to_markdown(index=False))


if __name__ == "__main__":
    sys.exit(main())
