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
    return 0


if __name__ == "__main__":
    sys.exit(main())
