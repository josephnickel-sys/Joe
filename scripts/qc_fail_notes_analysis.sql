-- QC Fail Notes Analysis
-- Shows, for each Work Area (Build, Parts, QC, Detail, etc.):
--   - Total QC fail vehicles
--   - How many have notes (any text comment on a CarCheck failure)
--   - % with notes
--   - Who is adding notes (ranked by note count)
--
-- Tables used:
--   AZURE_SQL_ADS.CARBURETOR.VEHICLE_CURRENT_STATES  -- current vehicle state / work area
--   AZURE_SQL_ADS.CAR_CHECK3.INSPECTION              -- CarCheck inspections (linked by STOCK_NUMBER)
--   AZURE_SQL_ADS.CAR_CHECK3.INSPECTION_DETAIL       -- individual failure items with optional NOTES text
--   AZURE_SQL_ADS.CAR_CHECK3.INSPECTION_TYPE         -- inspection type labels (QC, Detail, Build, etc.)
--   AZURE_SQL_ADS.CAR_CHECK3.DEFECT_CATEGORY         -- category names (Interior Cosmetics, Exterior, etc.)
--
-- To filter to a specific location, change the CARVANA_LOCATION_CODE value below.
-- Set to NULL to see all locations.


-- ============================================================
-- PART 1: % of QC Fail vehicles that have notes, by work area
-- ============================================================

WITH

-- Current QC fail vehicles (adjust location as needed)
qc_fail_vehicles AS (
    SELECT
        v.STOCK_NUMBER,
        v.CARVANA_LOCATION_CODE,
        v.WORK_AREA,
        v.STATUS,
        v.STATUS_CODE
    FROM AZURE_SQL_ADS.CARBURETOR.VEHICLE_CURRENT_STATES v
    WHERE
        -- QC Fail report criteria: vehicle has open QC failures
        -- The Carburetor QCFail report shows vehicles whose current STATUS_CODE = 'F' (Fail)
        -- and have been through QC (HAS_BEEN_TO_QC = TRUE)
        v.STATUS_CODE = 'F'
        AND v.HAS_BEEN_TO_QC = TRUE
        AND v.CARVANA_LOCATION_CODE = 'HEA-IC'   -- change or remove to broaden scope
),

-- Most recent QC-type inspection per vehicle
recent_qc_inspection AS (
    SELECT
        i.INSPECTION_ID,
        i.STOCK_NUMBER,
        i.INSPECTION_TYPE_ID,
        i.CREATED_BY,
        i.CREATED_DATETIME_UTC,
        it.LABEL AS INSPECTION_TYPE_LABEL,
        ROW_NUMBER() OVER (
            PARTITION BY i.STOCK_NUMBER
            ORDER BY i.CREATED_DATETIME_UTC DESC
        ) AS rn
    FROM AZURE_SQL_ADS.CAR_CHECK3.INSPECTION i
    JOIN AZURE_SQL_ADS.CAR_CHECK3.INSPECTION_TYPE it
        ON i.INSPECTION_TYPE_ID = it.INSPECTION_TYPE_ID
    WHERE
        UPPER(it.LABEL) LIKE '%QC%'
        AND (i.IS_DELETED IS NULL OR i.IS_DELETED = FALSE)
),

-- Failure items with notes for those inspections
failure_details AS (
    SELECT
        id.INSPECTION_ID,
        id.INSPECTION_DETAILS_ID,
        id.NOTES,
        id.CREATED_BY,
        dc.LABEL AS DEFECT_CATEGORY
    FROM AZURE_SQL_ADS.CAR_CHECK3.INSPECTION_DETAIL id
    LEFT JOIN AZURE_SQL_ADS.CAR_CHECK3.DEFECT_CATEGORY dc
        ON id.DEFECT_CATEGORY_ID = dc.DEFECT_CATEGORY_ID
    WHERE (id.IS_DELETED IS NULL OR id.IS_DELETED = FALSE)
),

-- Join QC fail vehicles to their most recent QC inspection and failure details
vehicle_notes AS (
    SELECT
        v.STOCK_NUMBER,
        v.WORK_AREA,
        v.CARVANA_LOCATION_CODE,
        i.INSPECTION_ID,
        i.INSPECTION_TYPE_LABEL,
        fd.NOTES,
        fd.CREATED_BY        AS note_added_by,
        fd.DEFECT_CATEGORY
    FROM qc_fail_vehicles v
    LEFT JOIN recent_qc_inspection i
        ON v.STOCK_NUMBER = i.STOCK_NUMBER
        AND i.rn = 1
    LEFT JOIN failure_details fd
        ON i.INSPECTION_ID = fd.INSPECTION_ID
)

-- ---- SUMMARY: % with notes by work area ----
SELECT
    WORK_AREA,
    COUNT(DISTINCT STOCK_NUMBER)                                        AS total_vehicles,
    COUNT(DISTINCT CASE WHEN NOTES IS NOT NULL AND NOTES != ''
                        THEN STOCK_NUMBER END)                         AS vehicles_with_notes,
    ROUND(
        100.0 * COUNT(DISTINCT CASE WHEN NOTES IS NOT NULL AND NOTES != ''
                                    THEN STOCK_NUMBER END)
        / NULLIF(COUNT(DISTINCT STOCK_NUMBER), 0), 1
    )                                                                   AS pct_with_notes
FROM vehicle_notes
GROUP BY WORK_AREA
ORDER BY total_vehicles DESC;


