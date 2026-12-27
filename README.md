# Zippto Night Owl Analytics
**Decision: keep night delivery on probation, not as it runs today.**
Night orders lose **₹21.52/order** (day: +₹97.17), or **₹6.32L over 8 weeks**. End free delivery (lift faded from +36.6% in W9 to −0.03% in W16; burned ₹2.63L / ~₹129 per extra order) and pilot 2 night stores each in Gurugram & Hyderabad for 4 weeks. Under full refund loss, every scenario is negative
## Data
Download: https://d2ufls9ug2ki79.cloudfront.net/uploaded/1797833337810-zippto_night_owl_v1.1.zip
Raw CSV files are not stored in this repository. Create a `data/raw/` folder, then put the CSV files and `cost_sheet.json` in it.
## Key Links
- **Live Dashboard:** https://rithwika-sai.github.io/Zippto-Night-Owl-Analytics/
- **Full Report (4 pages):** [Final_Analytics_Report.pdf](Final_Analytics_Report.pdf)
- **CFO Memo (1 page):** [CFO_Memo.pdf](CFO_Memo.pdf)
- **Validation Workbook:** [Validation_Report.xlsx](Validation_Report.xlsx)
- **Financial Reconciliation:** [Financial_Reconciliation.xlsx](Financial_Reconciliation.xlsx)
- **Experiment Results:** [Experiment_Results.xlsx](Experiment_Results.xlsx)
- **Dataset (v1.1):** https://d2ufls9ug2ki79.cloudfront.net/uploaded/1797833337810-zippto_night_owl_v1.1.zip
## Note on Q12 Lift
Night orders per assigned user: `15,754 / 21,098` (free delivery = `0.746706`) vs `13,589 / 20,902` (control = `0.650129`). Unrounded lift is **14.854998%**, which rounds to **+14.85%** (not +14.86%).
## Reproduce
All files live at the repository root. Download and unzip the raw dataset CSVs into `data/raw/` before running `01_Data_Exploration.ipynb`–`06_Bonus_Analysis.ipynb` or `01_Data_Quality.sql`–`04_Experiment_Analysis.sql` (in DuckDB, load `orders.csv` with `created_at` as `VARCHAR` so trailing `Z` is preserved for Q11)
## Files
- `01`–`06` notebooks: exploration, cleaning, EDA, unit economics, A/B test, bonus
- `01`–`04` SQL files: data quality, business questions, unit economics, experiment
- 

- Dashboard: https://rithwika-sai.github.io/Zippto-Night-Owl-Analytics/
- Report: `Final_Analytics_Report.pdf`
https://github.com/Rithwika-Sai/Zippto-Night-Owl-Analytics/blob/main/Final_Analytics_Report.pdf
| Memo: `CFO_Memo.pdf` | Workbook: `Validation_Report.xlsx`
