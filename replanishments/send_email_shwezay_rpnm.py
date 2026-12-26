import os
import smtplib
import warnings
from datetime import datetime
from email import encoders
from email.mime.base import MIMEBase
from email.mime.multipart import MIMEMultipart
from email.mime.text import MIMEText
from pathlib import Path
from typing import Optional

import gspread
import pandas as pd
import pymysql
from dotenv import load_dotenv
from google.oauth2.service_account import Credentials

# ==========================================
# 0. INITIAL SETTINGS & ENVIRONMENT SETUP
# ==========================================
warnings.filterwarnings("ignore", category=UserWarning, module="pandas")
warnings.filterwarnings("ignore", category=UserWarning, module="pandas.io.sql")

CURRENT_DIR = Path(__file__).resolve().parent
ENV_FILE_PATH = CURRENT_DIR.parent / ".env"

if not ENV_FILE_PATH.exists():
    raise FileNotFoundError(f"❌ .env file not found at: {ENV_FILE_PATH}")

load_dotenv(dotenv_path=ENV_FILE_PATH, override=True)

TESTING_MODE = False
ENABLE_GOOGLE_SHEET_SYNC = True
EXPORT_DIR = CURRENT_DIR / "exports"
EXPORT_DIR.mkdir(parents=True, exist_ok=True)

# MySQL Configuration
DB_HOST = os.getenv("BI_DB_HOST", "")
DB_PORT = int(os.getenv("BI_DB_PORT", 25060))
DB_USER = os.getenv("BI_DB_USER", "kgmyatkyaw")
DB_PASS = os.getenv("BI_DB_PASS", "")
DB_NAME = os.getenv("BI_DB_NAME", "bi_database")

VIEW_NAME = "bi_database.vw_shwezay_all_stores_inventory_v"

# Google Sheet Configuration (matches .env)
GOOGLE_SHEET_ID = os.getenv(
    "SHWEZAY_REPLANISHMENT_SPREADSHEET_ID",
    "1jBPzWQ49Ls7TGgTVxamUQ1p9WDarNCt9wqvBzeFPQgg",
)
SERVICE_ACCOUNT_FILE = os.path.join(CURRENT_DIR, "service_account_update.json")

# Multi-Branch Mapping Configuration
BRANCH_CONFIG = {
    "npt": {
        "b_id": "2d393763-d5c7-42be-b345-84b7be787f10",
        "display": "Shwe Zay NPT",
        "env_key": "shwezay_npt",  # .env မှာ ထည့်ပြီးရင် အလိုအလျောက် ဖတ်မယ်
        "split_by_branch": False,
    },
    "ygn": {
        "b_id": "ac4dd67c-738e-4dfe-a475-fc65f2a9ca08",
        "display": "Shwe Zay YGN",
        "env_key": "shwezay_ygn",
        "split_by_branch": False,
    },
    "kpg": {
        "b_id": "1eb52cc2-7a34-43d8-b646-67cc60402916",
        "display": "Shwe Zay KPG",
        "env_key": "shwezay_kpg",
        "split_by_branch": False,
    },
}

# Email Configuration (.env variables)
SENDER_EMAIL = os.getenv("SMTP_SENDER_EMAIL", "")
SENDER_PASSWORD = os.getenv("SMTP_SENDER_PASSWORD", "")


def parse_email_list(raw_value: str) -> list:
    return [item.strip() for item in raw_value.split(",") if item.strip()]


COMMON_EMAILS = parse_email_list(os.getenv("shwezay_email", ""))
CC_EMAILS = parse_email_list(os.getenv("cccccc", ""))

# COLOR PALETTE FOR REPLENISHMENT STATUS
COLOR_SHORTAGE = "#ef4444"
COLOR_URGENT = "#f97316"
COLOR_IDENTIFIED = "#10b981"
COLOR_NO_NEED = "#64748b"
COLOR_PRIMARY = "#004b87"