-- ============================================================
-- PART 2: Who is adding notes, by work area
-- (shows each person's note count within each area)
-- ============================================================

WITH

qc_fail_vehicles AS (
    SELECT
        v.STOCK_NUMBER,
        v.CARVANA_LOCATION_CODE,
        v.WORK_AREA,
        v.STATUS_CODE
    FROM AZURE_SQL_ADS.CARBURETOR.VEHICLE_CURRENT_STATES v
    WHERE
        v.STATUS_CODE = 'F'
        AND v.HAS_BEEN_TO_QC = TRUE
        AND v.CARVANA_LOCATION_CODE = 'HEA-IC'
),

recent_qc_inspection AS (
    SELECT
        i.INSPECTION_ID,
        i.STOCK_NUMBER,
        ROW_NUMBER() OVER (
            PARTITION BY i.STOCK_NUMBER
            ORDER BY i.CREATED_DATETIME_UTC DESC
        ) AS rn
    FROM AZURE_SQL_ADS.CAR_CHECK3.INSPECTION i
    JOIN AZURE_SQL_ADS.CAR_CHECK3.INSPECTION_TYPE it
        ON i.INSPECTION_TYPE_ID = it.INSPECTION_TYPE_ID
    WHERE
        UPPER(it.LABEL) LIKE '%QC%'
        AND (i.IS_DELETED IS NULL OR i.IS_DELETED = FALSE)
),

failure_details_with_notes AS (
    SELECT
        id.INSPECTION_ID,
        id.NOTES,
        id.CREATED_BY
    FROM AZURE_SQL_ADS.CAR_CHECK3.INSPECTION_DETAIL id
    WHERE
        (id.IS_DELETED IS NULL OR id.IS_DELETED = FALSE)
        AND id.NOTES IS NOT NULL
        AND id.NOTES != ''
)

SELECT
    v.WORK_AREA,
    fd.CREATED_BY                       AS note_added_by,
    COUNT(*)                            AS note_count,
    COUNT(DISTINCT v.STOCK_NUMBER)      AS vehicles_with_their_notes,
    ROUND(
        100.0 * COUNT(DISTINCT v.STOCK_NUMBER)
        / NULLIF(SUM(COUNT(DISTINCT v.STOCK_NUMBER)) OVER (PARTITION BY v.WORK_AREA), 0), 1
    )                                   AS pct_of_area_vehicles
FROM qc_fail_vehicles v
JOIN recent_qc_inspection i
    ON v.STOCK_NUMBER = i.STOCK_NUMBER
    AND i.rn = 1
JOIN failure_details_with_notes fd
    ON i.INSPECTION_ID = fd.INSPECTION_ID
GROUP BY v.WORK_AREA, fd.CREATED_BY
ORDER BY v.WORK_AREA, note_count DESC;


-- ============================================================
-- PART 3: Detail breakdown — every vehicle, notes or not
-- ============================================================

WITH

qc_fail_vehicles AS (
    SELECT
        v.STOCK_NUMBER,
        v.VEHICLE_DESCRIPTION,
        v.CARVANA_LOCATION_CODE,
        v.WORK_AREA,
        v.STATUS,
        v.STATUS_CODE,
        v.STATUS_START_DATE_UTC
    FROM AZURE_SQL_ADS.CARBURETOR.VEHICLE_CURRENT_STATES v
    WHERE
        v.STATUS_CODE = 'F'
        AND v.HAS_BEEN_TO_QC = TRUE
        AND v.CARVANA_LOCATION_CODE = 'HEA-IC'
),

recent_qc_inspection AS (
    SELECT
        i.INSPECTION_ID,
        i.STOCK_NUMBER,
        i.CREATED_BY       AS inspector,
        i.CREATED_DATETIME_UTC,
        ROW_NUMBER() OVER (
            PARTITION BY i.STOCK_NUMBER
            ORDER BY i.CREATED_DATETIME_UTC DESC
        ) AS rn
    FROM AZURE_SQL_ADS.CAR_CHECK3.INSPECTION i
    JOIN AZURE_SQL_ADS.CAR_CHECK3.INSPECTION_TYPE it
        ON i.INSPECTION_TYPE_ID = it.INSPECTION_TYPE_ID
    WHERE
        UPPER(it.LABEL) LIKE '%QC%'
        AND (i.IS_DELETED IS NULL OR i.IS_DELETED = FALSE)
),

per_vehicle_note_summary AS (
    SELECT
        i.STOCK_NUMBER,
        COUNT(id.INSPECTION_DETAILS_ID)                             AS total_failures,
        COUNT(CASE WHEN id.NOTES IS NOT NULL AND id.NOTES != ''
                   THEN 1 END)                                      AS failures_with_notes,
        LISTAGG(DISTINCT id.CREATED_BY, ', ')
            WITHIN GROUP (ORDER BY id.CREATED_BY)                  AS note_contributors
    FROM recent_qc_inspection i
    JOIN AZURE_SQL_ADS.CAR_CHECK3.INSPECTION_DETAIL id
        ON i.INSPECTION_ID = id.INSPECTION_ID
        AND (id.IS_DELETED IS NULL OR id.IS_DELETED = FALSE)
    WHERE i.rn = 1
    GROUP BY i.STOCK_NUMBER
)

SELECT
    v.STOCK_NUMBER,
    v.VEHICLE_DESCRIPTION,
    v.WORK_AREA,
    v.STATUS,
    CAST(v.STATUS_START_DATE_UTC AS DATE)       AS fail_date,
    COALESCE(ns.total_failures, 0)              AS total_failures,
    COALESCE(ns.failures_with_notes, 0)         AS failures_with_notes,
    ns.note_contributors,
    CASE WHEN ns.failures_with_notes > 0 THEN 'Yes' ELSE 'No' END AS has_notes
FROM qc_fail_vehicles v
LEFT JOIN per_vehicle_note_summary ns
    ON v.STOCK_NUMBER = ns.STOCK_NUMBER
ORDER BY v.WORK_AREA, has_notes DESC, v.STOCK_NUMBER;
