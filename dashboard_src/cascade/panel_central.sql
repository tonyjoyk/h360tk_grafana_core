-- Screening and treatment cascades, central node (H360-321 with the H360-517 importer).
-- Same output columns as panel.sql and panel_placeholder.sql, so cascade.js needs no change.
-- Month: the latest completed month, like the other Hypertension headlines.
-- Sources:
--   heart360tk_reporting.indicator_metrics (import version 3 zips):
--     population.eligible_18plus, population.htn_prevalence_pct   (eligible_population_and_prevelance, as Gyan named it)
--     screening.screened, screening.raised_bp, screening.starter_medicine   (screening_indicators)
--   EHR reporting tables (leaf nodes): new I10 registrations this year (diagnosed), registered,
--   under care, BP controlled.
-- Shown only on the central node: the row is hidden elsewhere, and this query returns no row.
WITH sel AS (SELECT NULLIF(NULLIF(TRIM(BOTH FROM '${org_unit}'), ''), '0')::int AS id),
scope AS (SELECT id FROM get_descendant_ids((SELECT id FROM sel))),
m AS (SELECT (to_timestamp(${reference_month}/1000.0) - interval '1 month')::date AS mon),
im AS (
  SELECT i.indicator_key, i.ref_month, i.org_unit_id, i.value
  FROM heart360tk_reporting.indicator_metrics i, m
  WHERE i.org_unit_id IN (SELECT id FROM scope) AND i.ref_month <= m.mon
    AND (i.indicator_key LIKE 'population.%' OR i.indicator_key LIKE 'screening.%')),
-- Population is a yearly figure sent for every month; use the latest month sent up to this one.
pop_month AS (SELECT MAX(ref_month) AS mon FROM im WHERE indicator_key = 'population.eligible_18plus'),
pop AS (
  SELECT e.org_unit_id, e.value AS adults, p.value AS prevalence_pct
  FROM im e
  LEFT JOIN im p ON p.indicator_key = 'population.htn_prevalence_pct'
    AND p.org_unit_id = e.org_unit_id AND p.ref_month = e.ref_month
  WHERE e.indicator_key = 'population.eligible_18plus' AND e.ref_month = (SELECT mon FROM pop_month)),
-- Counts add up; prevalence never does: it is weighted by the adults it applies to.
pop_sum AS (
  SELECT SUM(adults) AS adults,
         SUM(adults * prevalence_pct) / NULLIF(SUM(adults) FILTER (WHERE prevalence_pct IS NOT NULL), 0) AS prevalence_pct,
         SUM(adults * prevalence_pct / 100) AS estimated
  FROM pop),
-- shortcut: screening values are read as year-to-date totals (the sample data grows month on
-- month), so the latest month this year is the year's figure. If the source sends monthly counts
-- instead, change MAX(ref_month) to a SUM over the year's months.
scr_month AS (
  SELECT MAX(ref_month) AS mon FROM im, m
  WHERE indicator_key LIKE 'screening.%' AND ref_month >= date_trunc('year', m.mon)),
scr AS (
  SELECT COUNT(*) AS screening_rows,
         SUM(value) FILTER (WHERE indicator_key = 'screening.screened') AS screened,
         SUM(value) FILTER (WHERE indicator_key = 'screening.raised_bp') AS raised,
         -- NULL (no rows or all zero) hides the starter medicine bar.
         NULLIF(SUM(value) FILTER (WHERE indicator_key = 'screening.starter_medicine'), 0) AS linked
  FROM im WHERE indicator_key LIKE 'screening.%' AND ref_month = (SELECT mon FROM scr_month)),
trt AS (
  SELECT
    -- Diagnosed this year: new hypertension (I10) registrations from January to this month.
    (SELECT SUM(r.nb_new_patients) FROM heart360tk_reporting.heart360_patients_registered r, m
      WHERE r.ref_month BETWEEN date_trunc('year', m.mon) AND m.mon
        AND r.org_unit_id IN (SELECT id FROM scope)) AS diagnosed,
    (SELECT SUM(r.cumulative_number_of_patients) FROM heart360tk_reporting.heart360_patients_registered r, m
      WHERE r.ref_month = m.mon AND r.org_unit_id IN (SELECT id FROM scope)) AS registered,
    (SELECT SUM(c.nb_patients_under_care) FROM heart360tk_reporting.heart360_patients_category c, m
      WHERE c.ref_month = m.mon AND c.org_unit_id IN (SELECT id FROM scope)) AS under_care,
    (SELECT SUM(c.nb_patients_controlled) FROM heart360tk_reporting.heart360_patients_category c, m
      WHERE c.ref_month = m.mon AND c.org_unit_id IN (SELECT id FROM scope)) AS controlled)
SELECT to_char(m.mon, 'YYYY-MM-DD') AS reporting_month,
  (SELECT name FROM org_units WHERE id = (SELECT id FROM sel)) AS place,
  ROUND(pop_sum.adults) AS adults, ROUND(pop_sum.prevalence_pct, 2) AS prevalence_pct,
  ROUND(pop_sum.estimated) AS estimated,
  scr.screening_rows, scr.screened, scr.raised, scr.linked, trt.diagnosed,
  trt.registered, trt.under_care, trt.controlled
FROM m CROSS JOIN pop_sum CROSS JOIN scr CROSS JOIN trt
WHERE '${isAllowed}' = '1' AND '${isCentralNode}' = '1'
