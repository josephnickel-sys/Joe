import os
import requests
import snowflake.connector
from datetime import datetime
import pytz

SLACK_WEBHOOK = os.environ["SLACK_WEBHOOK_URL"]
PHOTO_GOAL = int(os.environ.get("PHOTO_GOAL", "0"))

SF = dict(
    account=os.environ["SNOWFLAKE_ACCOUNT"],
    user=os.environ["SNOWFLAKE_USER"],
    password=os.environ["SNOWFLAKE_PASSWORD"],
    warehouse="OPERATIONS_ANALYTICS",
    database="IRC",
    schema="PUBLIC",
)


def sf_scalar(sql):
    conn = snowflake.connector.connect(**SF)
    cur = conn.cursor()
    cur.execute(sql)
    val = cur.fetchone()[0]
    cur.close()
    conn.close()
    return val


DETAIL_DONE_SQL = """
SELECT COUNT(DISTINCT STOCK_NUMBER)
FROM IRC.CARLI.VW_FACT_VEHICLE_STATUS_EVENT
WHERE ORGANIZATION_CODE = 'HEA'
  AND WORK_CENTER_NAME = 'Detail'
  AND STATUS_NAME = 'Detail Completed'
  AND UPDATE_TYPE = 'Vehicle'
  AND EVENT_DATETIME_UTC >= CONVERT_TIMEZONE('America/New_York', 'UTC',
      DATE_TRUNC('day', CONVERT_TIMEZONE('UTC', 'America/New_York', CURRENT_TIMESTAMP)))
"""

QC_PENDING_SQL = """
WITH latest_qc AS (
    SELECT STOCK_NUMBER, VIN, STATUS_NAME,
        ROW_NUMBER() OVER (PARTITION BY STOCK_NUMBER ORDER BY EVENT_DATETIME_UTC DESC) AS rn
    FROM IRC.CARLI.VW_FACT_VEHICLE_STATUS_EVENT
    WHERE ORGANIZATION_CODE = 'HEA'
      AND WORK_CENTER_NAME = 'QC'
      AND UPDATE_TYPE = 'Vehicle'
      AND EVENT_DATETIME_UTC >= DATEADD(day, -7, CURRENT_TIMESTAMP)
)
SELECT COUNT(*)
FROM latest_qc l
JOIN IRC.VTRAM.VW_VEHICLE_DETAIL v ON l.VIN = v.VIN
WHERE l.rn = 1
  AND l.STATUS_NAME = 'QC Pending'
  AND v.CARVANA_LOCATION_CODE = 'HEA-IC'
  AND v.CURRENT_STATE_ID IN (5, 6)
"""

PHOTO_PENDING_SQL = """
WITH latest AS (
    SELECT STOCK_NUMBER, VIN, STATUS_NAME,
        ROW_NUMBER() OVER (PARTITION BY STOCK_NUMBER ORDER BY EVENT_DATETIME_UTC DESC) AS rn
    FROM IRC.CARLI.VW_FACT_VEHICLE_STATUS_EVENT
    WHERE ORGANIZATION_CODE = 'HEA'
      AND UPDATE_TYPE = 'Vehicle'
)
SELECT COUNT(*)
FROM latest l
JOIN IRC.VTRAM.VW_VEHICLE_DETAIL v ON l.VIN = v.VIN
WHERE l.rn = 1
  AND l.STATUS_NAME = 'Photo Pending'
  AND v.CARVANA_LOCATION_CODE = 'HEA-IC'
"""

PHOTO_DONE_SQL = """
SELECT COUNT(DISTINCT STOCK_NUMBER)
FROM IRC.CARLI.VW_FACT_VEHICLE_STATUS_EVENT
WHERE ORGANIZATION_CODE = 'HEA'
  AND WORK_CENTER_NAME = 'Photo'
  AND STATUS_NAME = 'Photo Completed'
  AND UPDATE_TYPE = 'Vehicle'
  AND EVENT_DATETIME_UTC >= CONVERT_TIMEZONE('America/New_York', 'UTC',
      DATE_TRUNC('day', CONVERT_TIMEZONE('UTC', 'America/New_York', CURRENT_TIMESTAMP)))
"""


def main():
    detail_done = sf_scalar(DETAIL_DONE_SQL)
    qc_pending = sf_scalar(QC_PENDING_SQL)
    photo_pending = sf_scalar(PHOTO_PENDING_SQL)
    photo_done = sf_scalar(PHOTO_DONE_SQL)
    photo_remaining = max(0, PHOTO_GOAL - photo_done) if PHOTO_GOAL > 0 else None

    et = pytz.timezone("America/New_York")
    now = datetime.now(et).strftime("%-I:%M %p ET")

    photo_line = f"📷 *Photo Done:* {photo_done}"
    if PHOTO_GOAL > 0:
        photo_line += f" / {PHOTO_GOAL} | Remaining: {photo_remaining}"

    message = (
        f"📊 *HEA-IC Update — {now}*\n\n"
        f"✅ *Detail Completed:* {detail_done}\n"
        f"🔍 *QC Pending:* {qc_pending}\n"
        f"📸 *Photo Pending:* {photo_pending}\n"
        f"{photo_line}"
    )

    requests.post(SLACK_WEBHOOK, json={"text": message}, timeout=10).raise_for_status()
    print(f"Sent at {now}: Detail={detail_done}, QC={qc_pending}, "
          f"PhotoPending={photo_pending}, PhotoDone={photo_done}/{PHOTO_GOAL}")


if __name__ == "__main__":
    main()
