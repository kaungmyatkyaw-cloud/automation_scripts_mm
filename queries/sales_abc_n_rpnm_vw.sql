truncate TABLE bi_database.branches;
INSERT INTO bi_database.branches
SELECT * FROM `das-db`.branches;

truncate TABLE bi_database.warehouses;
INSERT INTO bi_database.warehouses
SELECT * FROM `das-db`.warehouses;

CREATE OR REPLACE VIEW bi_database.vw_weekly_bu_sales_summary AS
WITH base_sales AS (
    SELECT 
        fs.sale_datetime,
        fs.net_amount,
        YEARWEEK(fs.sale_datetime, 1) AS yw,
        DATE_FORMAT(fs.sale_datetime, '%b') AS month_name,
        MONTH(fs.sale_datetime) AS month_num,
        CASE 
            WHEN fs.business_id = '84093770-29ad-4e8e-9da1-babe583c0d69' AND fs.branch_id = 34 THEN 'M-Kitchen'
            WHEN (fs.business_id = '84093770-29ad-4e8e-9da1-babe583c0d69' AND (TRIM(CAST(fs.branch_id AS CHAR)) != '34' OR fs.branch_id IS NULL))
                 OR (fs.business_id = '7ef7c6c0-b59d-4be9-960c-7fa573038642') THEN 'M-Trading'
            WHEN fs.business_id = 'ac4dd67c-738e-4dfe-a475-fc65f2a9ca08' THEN 'ShweZay (YGN)'
            WHEN fs.business_id = '2d393763-d5c7-42be-b345-84b7be787f10' THEN 'ShweZay (NPT)'
            WHEN fs.business_id = '1eb52cc2-7a34-43d8-b646-67cc60402916' THEN 'ShweZay (KPG)'
            ELSE NULL
        END AS business_unit_branch
    FROM bi_database.fact_saless fs
    -- ၂၀၂၆ အတွက် Performance အကောင်းဆုံး Filter စစ်ထုတ်နည်း (Index Scan ဝင်စေရန်)
    WHERE fs.sale_datetime >= '2026-01-01 00:00:00' 
      AND fs.sale_datetime < '2027-01-01 00:00:00'
)
SELECT 
    CONCAT('W-', LPAD(MOD(yw, 100), 2, '0')) AS week_name,
    yw AS year_week_code,
    month_name,
    month_num,
    MIN(DATE(sale_datetime)) AS week_start_date,
    MAX(DATE(sale_datetime)) AS week_end_date,
    business_unit_branch,
    SUM(net_amount) AS total_sales_amount
FROM base_sales
WHERE business_unit_branch IS NOT NULL
GROUP BY 
    yw,
    month_name,
    month_num,
    business_unit_branch
ORDER BY yw, month_num;
## ================================
CREATE OR REPLACE VIEW bi_database.vw_daily_sales_summary AS
SELECT
    fs.sale_date,
    fs.business_id,
    CASE
        WHEN fs.business_id = '84093770-29ad-4e8e-9da1-babe583c0d69'
             AND fs.branch_id = 34 THEN 'M-Kitchen'
        WHEN (
                 fs.business_id = '84093770-29ad-4e8e-9da1-babe583c0d69'
                 AND (TRIM(CAST(fs.branch_id AS CHAR)) != '34' OR fs.branch_id IS NULL)
             )
             OR fs.business_id = '7ef7c6c0-b59d-4be9-960c-7fa573038642' THEN 'M-Trading'
        ELSE fs.business_name
    END AS business_name,
    fs.branch_id,
    fs.branch_name,
    fs.source_type,

    -- Transaction & Volume KPIs
    COUNT(DISTINCT CONCAT(fs.source_type, '-', fs.source_header_id)) AS total_transactions,
    COUNT(*) AS total_line_items,
    COUNT(DISTINCT fs.customer_id) AS unique_customers,
    ROUND(SUM(COALESCE(fs.quantity, 0)), 4) AS total_quantity,

    -- Revenue, Discount, Tax & COGS KPIs
    ROUND(SUM(COALESCE(fs.quantity, 0) * COALESCE(fs.unit_rate, 0)), 2) AS gross_sales_amount,
    ROUND(SUM(COALESCE(fs.discount_amount, 0)), 2) AS total_discount_amount,
    ROUND(SUM(COALESCE(fs.tax_amount, 0)), 2) AS total_tax_amount,
    ROUND(SUM(COALESCE(fs.net_amount, 0)), 2) AS net_sales_amount,
    ROUND(SUM(COALESCE(fs.cogs_amount, 0)), 2) AS total_cogs_amount,

    -- Profitability KPIs
    ROUND(SUM(COALESCE(fs.gross_profit, 0)), 2) AS total_gross_profit,
    ROUND(
        (SUM(COALESCE(fs.gross_profit, 0)) / NULLIF(SUM(COALESCE(fs.net_amount, 0)), 0)) * 100,
        2
    ) AS gross_margin_pct,

    -- Unit Economics KPIs
    ROUND(
        SUM(COALESCE(fs.net_amount, 0)) / NULLIF(COUNT(DISTINCT CONCAT(fs.source_type, '-', fs.source_header_id)), 0),
        2
    ) AS avg_transaction_value,
    ROUND(
        SUM(COALESCE(fs.quantity, 0)) / NULLIF(COUNT(DISTINCT CONCAT(fs.source_type, '-', fs.source_header_id)), 0),
        2
    ) AS avg_units_per_transaction,

    -- Audit / Freshness
    MAX(fs.etl_loaded_at) AS last_etl_loaded_at

