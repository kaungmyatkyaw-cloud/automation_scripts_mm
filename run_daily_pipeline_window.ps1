$ErrorActionPreference = "Stop"

Set-Location -Path $PSScriptRoot

$PythonExe = (Get-Command python).Source

Write-Host "=================================================="
Write-Host "Starting Daily BI Database Pipeline: $(Get-Date)"
Write-Host "Working Dir: $(Get-Location)"
Write-Host "Python: $PythonExe"
Write-Host "=================================================="

# 1. Run Daily FS Sync SQL Script First
$fsSyncCode = @'
import os
import re
import mysql.connector
from dotenv import load_dotenv

load_dotenv()

def strip_sql_comments(sql: str) -> str:
    # Remove /* ... */ block comments
    sql = re.sub(r'/\*[\s\S]*?\*/', '', sql)
    # Remove -- line comments
    sql = re.sub(r'--[^\r\n]*', '', sql)
    return sql

conn = mysql.connector.connect(
    host=os.getenv('BI_DB_HOST'),
    user=os.getenv('BI_DB_USER'),
    password=os.getenv('BI_DB_PASS'),
    database=os.getenv('BI_DB_NAME'),
    port=int(os.getenv('BI_DB_PORT') or 25060),
    use_pure=True,
)
cursor = conn.cursor()

with open('queries/daily_fs_sync.sql', 'r', encoding='utf-8') as f:
    sql_script = strip_sql_comments(f.read())

for stmt in sql_script.split(';'):
    stmt = stmt.strip()
    if stmt:
        cursor.execute(stmt)
        if cursor.with_rows:
            cursor.fetchall()

conn.commit()
cursor.close()
conn.close()
print('[SUCCESS] Daily FS Sync SQL executed successfully!')
'@

& $PythonExe -c $fsSyncCode
if ($LASTEXITCODE -ne 0) { throw "Step 1 failed: Daily FS Sync SQL" }

# 2. Run update_products_in_db.py
Write-Host "Running update_products_in_db.py..."
& $PythonExe update_products_in_db.py
if ($LASTEXITCODE -ne 0) { throw "Step 2 failed: update_products_in_db.py" }

# 3. Run ABC Analysis Views SQL Script After
$abcViewsCode = @'
import os
import re
import mysql.connector
from dotenv import load_dotenv

load_dotenv()

def strip_sql_comments(sql: str) -> str:
    sql = re.sub(r'/\*[\s\S]*?\*/', '', sql)
    sql = re.sub(r'--[^\r\n]*', '', sql)
    return sql

conn = mysql.connector.connect(
    host=os.getenv('BI_DB_HOST'),
    user=os.getenv('BI_DB_USER'),
    password=os.getenv('BI_DB_PASS'),
    database=os.getenv('BI_DB_NAME'),
    port=int(os.getenv('BI_DB_PORT') or 25060),
    use_pure=True,
)
cursor = conn.cursor()

with open('queries/abc_analysis_views.sql', 'r', encoding='utf-8') as f:
    sql_script = strip_sql_comments(f.read())

for stmt in sql_script.split(';'):
    stmt = stmt.strip()
    if stmt:
        cursor.execute(stmt)
        if cursor.with_rows:
            cursor.fetchall()

conn.commit()
cursor.close()
conn.close()
print('[SUCCESS] ABC Analysis SQL script executed successfully!')
'@

& $PythonExe -c $abcViewsCode
if ($LASTEXITCODE -ne 0) { throw "Step 3 failed: ABC Analysis SQL script" }

# 4. Run etl_master_catalog.py
Write-Host "Running etl_master_catalog.py..."
& $PythonExe etl_master_catalog.py
if ($LASTEXITCODE -ne 0) { throw "Step 4 failed: etl_master_catalog.py" }

# 5. Run etl_purchase_bi.py
Write-Host "Running etl_purchase_bi.py..."
& $PythonExe etl_purchase_bi.py
if ($LASTEXITCODE -ne 0) { throw "Step 5 failed: etl_purchase_bi.py" }

Write-Host "=================================================="
Write-Host "Pipeline completed successfully at $(Get-Date)!"
Write-Host "=================================================="