# ==========================================
# HELPER FUNCTIONS
# ==========================================
def get_receivers_for_branch(branch_env_key: str) -> list:
    """Combines shwezay_email and branch-specific env variable from .env."""
    branch_emails = parse_email_list(os.getenv(branch_env_key, ""))
    combined = list(dict.fromkeys(COMMON_EMAILS + branch_emails))
    return combined


def get_replenishment_query(
    business_id: str, branch_id: Optional[int] = None
) -> str:
    """Queries directly from vw_shwezay_all_stores_inventory_v."""
    branch_filter = f" AND branch_id = {branch_id}" if branch_id is not None else ""
    return f"""
    SELECT *
    FROM {VIEW_NAME}
    WHERE business_id = '{business_id}'{branch_filter}
    ORDER BY weekly_revenue_loss DESC;
    """


def get_alert_style(alert_status: str) -> tuple:
    if alert_status == "OK":
        return "#e6f4ea", "#137333"
    if "Orange" in alert_status or "Near Expiry" in alert_status:
        return "#feefe3", "#b06000"
    return "#fce8e6", "#c5221f"


def update_google_sheet(df: pd.DataFrame, store_display_name: str):
    """Updates Google Sheet with 1 sheet per store, excluding cost/margin columns."""
    if not ENABLE_GOOGLE_SHEET_SYNC:
        print(f"⏭️ Google Sheet sync disabled for [{store_display_name}].")
        return

    if not os.path.exists(SERVICE_ACCOUNT_FILE):
        print(
            f"⚠️ Service account file not found at {SERVICE_ACCOUNT_FILE}. Skipping Google Sheet update."
        )
        return

    try:
        scope = [
            "https://www.googleapis.com/auth/spreadsheets",
            "https://www.googleapis.com/auth/drive",
        ]
        creds = Credentials.from_service_account_file(
            SERVICE_ACCOUNT_FILE, scopes=scope
        )
        client = gspread.authorize(creds)  # type: ignore

        spreadsheet = client.open_by_key(GOOGLE_SHEET_ID)

        excluded_cols = [
            "last_purchase_cost",
            "actual_margin_amount",
            "actual_margin_percentage",
            "weekly_margin_loss",
        ]
        sheet_df = df.drop(
            columns=[col for col in excluded_cols if col in df.columns],
            errors="ignore",
        ).copy()

        for col in sheet_df.select_dtypes(
            include=["object", "datetime64", "datetimetz"]
        ).columns:
            sheet_df[col] = (
                sheet_df[col].astype(str).replace(["NaT", "None", "nan"], "")
            )

        sheet_title = store_display_name[:100]
        try:
            worksheet = spreadsheet.worksheet(sheet_title)
            worksheet.clear()
        except gspread.exceptions.WorksheetNotFound:
            worksheet = spreadsheet.add_worksheet(
                title=sheet_title, rows=1000, cols=30
            )

        data_to_upload = [
            sheet_df.columns.tolist()
        ] + sheet_df.fillna("").values.tolist()
        worksheet.update(data_to_upload)
        print(f"✅ Google Sheet updated successfully for [{sheet_title}]!")

    except Exception as e:
        print(
            f"❌ Failed to update Google Sheet for [{store_display_name}]: {str(e)}"
        )