FROM bi_database.fact_saless fs
WHERE (fs.header_status IS NULL OR fs.header_status NOT IN ('Void', 'Draft'))
  AND fs.sale_date >= '2026-01-01'
  AND fs.sale_date < DATE_ADD(DATE_FORMAT(CURDATE(), '%Y-%m-01'), INTERVAL 1 MONTH)
GROUP BY
    fs.sale_date,
    fs.business_id,
    CASE
        WHEN fs.business_id = '84093770-29ad-4e8e-9da1-babe583c0d69'
             AND fs.branch_id = 34 THEN 'M-Kitchen'
        WHEN (
                 fs.business_id = '84093770-29ad-4e8e-9da1-babe583c0d69'
                 AND (TRIM(CAST(fs.branch_id AS CHAR)) != '34' OR fs.branch_id IS NULL)
             )
             OR fs.business_id = '7ef7c6c0-b59d-4be9-960c-7fa573038642' THEN 'M-Trading'
        ELSE fs.business_name
    END,
    fs.branch_id,
    fs.branch_name,
    fs.source_type;

## ==========================
CREATE OR REPLACE VIEW bi_database.vw_shwezay_abc_analysis AS
WITH product_sales AS (
    -- Step 1: Product တစ်ခုချင်းစီ၏ Total Revenue & Total Quantity ကို တွက်ထုတ်ခြင်း
    SELECT 
        fs.business_id,
        fs.business_name,
        COALESCE(fs.product_name, 'Unassigned Product') AS product_name,
        SUM(fs.quantity) AS total_quantity,
        SUM(fs.net_amount) AS total_revenue
    FROM bi_database.fact_saless fs
    WHERE fs.business_id IN (
        'ac4dd67c-738e-4dfe-a475-fc65f2a9ca08', -- YGN
        '2d393763-d5c7-42be-b345-84b7be787f10', -- NPT
        '1eb52cc2-7a34-43d8-b646-67cc60402916'  -- KPG
    )
    -- CURRENT_DATE() သို့မဟုတ် '2026-01-01' မှ ယနေ့အထိ Date Range Filter
    AND fs.sale_date >= '2026-01-01'
    AND fs.sale_date <= CURRENT_DATE()
    GROUP BY 
        fs.business_id,
        fs.business_name,
        COALESCE(fs.product_name, 'Unassigned Product')
),
ranked_sales AS (
    -- Step 2: Cumulative Sum & Grand Total တွက်ချက်ခြင်း
    SELECT 
        business_id,
        business_name,
        product_name,
        total_quantity,
        total_revenue,
        SUM(total_revenue) OVER (PARTITION BY business_id ORDER BY total_revenue DESC) AS cumulative_revenue,
        SUM(total_revenue) OVER (PARTITION BY business_id) AS grand_total_revenue
    FROM product_sales
)
-- Step 3: ABC Classification သတ်မှတ်ခြင်း
SELECT 
    business_id,
    business_name,
    product_name,
    total_quantity,
    total_revenue,
    ROUND((total_revenue / grand_total_revenue) * 100, 2) AS revenue_share_pct,
    ROUND((cumulative_revenue / grand_total_revenue) * 100, 2) AS cumulative_share_pct,
    CASE 
        WHEN (cumulative_revenue / grand_total_revenue) <= 0.80 THEN 'Class A (80%)'
        WHEN (cumulative_revenue / grand_total_revenue) <= 0.95 THEN 'Class B (15%)'
        ELSE 'Class C (5%)'
    END AS abc_class
FROM ranked_sales;

-- ==============================================================

