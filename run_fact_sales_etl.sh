#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Paths & Configuration
# ==============================================================================
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${1:-${SCRIPT_DIR}/.env}"
LOG_DIR="${LOG_DIR:-${SCRIPT_DIR}/logs}"
mkdir -p "${LOG_DIR}"

RUN_TS="$(date '+%Y-%m-%d_%H-%M-%S')"
LOG_FILE="${LOG_DIR}/fact_sales_etl_${RUN_TS}.log"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" | tee -a "${LOG_FILE}"
}

# ==============================================================================
# Safe Load Only Required ETL Variables from .env
# ==============================================================================
if [[ ! -f "${ENV_FILE}" ]]; then
    echo "ERROR: .env file not found at: ${ENV_FILE}" >&2
    exit 1
fi

while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    [[ -z "${line// }" || "${line}" =~ ^[[:space:]]*# ]] && continue
    if [[ "${line}" =~ ^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
        key="${BASH_REMATCH[1]}"
        val="${BASH_REMATCH[2]}"
        val="${val#"${val%%[![:space:]]*}"}"
        val="${val%"${val##*[![:space:]]}"}"
        if [[ "${val}" =~ ^\"(.*)\"$ || "${val}" =~ ^\'(.*)\'$ ]]; then
            val="${BASH_REMATCH[1]}"
        fi
        case "${key}" in
            BI_DB_HOST|BI_DB_PORT|BI_DB_USER|BI_DB_PASS|BI_DB_NAME|DAS_DB_NAME)
                export "${key}=${val}"
                ;;
        esac
    fi
done < "${ENV_FILE}"

: "${BI_DB_HOST:?Missing BI_DB_HOST in .env}"
: "${BI_DB_PORT:?Missing BI_DB_PORT in .env}"
: "${BI_DB_USER:?Missing BI_DB_USER in .env}"
: "${BI_DB_PASS:?Missing BI_DB_PASS in .env}"
: "${BI_DB_NAME:?Missing BI_DB_NAME in .env}"
: "${DAS_DB_NAME:?Missing DAS_DB_NAME in .env}"

export MYSQL_PWD="${BI_DB_PASS}"

MYSQL_CMD=(
    mysql
    --host="${BI_DB_HOST}"
    --port="${BI_DB_PORT}"
    --user="${BI_DB_USER}"
    --default-character-set=utf8mb4
)

log "Starting TRUNCATE & FULL INSERT ETL for ${BI_DB_NAME}.fact_saless from ${DAS_DB_NAME}..."
log "Log file: ${LOG_FILE}"

# ==============================================================================
# Step 1: TRUNCATE & INSERT Invoice + POS Sales
# ==============================================================================
"${MYSQL_CMD[@]}" --batch --raw "${BI_DB_NAME}" <<SQL >> "${LOG_FILE}" 2>&1
USE \`${BI_DB_NAME}\`;
SET sql_safe_updates = 0;

TRUNCATE TABLE \`${BI_DB_NAME}\`.fact_saless;

-- ################################################################################
-- Part 1: INSERT Invoice Sales
INSERT INTO \`${BI_DB_NAME}\`.fact_saless (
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
FROM \`${DAS_DB_NAME}\`.sales_invoices si
INNER JOIN \`${DAS_DB_NAME}\`.sales_invoice_details sid 
    ON sid.sales_invoice_id = si.id
LEFT JOIN \`${DAS_DB_NAME}\`.businesses biz
    ON biz.id = si.business_id
LEFT JOIN \`${DAS_DB_NAME}\`.branches br
    ON br.id = si.branch_id
    AND br.business_id = si.business_id
LEFT JOIN \`${DAS_DB_NAME}\`.warehouses wh
    ON wh.id = si.warehouse_id
    AND wh.business_id = si.business_id
LEFT JOIN \`${DAS_DB_NAME}\`.customers c
    ON c.id = si.customer_id
    AND c.business_id = si.business_id
LEFT JOIN \`${DAS_DB_NAME}\`.sales_people sp
    ON sp.id = si.sales_person_id
LEFT JOIN \`${DAS_DB_NAME}\`.products p
    ON p.id = sid.product_id
    AND p.business_id = si.business_id
LEFT JOIN \`${DAS_DB_NAME}\`.product_categories pc
    ON pc.id = p.category_id
    AND pc.business_id = p.business_id
WHERE si.current_status IN ('Confirmed', 'Partial Paid', 'Paid');

-- ################################################################################
-- Part 2: INSERT POS Sales
INSERT INTO \`${BI_DB_NAME}\`.fact_saless (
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
FROM \`${DAS_DB_NAME}\`.pos_checkout_invoice_payments pc2
INNER JOIN \`${DAS_DB_NAME}\`.pos_checkout_details pcd 
    ON pcd.pos_checkout_invoice_payment_id = pc2.id
LEFT JOIN \`${DAS_DB_NAME}\`.businesses biz
    ON biz.id = pc2.business_id
LEFT JOIN \`${DAS_DB_NAME}\`.branches br
    ON br.id = pc2.branch_id
    AND br.business_id = pc2.business_id
LEFT JOIN \`${DAS_DB_NAME}\`.warehouses wh
    ON wh.id = pc2.warehouse_id
    AND wh.business_id = pc2.business_id
LEFT JOIN \`${DAS_DB_NAME}\`.customers c
    ON c.id = pc2.customer_id
    AND c.business_id = pc2.business_id
LEFT JOIN \`${DAS_DB_NAME}\`.sales_people sp
    ON sp.id = pc2.sales_person_id
LEFT JOIN \`${DAS_DB_NAME}\`.products p
    ON p.id = pcd.product_id
    AND p.business_id = pc2.business_id
LEFT JOIN \`${DAS_DB_NAME}\`.product_categories pc
    ON pc.id = p.category_id
    AND pc.business_id = p.business_id
WHERE pc2.current_status = 'Paid';
SQL

log "TRUNCATE & INSERT completed. Querying table summary..."

# ==============================================================================
# Step 2: Summary Query After ETL
# ==============================================================================
"${MYSQL_CMD[@]}" --table "${BI_DB_NAME}" <<SQL | tee -a "${LOG_FILE}"
SELECT 
    source_type,
    COUNT(*)                                                        AS total_rows,
    COUNT(DISTINCT transaction_number)                              AS distinct_transactions,
    MIN(sale_datetime)                                              AS min_sale_datetime,
    MAX(sale_datetime)                                              AS max_sale_datetime,
    ROUND(SUM(COALESCE(net_amount, 0)), 2)                          AS total_net_amount,
    ROUND(SUM(COALESCE(cogs_amount, 0)), 2)                         AS total_cogs_amount,
    ROUND(SUM(COALESCE(gross_profit, 0)), 2)                        AS total_gross_profit,
    ROUND(
        CASE 
            WHEN SUM(COALESCE(net_amount, 0)) > 0 
                THEN (SUM(COALESCE(gross_profit, 0)) / SUM(net_amount)) * 100
            ELSE 0 
        END, 2
    )                                                               AS weighted_margin_pct
FROM \`${BI_DB_NAME}\`.fact_saless
GROUP BY source_type
ORDER BY source_type;
SQL

log "ETL & summary completed successfully."

# ==============================================================================
# Step 3: Refresh Sales ABC & Replenishment Views
# ==============================================================================
ABC_RPNM_SQL="${SCRIPT_DIR}/queries/sales_abc_n_rpnm_vw.sql"

if [[ ! -f "${ABC_RPNM_SQL}" ]]; then
    log "ERROR: SQL file not found at: ${ABC_RPNM_SQL}"
    exit 1
fi

log "Executing ${ABC_RPNM_SQL} against ${DAS_DB_NAME}..."
"${MYSQL_CMD[@]}" --batch --raw "${DAS_DB_NAME}" < "${ABC_RPNM_SQL}" >> "${LOG_FILE}" 2>&1
log "Executed sales_abc_n_rpnm_vw.sql successfully."

log "ETL & summary completed successfully."
