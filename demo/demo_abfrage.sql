-- ============================================================
-- Demo-Abfragen timetables-DWH: Puenktlichkeit im Sternschema
-- Ausfuehren auf der DWH-Instanz (z.B. als etl_user).
-- Datamart-Abfrage (Nr. 5) z.B. als role_dm_puenktlichkeit.
-- Puenktlichkeitsschwelle: Abfahrt <= 5 Min Verspaetung.
-- Ausgefallene Fahrten (ist_ausgefallen) werden separat ausgewiesen.
-- ============================================================

-- 1) Tagesuebersicht: Puenktlichkeitsquote pro Kalendertag
SELECT d.datum_id,
       d.wochentag,               -- 1 = Mo ... 7 = So
       d.ist_wochenende,
       d.ist_feiertag,
       count(*)                                        AS fahrten,
       count(*) FILTER (WHERE f.ist_ausgefallen)      AS ausgefallen,
       round(avg(f.verspaetung_abfahrt_min), 1)        AS avg_verspaetung_min,
       round(100.0 * count(*) FILTER (WHERE NOT f.ist_ausgefallen
                                       AND f.verspaetung_abfahrt_min <= 5)
             / nullif(count(*) FILTER (WHERE NOT f.ist_ausgefallen), 0), 1)
                                                       AS puenktlich_pct
FROM public.fact_fahrt f
JOIN public.dim_datum d ON d.datum_id = f.datum_id
GROUP BY d.datum_id, d.wochentag, d.ist_wochenende, d.ist_feiertag
ORDER BY d.datum_id DESC
LIMIT 30;

-- 2) Top-10-Bahnhoefe (dim_bahnhof.ist_top10) nach durchschnittlicher Verspaetung
SELECT b.name,
       b.typ,
       count(*)                                        AS fahrten,
       round(avg(f.verspaetung_abfahrt_min), 1)        AS avg_verspaetung_min,
       round(100.0 * count(*) FILTER (WHERE f.ist_ausgefallen) / count(*), 1)
                                                       AS ausfall_pct
FROM public.fact_fahrt f
JOIN public.dim_bahnhof b ON b.bahnhof_id = f.bahnhof_id
WHERE b.ist_top10
GROUP BY b.name, b.typ
HAVING count(*) >= 50
ORDER BY avg_verspaetung_min DESC
LIMIT 10;

-- 3) Durchschnittliche Verspaetung nach Zugtyp
SELECT z.zug_typ,
       count(*)                                AS fahrten,
       round(avg(f.verspaetung_abfahrt_min), 1) AS avg_verspaetung_min,
       round(avg(f.verspaetung_ankunft_min), 1) AS avg_verspaetung_ankunft_min,
       round(100.0 * count(*) FILTER (WHERE f.ist_ausgefallen) / count(*), 1)
                                               AS ausfall_pct
FROM public.fact_fahrt f
JOIN public.dim_zug z ON z.zug_id = f.zug_id
GROUP BY z.zug_typ
ORDER BY avg_verspaetung_min DESC;

-- 4) Verspaetung nach Tageszeit (Plan-Uhrzeit)
SELECT u.tageszeit,
       count(*)                                 AS fahrten,
       round(avg(f.verspaetung_abfahrt_min), 1) AS avg_verspaetung_min
FROM public.fact_fahrt f
JOIN public.dim_uhrzeit u ON u.uhrzeit_id = f.uhrzeit_id_plan
GROUP BY u.tageszeit
ORDER BY avg_verspaetung_min DESC;

-- 5) Vorschau ML-Features aus dem Datamart (Rolle role_dm_puenktlichkeit)
SELECT datum_id, wochentag, ist_wochenende, ist_feiertag, tageszeit,
       zug_typ, bahnhof_typ, label_verspaetung, ist_ausgefallen
FROM dm_puenktlichkeit.ml_features
ORDER BY datum_id DESC
LIMIT 20;