CREATE OR REPLACE VIEW bi_database.vw_mtrading_abc_analysis AS
WITH product_sales AS (
    -- Step 1: Product တစ်ခုချင်းစီအလိုက် Total Revenue & Total Quantity တွက်ထုတ်ခြင်း
    SELECT 
        fs.business_id,
        fs.business_name,
        fs.branch_id,
        fs.branch_name,
        COALESCE(fs.product_name, 'Unassigned Product') AS product_name,
        SUM(fs.quantity) AS total_quantity,
        SUM(fs.net_amount) AS total_revenue
    FROM bi_database.fact_saless fs
    WHERE (
            fs.business_id = '84093770-29ad-4e8e-9da1-babe583c0d69'
         OR fs.business_id = '7ef7c6c0-b59d-4be9-960c-7fa573038642'
          )
      AND fs.branch_id != 34
      AND fs.sale_date >= '2026-01-01'
      AND fs.sale_date <= CURRENT_DATE()
    GROUP BY 
        fs.business_id,
        fs.business_name,
        fs.branch_id,
        fs.branch_name,
        COALESCE(fs.product_name, 'Unassigned Product')
),
ranked_sales AS (
    -- Step 2: Business & Branch အလိုက် Cumulative Revenue & Grand Total တွက်ချက်ခြင်း
    SELECT 
        business_id,
        business_name,
        branch_id,
        branch_name,
        product_name,
        total_quantity,
        total_revenue,
        SUM(total_revenue) OVER (
            PARTITION BY business_id, branch_id
            ORDER BY total_revenue DESC, product_name ASC
        ) AS cumulative_revenue,
        SUM(total_revenue) OVER (
            PARTITION BY business_id, branch_id
        ) AS grand_total_revenue
    FROM product_sales
)
-- Step 3: ABC Classification (Class A: 80%, Class B: 15%, Class C: 5%)
SELECT 
    business_id,
    business_name,
    branch_id,
    branch_name,
    product_name,
    total_quantity,
    total_revenue,
    ROUND((total_revenue / NULLIF(grand_total_revenue, 0)) * 100, 2) AS revenue_share_pct,
    ROUND((cumulative_revenue / NULLIF(grand_total_revenue, 0)) * 100, 2) AS cumulative_share_pct,
    CASE 
        WHEN (cumulative_revenue / NULLIF(grand_total_revenue, 0)) <= 0.80 THEN 'Class A (80%)'
        WHEN (cumulative_revenue / NULLIF(grand_total_revenue, 0)) <= 0.95 THEN 'Class B (15%)'
        ELSE 'Class C (5%)'
    END AS abc_class
FROM ranked_sales;



-- ==========================================================
CREATE OR REPLACE VIEW bi_database.vw_mkitchen_abc_analysis AS
WITH product_sales AS (
    -- Step 1: M-Kitchen ၏ Product တစ်ခုချင်းစီအလိုက် Total Revenue & Total Quantity ကို တွက်ထုတ်ခြင်း
    SELECT 
        fs.business_id,
        fs.business_name,
        fs.branch_id,
        fs.branch_name,
        COALESCE(fs.product_name, 'Unassigned Product') AS product_name,
        SUM(fs.quantity) AS total_quantity,
        SUM(fs.net_amount) AS total_revenue
    FROM bi_database.fact_saless fs
    WHERE fs.business_id = '84093770-29ad-4e8e-9da1-babe583c0d69'
      AND fs.branch_id = 34
      AND fs.sale_date >= DATE_SUB(CURRENT_DATE(), INTERVAL 30 DAY)
      AND fs.sale_date <= CURRENT_DATE()
    GROUP BY 
        fs.business_id,
        fs.business_name,
        fs.branch_id,
        fs.branch_name,
        COALESCE(fs.product_name, 'Unassigned Product')
),
ranked_sales AS (
    -- Step 2: M-Kitchen အတွက် Cumulative Revenue & Grand Total Revenue တွက်ချက်ခြင်း
    SELECT 
        business_id,
        business_name,
        branch_id,
        branch_name,
        product_name,
        total_quantity,
        total_revenue,
        SUM(total_revenue) OVER (
            ORDER BY total_revenue DESC, product_name ASC
        ) AS cumulative_revenue,
        SUM(total_revenue) OVER () AS grand_total_revenue
    FROM product_sales
)
-- Step 3: ABC Classification (Class A: 80%, Class B: 15%, Class C: 5%) သတ်မှတ်ခြင်း
SELECT 
    business_id,
    business_name,
    branch_id,
    branch_name,
    product_name,
    total_quantity,
    total_revenue,
    ROUND((total_revenue / NULLIF(grand_total_revenue, 0)) * 100, 2) AS revenue_share_pct,
    ROUND((cumulative_revenue / NULLIF(grand_total_revenue, 0)) * 100, 2) AS cumulative_share_pct,
    CASE 
        WHEN (cumulative_revenue / NULLIF(grand_total_revenue, 0)) <= 0.80 THEN 'Class A (80%)'
        WHEN (cumulative_revenue / NULLIF(grand_total_revenue, 0)) <= 0.95 THEN 'Class B (15%)'
        ELSE 'Class C (5%)'
    END AS abc_class
FROM ranked_sales;

## =============================

