# Zippto Night Owl — Power BI DAX Measures

Import the five star-schema CSVs from `data/processed/` into Power BI Desktop, then create these core measures:

```dax
Night Store Cost = SUM(pbi_fact_store_nights[night_store_cost])
Variable CM = SUM(pbi_fact_orders_delivered[variable_cm])
Total Delivered Orders = COUNTROWS(pbi_fact_orders_delivered)
Night Orders = CALCULATE([Total Delivered Orders], pbi_fact_orders_delivered[is_night_ist] = TRUE())
Night CM per Order = DIVIDE([Variable CM] - [Night Store Cost], [Night Orders])
```

*Note:* Binary `Zippto_Dashboard.pbix` cannot be compiled without Power BI Desktop; open Power BI Desktop, load `data/processed/pbi_*.csv`, paste the measures above, and save as `dashboard/Zippto_Dashboard.pbix`.