def send_replenishment_email(
    df: pd.DataFrame,
    store_display_name: str,
    store_code: str,
    date_str: str,
    sender: str,
    password: str,
    receivers: list,
    cc_receivers: Optional[list] = None,
):
    if df.empty:
        print(f"⚠️ DataFrame for {store_display_name} is empty. Skipping email.")
        return

    if not receivers:
        print(
            f"⚠️ No receiver emails found in .env for {store_display_name}. Skipping email."
        )
        return

    cc_list = list(dict.fromkeys(cc_receivers or []))
    cc_list = [addr for addr in cc_list if addr not in receivers]

    needed_df = df[
        df["stock_status"].str.contains(
            "Shortage|Urgent need|Identified need",
            case=False,
            regex=True,
            na=False,
        )
    ].copy()
    needed_df = needed_df.sort_values(by="weekly_revenue_loss", ascending=False)

    shortage_count = len(
        df[df["stock_status"].str.contains("Shortage", case=False, na=False)]
    )
    urgent_count = len(
        df[df["stock_status"].str.contains("Urgent need", case=False, na=False)]
    )
    identified_count = len(
        df[
            df["stock_status"].str.contains(
                "Identified need", case=False, na=False
            )
        ]
    )
    total_propositions = len(needed_df)

    branch_summary_html = ""
    if "branch_name" in df.columns or "warehouse_name" in df.columns:
        group_cols = [
            c for c in ["branch_name", "warehouse_name"] if c in df.columns
        ]
        branch_grp = (
            needed_df.groupby(group_cols, dropna=False)
            .agg(skus=("sku", "count"), rev_loss=("weekly_revenue_loss", "sum"))
            .reset_index()
        )
        if not branch_grp.empty:
            chips = []
            for _, b_row in branch_grp.iterrows():
                b_label = (
                    " / ".join(
                        str(b_row[c]) for c in group_cols if pd.notnull(b_row[c])
                    )
                    or "Default Branch"
                )
                chips.append(
                    f"<span style='display:inline-block; background:#e2e8f0; color:#0f172a; "
                    f"padding:3px 8px; border-radius:4px; font-size:11.5px; margin:2px 4px 2px 0;'>"
                    f"<b>{b_label}</b>: {int(b_row['skus'])} SKUs (MMK {b_row['rev_loss']:,.0f})</span>"
                )
            branch_summary_html = (
                f"<div style='margin-bottom:14px; font-size:12px; color:#334155;'>"
                f"<b>Branches / Warehouses Included:</b> {''.join(chips)}</div>"
            )

    alerts_df = df[df["MasterdataAlert"] != "OK"]
    alert_counts = alerts_df["MasterdataAlert"].value_counts()

    if not alert_counts.empty:
        alert_summary_items = []
        for alert_name, count in alert_counts.items():
            bg_col, text_col = get_alert_style(str(alert_name))
            badge_html = (
                f"<span style='background-color: {bg_col}; color: {text_col}; "
                f"padding: 3px 6px; border-radius: 4px; font-weight: bold; font-size: 11px;'>"
                f"{alert_name}</span>"
            )
            alert_summary_items.append(
                f"<li style='margin-bottom: 6px;'>{badge_html} : <b>{count} SKUs</b></li>"
            )
        alert_summary_html = "".join(alert_summary_items)
    else:
        ok_bg, ok_text = get_alert_style("OK")
        alert_summary_html = (
            f"<li style='margin-bottom: 6px;'>"
            f"<span style='background-color: {ok_bg}; color: {ok_text}; "
            f"padding: 3px 6px; border-radius: 4px; font-weight: bold; font-size: 11px;'>OK</span> "
            f": <b>All Masterdata OK (0 Alerts)</b></li>"
        )

    loss_skus_df = needed_df[needed_df["weekly_revenue_loss"] > 0]
    total_loss_skus = len(loss_skus_df)
    total_loss_amount = needed_df["weekly_revenue_loss"].sum()
    total_margin_loss_amount = needed_df["weekly_margin_loss"].sum()
    margin_pct_str = (
        f"{(total_margin_loss_amount / total_loss_amount) * 100:.1f}%"
        if total_loss_amount > 0
        else "0.0%"
    )

    table_rows_html = ""
    for _, row in needed_df.iterrows():
        status_text = str(row.get("stock_status", ""))
        if "Shortage" in status_text:
            badge_color, clean_status = COLOR_SHORTAGE, "Shortage"
        elif "Urgent" in status_text:
            badge_color, clean_status = COLOR_URGENT, "Urgent need"
        else:
            badge_color, clean_status = COLOR_IDENTIFIED, "Identified need"

        alert_status = row.get("MasterdataAlert", "OK")
        alert_bg, alert_color = get_alert_style(str(alert_status))
        branch_text = str(row.get("branch_name") or row.get("warehouse_name") or "-")

        last_cost = (
            f"{row['last_purchase_cost']:,.0f}"
            if pd.notnull(row["last_purchase_cost"])
            else "N/A"
        )
        margin_amt = (
            f"{row['actual_margin_amount']:,.0f}"
            if pd.notnull(row["actual_margin_amount"])
            else "N/A"
        )
        margin_pct = (
            f"{row['actual_margin_percentage']:.1f}%"
            if pd.notnull(row["actual_margin_percentage"])
            else "N/A"
        )
        rev_loss = (
            f"{row['weekly_revenue_loss']:,.0f}"
            if pd.notnull(row["weekly_revenue_loss"])
            else "0"
        )
        mgn_loss = (
            f"{row['weekly_margin_loss']:,.0f}"
            if pd.notnull(row["weekly_margin_loss"])
            else "0"
        )

        table_rows_html += f"""
        <tr>
            <td style="padding: 8px 10px; border-bottom: 1px solid #e2e8f0; white-space: nowrap;">
                <span style="background-color: {badge_color}; color: white; padding: 3px 8px; border-radius: 4px; font-weight: bold; font-size: 11px;">{clean_status}</span>
            </td>
            <td style="padding: 8px 10px; border-bottom: 1px solid #e2e8f0; white-space: nowrap; color:#334155;">{branch_text}</td>
            <td style="padding: 8px 10px; border-bottom: 1px solid #e2e8f0; font-weight: 600;">{row['sku']}</td>
            <td style="padding: 8px 10px; border-bottom: 1px solid #e2e8f0;">{row['product_name']}</td>
            <td style="padding: 8px 10px; border-bottom: 1px solid #e2e8f0; text-align: right;">{row['total_stock']:,.0f}</td>
            <td style="padding: 8px 10px; border-bottom: 1px solid #e2e8f0; text-align: right;">{row['avg_weekly_sales']:,.2f}</td>
            <td style="padding: 8px 10px; border-bottom: 1px solid #e2e8f0; text-align: right; font-weight: bold; color: #004b87;">{row['recommended_replenishment_qty']:,.0f}</td>
            <td style="padding: 8px 10px; border-bottom: 1px solid #e2e8f0; text-align: right; font-weight: bold; color: #dc2626;">{rev_loss}</td>
            <td style="padding: 8px 10px; border-bottom: 1px solid #e2e8f0; text-align: right; font-weight: bold; color: #d97706;">{mgn_loss}</td>
            <td style="padding: 8px 10px; border-bottom: 1px solid #e2e8f0; text-align: right;">{row['standard_selling_price']:,.0f}</td>
            <td style="padding: 8px 10px; border-bottom: 1px solid #e2e8f0; text-align: right; color: #64748b;">{last_cost}</td>
            <td style="padding: 8px 10px; border-bottom: 1px solid #e2e8f0; text-align: right; font-weight: 600;">{margin_amt}</td>
            <td style="padding: 8px 10px; border-bottom: 1px solid #e2e8f0; white-space: nowrap;">
                <span style="background-color: {alert_bg}; color: {alert_color}; padding: 3px 6px; border-radius: 4px; font-weight: bold; font-size: 10px;">{alert_status}</span>
            </td>
            <td style="padding: 8px 10px; border-bottom: 1px solid #e2e8f0; text-align: right; font-weight: 600; color: #16a34a;">{margin_pct}</td>
        </tr>
        """

    email_subject = (
        f"Shwe Zay {store_code.upper()} report - Replenishment - {date_str}"
    )

    html_body = f"""
    <!DOCTYPE html>
    <html>
      <head>
        <meta charset="utf-8">
        <style>
          body {{ font-family: system-ui, -apple-system, 'Segoe UI', Roboto, Helvetica, Arial, sans-serif; color: #1e293b; background-color: #f1f5f9; margin: 0; padding: 10px; }}
          .container {{ width: 100%; background-color: #ffffff; border-radius: 8px; padding: 20px; box-sizing: border-box; }}
          .header {{ border-bottom: 3px solid #004b87; padding-bottom: 12px; margin-bottom: 20px; }}
          .header h2 {{ color: #004b87; margin: 0; font-size: 22px; }}
          .summary-card {{ background: #f8fafc; border: 1px solid #e2e8f0; border-radius: 6px; padding: 16px; margin-bottom: 18px; display: flex; flex-wrap: wrap; gap: 20px; }}
          .summary-box {{ flex: 1; min-width: 240px; }}
          .summary-box-bordered {{ flex: 1; min-width: 240px; border-left: 2px solid #e2e8f0; padding-left: 20px; }}
          .section-title {{ color: #004b87; font-size: 16px; font-weight: 700; margin-top: 24px; margin-bottom: 12px; border-bottom: 2px solid #e2e8f0; padding-bottom: 6px; }}
          .table-responsive {{ width: 100%; overflow-x: auto; }}
          table.styled-table {{ border-collapse: collapse; width: 100%; font-size: 12px; }}
          table.styled-table th {{ background-color: #004b87; color: #ffffff; padding: 10px; text-align: left; white-space: nowrap; }}
        </style>
      </head>
      <body>
        <div class="container">
          <div class="header">
            <h2>{store_display_name} Replenishment Report</h2>
          </div>
          <div class="section-title">1. Weekly Replenishment Summary</div>
          <div class="summary-card">
            <div class="summary-box">
              <b style="color: #004b87;">📦 Stock Status Overview</b>
              <ul style="margin: 8px 0 0 0; padding-left: 18px; font-size: 13px;">
                <li style="color: {COLOR_SHORTAGE};">🚨 <b>Shortage:</b> <span style="color: #1e293b;">{shortage_count} SKUs</span></li>
                <li style="color: {COLOR_URGENT};">⚠️ <b>Urgent need:</b> <span style="color: #1e293b;">{urgent_count} SKUs</span></li>
                <li style="color: {COLOR_IDENTIFIED};">✅ <b>Identified need:</b> <span style="color: #1e293b;">{identified_count} SKUs</span></li>
              </ul>
            </div>
            <div class="summary-box-bordered">
              <b style="color: #004b87;">💰 Total Weekly Revenue Loss</b>
              <p style="margin: 8px 0 0 0; color: #dc2626; font-weight: 800; font-size: 18px;">MMK {total_loss_amount:,.0f}</p>
              <p style="margin: 4px 0 0 0; color: #d97706; font-weight: 700; font-size: 13px;">Weekly Margin Loss: MMK {total_margin_loss_amount:,.0f} ({margin_pct_str})</p>
              <p style="margin: 4px 0 0 0; color: #64748b; font-size: 12px;">Impacts <b>{total_loss_skus} SKUs</b> needing action</p>
            </div>
            <div class="summary-box-bordered">
              <b style="color: #004b87;">🚨 Alert Status Summary</b>
              <ul style="margin: 8px 0 0 0; padding-left: 0; font-size: 12.5px; list-style: none;">
                {alert_summary_html}
              </ul>
            </div>
          </div>
          {branch_summary_html}
          <div class="section-title">2. Detailed Replenishment Propositions ({total_propositions} SKUs)</div>
          <div class="table-responsive">
            <table class="styled-table">
              <thead>
                <tr>
                  <th>Status</th>
                  <th>Branch / WH</th>
                  <th>SKU</th>
                  <th>Product Name</th>
                  <th style="text-align: right;">Current Stock</th>
                  <th style="text-align: right;">Avg Sales/Wk</th>
                  <th style="text-align: right;">Rec. Order Qty</th>
                  <th style="text-align: right;">Weekly Rev. Loss</th>
                  <th style="text-align: right;">Weekly Margin Loss</th>
                  <th style="text-align: right;">Selling Price</th>
                  <th style="text-align: right;">Last Cost</th>
                  <th style="text-align: right;">Margin (MMK)</th>
                  <th>Alert Status</th>
                  <th style="text-align: right;">Margin (%)</th>
                </tr>
              </thead>
              <tbody>
                {table_rows_html}
              </tbody>
            </table>
          </div>
        </div>
      </body>
    </html>
    """

    msg = MIMEMultipart("alternative")
    msg["From"] = sender
    msg["To"] = ", ".join(receivers)
    if cc_list:
        msg["Cc"] = ", ".join(cc_list)
    msg["Subject"] = email_subject
    msg.attach(MIMEText(html_body, "html"))

    csv_file_name = f"replenishment_{store_code}_{date_str}.csv"
    csv_path = EXPORT_DIR / csv_file_name
    df.to_csv(csv_path, index=False, encoding="utf-8-sig")

    with open(csv_path, "rb") as attachment:
        part = MIMEBase("application", "octet-stream")
        part.set_payload(attachment.read())
    encoders.encode_base64(part)
    part.add_header("Content-Disposition", f"attachment; filename={csv_file_name}")
    msg.attach(part)

    all_recipients = receivers + cc_list
    server = smtplib.SMTP("smtp.gmail.com", 587)
    server.starttls()
    server.login(sender, password)
    server.sendmail(sender, all_recipients, msg.as_string())
    server.quit()
    print(
        f"📧 Email sent for [{store_display_name}] -> To: {receivers} | Cc: {cc_list}"
    )