CREATE OR REPLACE VIEW bi_database.vw_shwezay_all_stores_inventory_v AS
-- 1. ShweZay NPT
SELECT
    'ShweZay NPT' AS store_name,
    '2d393763-d5c7-42be-b345-84b7be787f10' AS business_id,
    cm.branch_id,
    cm.branch_name,
    cm.warehouse_name,
    cm.sku,
    cm.product_name,
    cm.brand_name,
    cm.is_expiry_date_tracking,
    cm.shelf_life_days,
    cm.is_batch_tracking,
    cm.standard_selling_price,
    cm.category_L1,
    cm.category_L2,
    cm.category_L3,
    cm.total_stock,
    cm.avg_weekly_sales,
    cm.weeks_of_supply,
    cm.recommended_replenishment_qty,
    cm.last_purchased_batch,
    cm.last_purchase_date,
    cm.last_purchase_cost,
    cm.actual_margin_amount,
    cm.actual_margin_percentage,
    ROUND(cm.avg_weekly_sales * cm.standard_selling_price, 2) AS weekly_revenue_loss,
    CASE
        WHEN cm.actual_margin_amount IS NOT NULL THEN ROUND(cm.avg_weekly_sales * cm.actual_margin_amount, 2)
        ELSE 0
    END AS weekly_margin_loss,
    CASE
        WHEN cm.is_expiry_date_tracking = true AND (cm.shelf_life_days < 30 OR cm.shelf_life_days IS NULL) THEN 'Confirm shelf life'
        WHEN cm.brand_name IS NULL OR TRIM(cm.brand_name) = '' THEN 'Confirm brand name'
        WHEN cm.is_batch_tracking = false AND cm.category_L1 != 'Containers' THEN 'No batch tracking'
        WHEN cm.is_expiry_date_tracking = false AND cm.category_L3 = 'Perishable' THEN 'No expiry date tracking'
        WHEN cm.total_stock > 0 AND COALESCE(exp.red_qty, 0) > 0 THEN 'Expired Stock'
        WHEN cm.total_stock > 0 AND COALESCE(exp.orange_qty, 0) > 0 THEN 'Near Expiry Stock'
        ELSE 'OK'
    END AS MasterdataAlert,
    CASE
        WHEN cm.weeks_of_supply = 0 AND cm.recommended_replenishment_qty > 0 THEN '1. Shortage'
        WHEN cm.weeks_of_supply > 0 AND cm.weeks_of_supply <= 1 AND cm.recommended_replenishment_qty > 0 THEN '2. Urgent need'
        WHEN cm.weeks_of_supply > 1 AND cm.recommended_replenishment_qty > 0 THEN '3. Identified need'
        WHEN cm.weeks_of_supply > 1 AND cm.recommended_replenishment_qty = 0 THEN '4. No need'
        ELSE '6. Ageing stock'
    END AS stock_status
FROM (
    SELECT
        p.id AS product_id,
        wh.id AS warehouse_id,
        wh.branch_id,
        br.name AS branch_name,
        wh.name AS warehouse_name,
        p.sku,
        p.name AS product_name,
        p.brand_name,
        p.is_expiry_date_tracking,
        p.shelf_life_days,
        p.is_batch_tracking,
        p.sales_price AS standard_selling_price,
        COALESCE(pc2.name, pc1.name, pc.name) AS category_L1,
        CASE
            WHEN pc2.name IS NOT NULL THEN pc1.name
            WHEN pc1.name IS NOT NULL THEN pc.name
            ELSE NULL
        END AS category_L2,
        CASE
            WHEN pc2.name IS NOT NULL THEN pc.name
            ELSE NULL
        END AS category_L3,
        COALESCE(stk.total_current_stock, 0) AS total_stock,
        COALESCE(sls.avg_weekly_sales, 0) AS avg_weekly_sales,
        CASE
            WHEN COALESCE(sls.avg_weekly_sales, 0) = 0 THEN 999.0
            ELSE ROUND(COALESCE(stk.total_current_stock, 0) / sls.avg_weekly_sales, 2)
        END AS weeks_of_supply,
        GREATEST(0, ROUND((sls.avg_weekly_sales * 2) - COALESCE(stk.total_current_stock, 0), 0)) AS recommended_replenishment_qty,
        lp.last_purchased_batch,
        DATE(lp.last_purchase_date) AS last_purchase_date,
        lp.last_purchase_cost,
        CASE
            WHEN lp.last_purchase_cost IS NULL THEN NULL
            ELSE (p.sales_price - lp.last_purchase_cost)
        END AS actual_margin_amount,
        CASE
            WHEN p.sales_price IS NULL OR p.sales_price = 0 OR lp.last_purchase_cost IS NULL THEN NULL
            ELSE ROUND(((p.sales_price - lp.last_purchase_cost) / p.sales_price) * 100, 2)
        END AS actual_margin_percentage
    FROM products p
    CROSS JOIN warehouses wh
    LEFT JOIN branches br
        ON br.id = wh.branch_id
       AND br.business_id = wh.business_id
    LEFT JOIN (
        SELECT
            posi.warehouse_id,
            posd.product_id,
            SUM(posd.detail_qty) / 4.0 AS avg_weekly_sales
        FROM pos_checkout_details posd
        JOIN pos_checkout_invoice_payments posi ON posi.id = posd.pos_checkout_invoice_payment_id
        WHERE posi.business_id = '2d393763-d5c7-42be-b345-84b7be787f10'
          AND posi.checkout_date >= DATE_SUB(NOW(), INTERVAL 28 DAY)
          AND posi.current_status != 'Void'
        GROUP BY posi.warehouse_id, posd.product_id
    ) sls ON sls.product_id = p.id AND sls.warehouse_id = wh.id
    LEFT JOIN (
        SELECT
            warehouse_id,
            product_id,
            SUM(current_qty) AS total_current_stock
        FROM stock_summaries
        WHERE business_id = '2d393763-d5c7-42be-b345-84b7be787f10'
        GROUP BY warehouse_id, product_id
    ) stk ON stk.product_id = p.id AND stk.warehouse_id = wh.id
    LEFT JOIN (
        SELECT
            bd.product_id,
            b.warehouse_id,
            bd.batch_number AS last_purchased_batch,
            bd.detail_unit_rate AS last_purchase_cost,
            b.bill_date AS last_purchase_date,
            ROW_NUMBER() OVER(PARTITION BY bd.product_id, b.warehouse_id ORDER BY b.bill_date DESC, b.id DESC) AS rn
        FROM bill_details bd
        INNER JOIN bills b ON bd.bill_id = b.id
        WHERE b.business_id = '2d393763-d5c7-42be-b345-84b7be787f10'
          AND b.current_status NOT IN ('Draft', 'Void')
    ) lp ON lp.product_id = p.id AND lp.warehouse_id = wh.id AND lp.rn = 1
    LEFT JOIN product_categories pc ON p.category_id = pc.id
    LEFT JOIN product_categories pc1 ON pc.parent_category_id = pc1.id
    LEFT JOIN product_categories pc2 ON pc1.parent_category_id = pc2.id
    WHERE p.business_id = '2d393763-d5c7-42be-b345-84b7be787f10'
      AND wh.business_id = '2d393763-d5c7-42be-b345-84b7be787f10'
      AND (COALESCE(stk.total_current_stock, 0) > 0 OR COALESCE(sls.avg_weekly_sales, 0) > 0)
) cm
LEFT JOIN (
    SELECT
        b.warehouse_id,
        bd.product_id,
        SUM(CASE WHEN DATEDIFF(bd.expiry_date, CURDATE()) <= 0 THEN bd.detail_qty ELSE 0 END) AS red_qty,
        SUM(CASE WHEN DATEDIFF(bd.expiry_date, CURDATE()) > 0 AND DATEDIFF(bd.expiry_date, CURDATE()) <= 14 THEN bd.detail_qty ELSE 0 END) AS orange_qty
    FROM bill_details AS bd
    INNER JOIN bills AS b ON bd.bill_id = b.id
    INNER JOIN stock_summaries AS ss
        ON ss.business_id = b.business_id
       AND ss.warehouse_id = b.warehouse_id
       AND ss.product_id = bd.product_id
       AND COALESCE(ss.batch_number, '') = COALESCE(bd.batch_number, '')
    WHERE bd.expiry_date IS NOT NULL
      AND b.business_id = '2d393763-d5c7-42be-b345-84b7be787f10'
      AND b.current_status NOT IN ('Draft', 'Void')
      AND ss.current_qty > 0
    GROUP BY b.warehouse_id, bd.product_id
) AS exp
    ON exp.product_id = cm.product_id
   AND exp.warehouse_id = cm.warehouse_id
