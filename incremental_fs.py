import os
from pathlib import Path
import numpy as np
import pandas as pd
import pymysql
from dotenv import load_dotenv
from sqlalchemy import create_engine, text

ENV_PATH = Path(__file__).resolve().parent / ".env"
load_dotenv(dotenv_path=ENV_PATH, override=True)


def get_db_config(db_key: str) -> dict:
    default_host = "localhost" if db_key == "TARGET_DB" else ""
    default_port = 3306 if db_key == "TARGET_DB" else 25060
    return {
        "user": (os.getenv(f"{db_key}_USER") or "").strip(),
        "password": (os.getenv(f"{db_key}_PASSWORD") or "").strip(),
        "host": (os.getenv(f"{db_key}_HOST") or default_host).strip(),
        "port": int((os.getenv(f"{db_key}_PORT") or default_port)),
        "database": (os.getenv(f"{db_key}_NAME") or "").strip(),
    }


def get_engine(db_key: str):
    cfg = get_db_config(db_key)
    url = (
        f"mysql+pymysql://{cfg['user']}:{cfg['password']}"
        f"@{cfg['host']}:{cfg['port']}/{cfg['database']}"
    )
    if db_key == "SRC_DB":
        return create_engine(
            url,
            connect_args={"ssl": {"reject_server_certificate": True}},
            pool_pre_ping=True,
        )
    return create_engine(url, pool_pre_ping=True)


def get_target_writable_columns(tgt_conn, table_name: str = "fact_saless") -> list:
    rows = tgt_conn.execute(text(f"SHOW COLUMNS FROM `{table_name}`")).fetchall()
    writable_cols = []
    for row in rows:
        # row structure: Field, Type, Null, Key, Default, Extra
        col_name = row[0]
        extra = str(row[5] or "").upper()
        if "GENERATED" in extra:
            continue
        writable_cols.append(col_name)
    return writable_cols


def prepare_records(df: pd.DataFrame, allowed_cols: list) -> list:
    if df.empty:
        return []
    cols_to_use = [c for c in df.columns if c in allowed_cols]
    clean_df = df[cols_to_use].copy()
    clean_df = clean_df.replace({np.nan: None, pd.NA: None})
    clean_df = clean_df.where(pd.notnull(clean_df), None)
    return clean_df.to_dict(orient="records")


def upsert_records(raw_conn, records: list, table_name: str = "fact_saless"):
    if not records:
        return
    columns = list(records[0].keys())
    col_names = ", ".join([f"`{c}`" for c in columns])
    placeholders = ", ".join([f"%({c})s" for c in columns])
    update_cols = [f"`{c}` = VALUES(`{c}`)" for c in columns if c != "fact_sale_id"]
    update_str = ", ".join(update_cols)

    sql = f"""
        INSERT INTO `{table_name}` ({col_names})
        VALUES ({placeholders})
        ON DUPLICATE KEY UPDATE {update_str};
    """
    with raw_conn.cursor() as cursor:
        chunk_size = 1000
        for i in range(0, len(records), chunk_size):
            cursor.executemany(sql, records[i : i + chunk_size])
        raw_conn.commit()


def run_incremental_sync():
    table_name = "fact_saless"
    src_cfg = get_db_config("SRC_DB")
    tgt_cfg = get_db_config("TARGET_DB")

    print("Connecting to Source and Target databases...")
    print(f"Loaded .env from: {ENV_PATH} (exists={ENV_PATH.exists()})")
    print(f"Source -> user={src_cfg['user']}@{src_cfg['host']}:{src_cfg['port']}/{src_cfg['database']}")
    print(f"Target -> user={tgt_cfg['user']}@{tgt_cfg['host']}:{tgt_cfg['port']}/{tgt_cfg['database']}")

    src_engine = get_engine("SRC_DB")
    tgt_engine = get_engine("TARGET_DB")

    raw_conn = None
    try:
        with tgt_engine.connect() as tgt_conn:
            result = tgt_conn.execute(
                text(f"SELECT MAX(sale_date) AS max_date FROM `{table_name}`")
            ).fetchone()
            last_date = result[0] if result and result[0] else "1970-01-01"
            target_cols = get_target_writable_columns(tgt_conn, table_name)

        print(f"Last synced date in Target: {last_date}")

        query = text(f"SELECT * FROM `{table_name}` WHERE sale_date >= :last_date")
        df = pd.read_sql(query, src_engine, params={"last_date": str(last_date)})
        print(f"Found {len(df)} rows to sync from Source based on date.")

        if not df.empty and "fact_sale_id" in df.columns:
            df["fact_sale_id"] = pd.to_numeric(df["fact_sale_id"], errors="coerce")
            df = df.dropna(subset=["fact_sale_id"])

        if not df.empty:
            missing_in_target = [
                c for c in df.columns if c not in target_cols and c not in ("sale_date", "gross_profit")
            ]
            if missing_in_target:
                print(f"Warning: Columns in Source not found in Target (skipped): {missing_in_target}")

        raw_conn = pymysql.connect(
            host=tgt_cfg["host"],
            port=tgt_cfg["port"],
            user=tgt_cfg["user"],
            password=tgt_cfg["password"],
            database=tgt_cfg["database"],
            cursorclass=pymysql.cursors.DictCursor,
        )

        # 1. Date-based incremental upsert
        records = prepare_records(df, target_cols)
        if records:
            upsert_records(raw_conn, records, table_name)
            print(f"Synced {len(records)} date-incremental rows successfully.")
        else:
            print("No date-incremental rows to upsert.")

        # 2. Reconciliation & missing IDs check
        print("Performing reconciliation check between Source and Target IDs...")
        src_ids_df = pd.read_sql(f"SELECT fact_sale_id FROM `{table_name}`", src_engine)
        tgt_ids_df = pd.read_sql(f"SELECT fact_sale_id FROM `{table_name}`", tgt_engine)

        src_ids = set(pd.to_numeric(src_ids_df["fact_sale_id"], errors="coerce").dropna().astype(int))
        tgt_ids = set(pd.to_numeric(tgt_ids_df["fact_sale_id"], errors="coerce").dropna().astype(int))
        missing_ids = sorted(list(src_ids - tgt_ids))

        print(f"Reconciliation Status -> Source Total IDs: {len(src_ids)} | Target Total IDs: {len(tgt_ids)}")
        print(f"Missing IDs found in Target: {len(missing_ids)}")

        if missing_ids:
            print("Fetching and syncing missing IDs...")
            batch_size = 1000
            for i in range(0, len(missing_ids), batch_size):
                batch_ids = missing_ids[i : i + batch_size]
                id_list_str = ", ".join(map(str, batch_ids))
                missing_query = f"SELECT * FROM `{table_name}` WHERE fact_sale_id IN ({id_list_str})"
                missing_df = pd.read_sql(missing_query, src_engine)

                if not missing_df.empty and "fact_sale_id" in missing_df.columns:
                    missing_df["fact_sale_id"] = pd.to_numeric(missing_df["fact_sale_id"], errors="coerce")
                    missing_df = missing_df.dropna(subset=["fact_sale_id"])

                miss_records = prepare_records(missing_df, target_cols)
                if miss_records:
                    upsert_records(raw_conn, miss_records, table_name)
            print("All missing IDs successfully synchronized!")
        else:
            print("Target is 100% in sync with Source. No missing records.")

        print("Incremental sync and reconciliation completed successfully!")

    except Exception as e:
        print(f"Incremental sync failed: {e}")
    finally:
        if raw_conn is not None:
            raw_conn.close()


if __name__ == "__main__":
    run_incremental_sync()