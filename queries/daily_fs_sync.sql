-- ################################################################################
-- ETL PROCESS STATED HERE
-- ################################################################################
-- TRUNCATE TABLE customers;
-- INSERT INTO bi_database.customers
-- SELECT * FROM `das-db`.customers;
-- 
-- TRUNCATE TABLE customer_groups;
-- INSERT INTO bi_database.customer_groups
-- SELECT * FROM `das-db`.customer_groups;
-- 
-- TRUNCATE TABLE sales_people;
-- INSERT INTO bi_database.sales_people 
-- SELECT * FROM `das-db`.sales_people ;

USE bi_database;
SET sql_safe_updates = 0;

TRUNCATE TABLE bi_database.fact_saless;
-- ################################################################################
-- Part 1: INSERT Invoice Sales
INSERT INTO bi_database.fact_saless (
    source_type, source_header_id, source_detail_id,
    transaction_number, header_status,
    business_id, business_name,
    branch_id, branch_name,
    warehouse_id, warehouse_name,
    customer_id, customer_name,
    sales_person_id, sales_person_name,
    currency_id, exchange_rate, sale_datetime,
    product_id, product_type, product_name,
    product_sku, product_barcode, product_category, product_brand,
    batch_number,
    quantity, unit_rate, discount_amount, tax_amount,
    net_amount, cogs_amount
)
SELECT 
    'INVOICE'                           AS source_type,
    si.id                               AS source_header_id,
    sid.id                              AS source_detail_id,
    si.invoice_number                   AS transaction_number,
    si.current_status                   AS header_status,
    si.business_id,
    biz.name                            AS business_name,
    si.branch_id,
    br.name                             AS branch_name,
    si.warehouse_id,
    wh.name                             AS warehouse_name,
    si.customer_id,
    c.name                              AS customer_name,
    si.sales_person_id,
    sp.name                             AS sales_person_name,
    si.currency_id,
    si.exchange_rate,
    si.invoice_date                     AS sale_datetime,
    sid.product_id,
    sid.product_type,
    sid.name                            AS product_name,
    p.sku                               AS product_sku,
    p.barcode                           AS product_barcode,
    pc.name                             AS product_category,
    p.brand_name                        AS product_brand,
    sid.batch_number,
    sid.detail_qty                      AS quantity,
    sid.detail_unit_rate                AS unit_rate,
    sid.detail_discount_amount          AS discount_amount,
    sid.detail_tax_amount               AS tax_amount,
    sid.detail_total_amount             AS net_amount,
    sid.cogs                            AS cogs_amount
FROM `das-db`.sales_invoices si
INNER JOIN `das-db`.sales_invoice_details sid 
    ON sid.sales_invoice_id = si.id
LEFT JOIN `das-db`.businesses biz
    ON biz.id = si.business_id
LEFT JOIN `das-db`.branches br
    ON br.id = si.branch_id
    AND br.business_id = si.business_id
LEFT JOIN `das-db`.warehouses wh
    ON wh.id = si.warehouse_id
    AND wh.business_id = si.business_id
LEFT JOIN `das-db`.customers c
    ON c.id = si.customer_id
    AND c.business_id = si.business_id
LEFT JOIN `das-db`.sales_people sp
    ON sp.id = si.sales_person_id
LEFT JOIN `das-db`.products p
    ON p.id = sid.product_id
    AND p.business_id = si.business_id
LEFT JOIN `das-db`.product_categories pc
    ON pc.id = p.category_id
    AND pc.business_id = p.business_id
WHERE si.current_status IN ('Confirmed', 'Partial Paid', 'Paid');

-- ################################################################################
-- Part 2: INSERT POS Sales
INSERT INTO bi_database.fact_saless (
    source_type, source_header_id, source_detail_id,
    transaction_number, header_status,
    business_id, business_name,
    branch_id, branch_name,
    warehouse_id, warehouse_name,
    customer_id, customer_name,
    sales_person_id, sales_person_name,
    currency_id, exchange_rate, sale_datetime,
    product_id, product_type, product_name,
    product_sku, product_barcode, product_category, product_brand,
    batch_number,
    quantity, unit_rate, discount_amount, tax_amount,
    net_amount, cogs_amount
)
SELECT 
    'POS'                               AS source_type,
    pc2.id                              AS source_header_id,
    pcd.id                              AS source_detail_id,
    pc2.checkout_number                 AS transaction_number,
    pc2.current_status                  AS header_status,
    pc2.business_id,
    biz.name                            AS business_name,
    pc2.branch_id,
    br.name                             AS branch_name,
    pc2.warehouse_id,
    wh.name                             AS warehouse_name,
    pc2.customer_id,
    c.name                              AS customer_name,
    pc2.sales_person_id,
    sp.name                             AS sales_person_name,
    pc2.currency_id,
    pc2.exchange_rate,
    pc2.checkout_date                   AS sale_datetime,
    pcd.product_id,
    pcd.product_type,
    pcd.name                            AS product_name,
    p.sku                               AS product_sku,
    p.barcode                           AS product_barcode,
    pc.name                             AS product_category,
    p.brand_name                        AS product_brand,
    pcd.batch_number,
    pcd.detail_qty                      AS quantity,
    pcd.detail_unit_rate                AS unit_rate,
    pcd.detail_discount_amount          AS discount_amount,
    pcd.detail_tax_amount               AS tax_amount,
    pcd.detail_total_amount             AS net_amount,
    pcd.cogs                            AS cogs_amount
FROM `das-db`.pos_checkout_invoice_payments pc2
INNER JOIN `das-db`.pos_checkout_details pcd 
    ON pcd.pos_checkout_invoice_payment_id = pc2.id
LEFT JOIN `das-db`.businesses biz
    ON biz.id = pc2.business_id
LEFT JOIN `das-db`.branches br
    ON br.id = pc2.branch_id
    AND br.business_id = pc2.business_id
LEFT JOIN `das-db`.warehouses wh
    ON wh.id = pc2.warehouse_id
    AND wh.business_id = pc2.business_id
LEFT JOIN `das-db`.customers c
    ON c.id = pc2.customer_id
    AND c.business_id = pc2.business_id
LEFT JOIN `das-db`.sales_people sp
    ON sp.id = pc2.sales_person_id
LEFT JOIN `das-db`.products p
    ON p.id = pcd.product_id
    AND p.business_id = pc2.business_id
LEFT JOIN `das-db`.product_categories pc
    ON pc.id = p.category_id
    AND pc.business_id = p.business_id
WHERE pc2.current_status = 'Paid';

-- ################################################################
-- UPDATE fact_saless
-- SET margin_pct = CASE 
--     WHEN net_amount IS NOT NULL AND net_amount > 0 
--         THEN ROUND((gross_profit / net_amount) * 100, 2)
--     ELSE 0.00
-- END
-- WHERE margin_pct IS NULL OR margin_pct = 0;
-- 
-- ALTER TABLE bi_database.fact_saless
-- MODIFY COLUMN margin_pct DECIMAL(10,2)
-- GENERATED ALWAYS AS (
--     CASE
--         WHEN net_amount IS NOT NULL AND net_amount > 0
--             THEN ROUND(((net_amount - COALESCE(cogs_amount, 0)) / net_amount) * 100, 2)
--         ELSE 0.00
--     END
-- ) STORED;
-- ################################################################################
## ETL SCRIPT COMPLETED HERE
-- ################################################################################