UNION ALL
-- 2. ShweZay YGN
SELECT
    'ShweZay YGN' AS store_name,
    'ac4dd67c-738e-4dfe-a475-fc65f2a9ca08' AS business_id,
    cm.branch_id,
    cm.branch_name,
    cm.warehouse_name,
    cm.sku,
    cm.product_name,
    cm.brand_name,
    cm.is_expiry_date_tracking,
    cm.shelf_life_days,
    cm.is_batch_tracking,
    cm.standard_selling_price,
    cm.category_L1,
    cm.category_L2,
    cm.category_L3,
    cm.total_stock,
    cm.avg_weekly_sales,
    cm.weeks_of_supply,
    cm.recommended_replenishment_qty,
    cm.last_purchased_batch,
    cm.last_purchase_date,
    cm.last_purchase_cost,
    cm.actual_margin_amount,
    cm.actual_margin_percentage,
    ROUND(cm.avg_weekly_sales * cm.standard_selling_price, 2) AS weekly_revenue_loss,
    CASE
        WHEN cm.actual_margin_amount IS NOT NULL THEN ROUND(cm.avg_weekly_sales * cm.actual_margin_amount, 2)
        ELSE 0
    END AS weekly_margin_loss,
    CASE
        WHEN cm.is_expiry_date_tracking = true AND (cm.shelf_life_days < 30 OR cm.shelf_life_days IS NULL) THEN 'Confirm shelf life'
        WHEN cm.brand_name IS NULL OR TRIM(cm.brand_name) = '' THEN 'Confirm brand name'
        WHEN cm.is_batch_tracking = false AND cm.category_L1 != 'Containers' THEN 'No batch tracking'
        WHEN cm.is_expiry_date_tracking = false AND cm.category_L3 = 'Perishable' THEN 'No expiry date tracking'
        WHEN cm.total_stock > 0 AND COALESCE(exp.red_qty, 0) > 0 THEN 'Expired Stock'
        WHEN cm.total_stock > 0 AND COALESCE(exp.orange_qty, 0) > 0 THEN 'Near Expiry Stock'
        ELSE 'OK'
    END AS MasterdataAlert,
    CASE
        WHEN cm.weeks_of_supply = 0 AND cm.recommended_replenishment_qty > 0 THEN '1. Shortage'
        WHEN cm.weeks_of_supply > 0 AND cm.weeks_of_supply <= 1 AND cm.recommended_replenishment_qty > 0 THEN '2. Urgent need'
        WHEN cm.weeks_of_supply > 1 AND cm.recommended_replenishment_qty > 0 THEN '3. Identified need'
        WHEN cm.weeks_of_supply > 1 AND cm.recommended_replenishment_qty = 0 THEN '4. No need'
        ELSE '6. Ageing stock'
    END AS stock_status