# ==========================================
# MAIN EXECUTION PIPELINE
# ==========================================
if __name__ == "__main__":
    if not SENDER_EMAIL or not SENDER_PASSWORD:
        raise ValueError(
            "❌ SMTP_SENDER_EMAIL and SMTP_SENDER_PASSWORD must be set in .env."
        )

    print("🚀 Starting ShweZay Production Replenishment Email Pipeline...")
    connection = None

    try:
        connection = pymysql.connect(
            host=DB_HOST,
            port=DB_PORT,
            user=DB_USER,
            password=DB_PASS,
            database=DB_NAME,
            charset="utf8mb4",
        )

        current_date_str = datetime.now().strftime("%Y-%m-%d")

        for store_code, store_info in BRANCH_CONFIG.items():
            b_id = store_info["b_id"]
            display_name = store_info["display"]
            env_key = store_info["env_key"]
            split_by_branch = bool(store_info.get("split_by_branch", False))

            branch_receivers = get_receivers_for_branch(env_key)
            print(f"\n📦 Processing [{display_name}]...")

            sql_query = get_replenishment_query(b_id)
            store_df = pd.read_sql(sql_query, connection)  # type: ignore

            if store_df.empty:
                print(f"⚠️ No data found for [{display_name}].")
                continue

            update_google_sheet(store_df, display_name)

            if split_by_branch and "branch_id" in store_df.columns:
                for br_id, br_df in store_df.groupby("branch_id", dropna=False):
                    br_name = (
                        str(br_df["branch_name"].iloc[0])
                        if "branch_name" in br_df.columns
                        and pd.notnull(br_df["branch_name"].iloc[0])
                        else f"Branch {br_id}"
                    )
                    send_replenishment_email(
                        df=br_df,
                        store_display_name=f"{display_name} - {br_name}",
                        store_code=f"{store_code}_b{br_id}",
                        date_str=current_date_str,
                        sender=SENDER_EMAIL,
                        password=SENDER_PASSWORD,
                        receivers=branch_receivers,
                        cc_receivers=CC_EMAILS,
                    )
            else:
                send_replenishment_email(
                    df=store_df,
                    store_display_name=display_name,
                    store_code=store_code,
                    date_str=current_date_str,
                    sender=SENDER_EMAIL,
                    password=SENDER_PASSWORD,
                    receivers=branch_receivers,
                    cc_receivers=CC_EMAILS,
                )

    finally:
        if connection is not None:
            connection.close()
            print("🔒 MySQL connection closed.")
