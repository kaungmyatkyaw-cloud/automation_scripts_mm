-- ################################################################################
-- ETL PROCESS STATED HERE
-- ################################################################################

USE bi_database;
SET sql_safe_updates = 0;

TRUNCATE TABLE customers;
INSERT INTO bi_database.customers
SELECT * FROM `das-db`.customers;

TRUNCATE TABLE customer_groups;
INSERT INTO bi_database.customer_groups
SELECT * FROM `das-db`.customer_groups;

TRUNCATE TABLE sales_people;
INSERT INTO bi_database.sales_people 
SELECT * FROM `das-db`.sales_people ;

TRUNCATE TABLE bi_database.fact_saless;

-- Part 1: INSERT Invoice Sales
INSERT INTO bi_database.fact_saless (
    source_type, source_header_id, source_detail_id,
    transaction_number, header_status,
    business_id, branch_id, warehouse_id, customer_id,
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
    si.branch_id,
    si.warehouse_id,
    si.customer_id,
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
    business_id, branch_id, warehouse_id, customer_id,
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
    pc2.branch_id,
    pc2.warehouse_id,
    pc2.customer_id,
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
LEFT JOIN `das-db`.products p
    ON p.id = pcd.product_id
    AND p.business_id = pc2.business_id
LEFT JOIN `das-db`.product_categories pc
    ON pc.id = p.category_id
    AND pc.business_id = p.business_id
WHERE pc2.current_status = 'Paid';
-- ################################################################
UPDATE bi_database.fact_saless fs
INNER JOIN `das-db`.sales_invoices si 
    ON fs.source_header_id = si.id
    AND fs.source_type = 'INVOICE'
SET fs.sales_person_id = si.sales_person_id
WHERE fs.sales_person_id IS NULL;

UPDATE bi_database.fact_saless fs
INNER JOIN `das-db`.pos_checkout_invoice_payments pos 
    ON fs.source_header_id = pos.id
    AND fs.source_type = 'POS'
SET fs.sales_person_id = pos.sales_person_id
WHERE fs.sales_person_id IS NULL;

UPDATE fact_saless fs
JOIN `das-db`.branches b
  ON b.id = fs.branch_id
 AND b.business_id = fs.business_id
SET fs.branch_name = b.name;

UPDATE fact_saless fs
JOIN `das-db`.businesses b
  ON b.id = fs.business_id 
SET fs.business_name = b.name;

UPDATE fact_saless fs
JOIN `das-db`.warehouses w
  ON w.id = fs.warehouse_id 
 AND w.business_id = fs.business_id
SET fs.warehouse_name = w.name;

UPDATE fact_saless fs
JOIN `das-db`.warehouses w
  ON w.id = fs.warehouse_id 
 AND w.business_id = fs.business_id
SET fs.warehouse_name = w.name;

UPDATE fact_saless fs
JOIN `das-db`.customers c 
  ON c.id = fs.customer_id 
 AND c.business_id = fs.business_id
SET fs.customer_name = c.name;

UPDATE fact_saless
SET margin_pct = CASE 
    WHEN net_amount IS NOT NULL AND net_amount > 0 
        THEN ROUND((gross_profit / net_amount) * 100, 2)
    ELSE 0.00
END
WHERE margin_pct IS NULL OR margin_pct = 0;

-- ################################################################################
## ETL SCRIPT COMPLETED HERE
-- ################################################################################