FROM (
    SELECT
        p.id AS product_id,
        wh.id AS warehouse_id,
        wh.branch_id,
        br.name AS branch_name,
        wh.name AS warehouse_name,
        p.sku,
        p.name AS product_name,
        p.brand_name,
        p.is_expiry_date_tracking,
        p.shelf_life_days,
        p.is_batch_tracking,
        p.sales_price AS standard_selling_price,
        COALESCE(pc2.name, pc1.name, pc.name) AS category_L1,
        CASE
            WHEN pc2.name IS NOT NULL THEN pc1.name
            WHEN pc1.name IS NOT NULL THEN pc.name
            ELSE NULL
        END AS category_L2,
        CASE
            WHEN pc2.name IS NOT NULL THEN pc.name
            ELSE NULL
        END AS category_L3,
        COALESCE(stk.total_current_stock, 0) AS total_stock,
        COALESCE(sls.avg_weekly_sales, 0) AS avg_weekly_sales,
        CASE
            WHEN COALESCE(sls.avg_weekly_sales, 0) = 0 THEN 999.0
            ELSE ROUND(COALESCE(stk.total_current_stock, 0) / sls.avg_weekly_sales, 2)
        END AS weeks_of_supply,
        GREATEST(0, ROUND((sls.avg_weekly_sales * 2) - COALESCE(stk.total_current_stock, 0), 0)) AS recommended_replenishment_qty,
        lp.last_purchased_batch,
        DATE(lp.last_purchase_date) AS last_purchase_date,
        lp.last_purchase_cost,
        CASE
            WHEN lp.last_purchase_cost IS NULL THEN NULL
            ELSE (p.sales_price - lp.last_purchase_cost)
        END AS actual_margin_amount,
        CASE
            WHEN p.sales_price IS NULL OR p.sales_price = 0 OR lp.last_purchase_cost IS NULL THEN NULL
            ELSE ROUND(((p.sales_price - lp.last_purchase_cost) / p.sales_price) * 100, 2)
        END AS actual_margin_percentage
    FROM products p
    CROSS JOIN warehouses wh
    LEFT JOIN branches br
        ON br.id = wh.branch_id
       AND br.business_id = wh.business_id
    LEFT JOIN (
        SELECT
            posi.warehouse_id,
            posd.product_id,
            SUM(posd.detail_qty) / 4.0 AS avg_weekly_sales
        FROM pos_checkout_details posd
        JOIN pos_checkout_invoice_payments posi ON posi.id = posd.pos_checkout_invoice_payment_id
        WHERE posi.business_id = 'ac4dd67c-738e-4dfe-a475-fc65f2a9ca08'
          AND posi.checkout_date >= DATE_SUB(NOW(), INTERVAL 28 DAY)
          AND posi.current_status != 'Void'
        GROUP BY posi.warehouse_id, posd.product_id
    ) sls ON sls.product_id = p.id AND sls.warehouse_id = wh.id
    LEFT JOIN (
        SELECT
            warehouse_id,
            product_id,
            SUM(current_qty) AS total_current_stock
        FROM stock_summaries
        WHERE business_id = 'ac4dd67c-738e-4dfe-a475-fc65f2a9ca08'
        GROUP BY warehouse_id, product_id
    ) stk ON stk.product_id = p.id AND stk.warehouse_id = wh.id
    LEFT JOIN (
        SELECT
            bd.product_id,
            b.warehouse_id,
            bd.batch_number AS last_purchased_batch,
            bd.detail_unit_rate AS last_purchase_cost,
            b.bill_date AS last_purchase_date,
            ROW_NUMBER() OVER(PARTITION BY bd.product_id, b.warehouse_id ORDER BY b.bill_date DESC, b.id DESC) AS rn
        FROM bill_details bd
        INNER JOIN bills b ON bd.bill_id = b.id
        WHERE b.business_id = 'ac4dd67c-738e-4dfe-a475-fc65f2a9ca08'
          AND b.current_status NOT IN ('Draft', 'Void')
    ) lp ON lp.product_id = p.id AND lp.warehouse_id = wh.id AND lp.rn = 1
    LEFT JOIN product_categories pc ON p.category_id = pc.id
    LEFT JOIN product_categories pc1 ON pc.parent_category_id = pc1.id
    LEFT JOIN product_categories pc2 ON pc1.parent_category_id = pc2.id
    WHERE p.business_id = 'ac4dd67c-738e-4dfe-a475-fc65f2a9ca08'
      AND wh.business_id = 'ac4dd67c-738e-4dfe-a475-fc65f2a9ca08'
      AND (COALESCE(stk.total_current_stock, 0) > 0 OR COALESCE(sls.avg_weekly_sales, 0) > 0)
) cm
LEFT JOIN (
    SELECT
        b.warehouse_id,
        bd.product_id,
        SUM(CASE WHEN DATEDIFF(bd.expiry_date, CURDATE()) <= 0 THEN bd.detail_qty ELSE 0 END) AS red_qty,
        SUM(CASE WHEN DATEDIFF(bd.expiry_date, CURDATE()) > 0 AND DATEDIFF(bd.expiry_date, CURDATE()) <= 14 THEN bd.detail_qty ELSE 0 END) AS orange_qty
    FROM bill_details AS bd
    INNER JOIN bills AS b ON bd.bill_id = b.id
    INNER JOIN stock_summaries AS ss
        ON ss.business_id = b.business_id
       AND ss.warehouse_id = b.warehouse_id
       AND ss.product_id = bd.product_id
       AND COALESCE(ss.batch_number, '') = COALESCE(bd.batch_number, '')
    WHERE bd.expiry_date IS NOT NULL
      AND b.business_id = 'ac4dd67c-738e-4dfe-a475-fc65f2a9ca08'
      AND b.current_status NOT IN ('Draft', 'Void')
      AND ss.current_qty > 0
    GROUP BY b.warehouse_id, bd.product_id
) AS exp
    ON exp.product_id = cm.product_id
   AND exp.warehouse_id = cm.warehouse_id
UNION ALL
-- 3. ShweZay KPG
SELECT
    'ShweZay KPG' AS store_name,
    '1eb52cc2-7a34-43d8-b646-67cc60402916' AS business_id,
    cm.branch_id,
    cm.branch_name,
    cm.warehouse_name,
    cm.sku,
    cm.product_name,
    cm.brand_name,
    cm.is_expiry_date_tracking,
    cm.shelf_life_days,
    cm.is_batch_tracking,
    cm.standard_selling_price,
    cm.category_L1,
    cm.category_L2,
    cm.category_L3,
    cm.total_stock,
    cm.avg_weekly_sales,
    cm.weeks_of_supply,
    cm.recommended_replenishment_qty,
    cm.last_purchased_batch,
    cm.last_purchase_date,
    cm.last_purchase_cost,
    cm.actual_margin_amount,
    cm.actual_margin_percentage,
    ROUND(cm.avg_weekly_sales * cm.standard_selling_price, 2) AS weekly_revenue_loss,
    CASE
        WHEN cm.actual_margin_amount IS NOT NULL THEN ROUND(cm.avg_weekly_sales * cm.actual_margin_amount, 2)
        ELSE 0
    END AS weekly_margin_loss,
    CASE
        WHEN cm.is_expiry_date_tracking = true AND (cm.shelf_life_days < 30 OR cm.shelf_life_days IS NULL) THEN 'Confirm shelf life'
        WHEN cm.brand_name IS NULL OR TRIM(cm.brand_name) = '' THEN 'Confirm brand name'
        WHEN cm.is_batch_tracking = false AND cm.category_L1 != 'Containers' THEN 'No batch tracking'
        WHEN cm.is_expiry_date_tracking = false AND cm.category_L3 = 'Perishable' THEN 'No expiry date tracking'
        WHEN cm.total_stock > 0 AND COALESCE(exp.red_qty, 0) > 0 THEN 'Expired Stock'
        WHEN cm.total_stock > 0 AND COALESCE(exp.orange_qty, 0) > 0 THEN 'Near Expiry Stock'
        ELSE 'OK'
    END AS MasterdataAlert,
    CASE
        WHEN cm.weeks_of_supply = 0 AND cm.recommended_replenishment_qty > 0 THEN '1. Shortage'
        WHEN cm.weeks_of_supply > 0 AND cm.weeks_of_supply <= 1 AND cm.recommended_replenishment_qty > 0 THEN '2. Urgent need'
        WHEN cm.weeks_of_supply > 1 AND cm.recommended_replenishment_qty > 0 THEN '3. Identified need'
        WHEN cm.weeks_of_supply > 1 AND cm.recommended_replenishment_qty = 0 THEN '4. No need'
        ELSE '6. Ageing stock'
    END AS stock_status
FROM (
    SELECT
        p.id AS product_id,
        wh.id AS warehouse_id,
        wh.branch_id,
        br.name AS branch_name,
        wh.name AS warehouse_name,
        p.sku,
        p.name AS product_name,
        p.brand_name,
        p.is_expiry_date_tracking,
        p.shelf_life_days,
        p.is_batch_tracking,
        p.sales_price AS standard_selling_price,
        COALESCE(pc2.name, pc1.name, pc.name) AS category_L1,
        CASE
            WHEN pc2.name IS NOT NULL THEN pc1.name
            WHEN pc1.name IS NOT NULL THEN pc.name
            ELSE NULL
        END AS category_L2,
        CASE
            WHEN pc2.name IS NOT NULL THEN pc.name
            ELSE NULL
        END AS category_L3,
        COALESCE(stk.total_current_stock, 0) AS total_stock,
        COALESCE(sls.avg_weekly_sales, 0) AS avg_weekly_sales,
        CASE
            WHEN COALESCE(sls.avg_weekly_sales, 0) = 0 THEN 999.0
            ELSE ROUND(COALESCE(stk.total_current_stock, 0) / sls.avg_weekly_sales, 2)
        END AS weeks_of_supply,
        GREATEST(0, ROUND((sls.avg_weekly_sales * 2) - COALESCE(stk.total_current_stock, 0), 0)) AS recommended_replenishment_qty,
        lp.last_purchased_batch,
        DATE(lp.last_purchase_date) AS last_purchase_date,
        lp.last_purchase_cost,
        CASE
            WHEN lp.last_purchase_cost IS NULL THEN NULL
            ELSE (p.sales_price - lp.last_purchase_cost)
        END AS actual_margin_amount,
        CASE
            WHEN p.sales_price IS NULL OR p.sales_price = 0 OR lp.last_purchase_cost IS NULL THEN NULL
            ELSE ROUND(((p.sales_price - lp.last_purchase_cost) / p.sales_price) * 100, 2)
        END AS actual_margin_percentage
    FROM products p
    CROSS JOIN warehouses wh
    LEFT JOIN branches br
        ON br.id = wh.branch_id
       AND br.business_id = wh.business_id
    LEFT JOIN (
        SELECT
            posi.warehouse_id,
            posd.product_id,
            SUM(posd.detail_qty) / 4.0 AS avg_weekly_sales
        FROM pos_checkout_details posd
        JOIN pos_checkout_invoice_payments posi ON posi.id = posd.pos_checkout_invoice_payment_id
        WHERE posi.business_id = '1eb52cc2-7a34-43d8-b646-67cc60402916'
          AND posi.checkout_date >= DATE_SUB(NOW(), INTERVAL 28 DAY)
          AND posi.current_status != 'Void'
        GROUP BY posi.warehouse_id, posd.product_id
    ) sls ON sls.product_id = p.id AND sls.warehouse_id = wh.id
    LEFT JOIN (
        SELECT
            warehouse_id,
            product_id,
            SUM(current_qty) AS total_current_stock
        FROM stock_summaries
        WHERE business_id = '1eb52cc2-7a34-43d8-b646-67cc60402916'
        GROUP BY warehouse_id, product_id
    ) stk ON stk.product_id = p.id AND stk.warehouse_id = wh.id
    LEFT JOIN (
        SELECT
            bd.product_id,
            b.warehouse_id,
            bd.batch_number AS last_purchased_batch,
            bd.detail_unit_rate AS last_purchase_cost,
            b.bill_date AS last_purchase_date,
            ROW_NUMBER() OVER(PARTITION BY bd.product_id, b.warehouse_id ORDER BY b.bill_date DESC, b.id DESC) AS rn
        FROM bill_details bd
        INNER JOIN bills b ON bd.bill_id = b.id
        WHERE b.business_id = '1eb52cc2-7a34-43d8-b646-67cc60402916'
          AND b.current_status NOT IN ('Draft', 'Void')
    ) lp ON lp.product_id = p.id AND lp.warehouse_id = wh.id AND lp.rn = 1
    LEFT JOIN product_categories pc ON p.category_id = pc.id
    LEFT JOIN product_categories pc1 ON pc.parent_category_id = pc1.id
    LEFT JOIN product_categories pc2 ON pc1.parent_category_id = pc2.id
    WHERE p.business_id = '1eb52cc2-7a34-43d8-b646-67cc60402916'
      AND wh.business_id = '1eb52cc2-7a34-43d8-b646-67cc60402916'
      AND (COALESCE(stk.total_current_stock, 0) > 0 OR COALESCE(sls.avg_weekly_sales, 0) > 0)
) cm
LEFT JOIN (
    SELECT
        b.warehouse_id,
        bd.product_id,
        SUM(CASE WHEN DATEDIFF(bd.expiry_date, CURDATE()) <= 0 THEN bd.detail_qty ELSE 0 END) AS red_qty,
        SUM(CASE WHEN DATEDIFF(bd.expiry_date, CURDATE()) > 0 AND DATEDIFF(bd.expiry_date, CURDATE()) <= 14 THEN bd.detail_qty ELSE 0 END) AS orange_qty
    FROM bill_details AS bd
    INNER JOIN bills AS b ON bd.bill_id = b.id
    INNER JOIN stock_summaries AS ss
        ON ss.business_id = b.business_id
       AND ss.warehouse_id = b.warehouse_id
       AND ss.product_id = bd.product_id
       AND COALESCE(ss.batch_number, '') = COALESCE(bd.batch_number, '')
    WHERE bd.expiry_date IS NOT NULL
      AND b.business_id = '1eb52cc2-7a34-43d8-b646-67cc60402916'
      AND b.current_status NOT IN ('Draft', 'Void')
      AND ss.current_qty > 0
    GROUP BY b.warehouse_id, bd.product_id
) AS exp
    ON exp.product_id = cm.product_id
   AND exp.warehouse_id = cm.warehouse_id;