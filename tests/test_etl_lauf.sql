-- ============================================================
-- pgTAP-Test für die ETL-Prozedur public.etl_lauf
--
-- Voraussetzung: tests/setup.sql wurde in dwh_test ausgeführt.
--
-- Aufruf:
--   psql -h localhost -U heiner -d dwh_test -f tests/test_etl_lauf.sql
--
-- Der Test läuft in einer Transaktion und wird am Ende zurückgerollt,
-- die Test-Datenbank bleibt also unverändert.
-- ============================================================

BEGIN;

SELECT plan(11);

-- ------------------------------------------------------------
-- Fixtures: Mock-OLTP-Daten (statt FDW-Remote)
-- ------------------------------------------------------------
INSERT INTO oltp_fdw.zug (zug_nummer, zug_typ) VALUES
    ('ICE100', 'ICE'),
    ('RE7',    'RE');

INSERT INTO oltp_fdw.bahnhof (eva_nummer, name, typ, rang) VALUES
    ('8000001', 'Berlin Hbf',  'HBF', 1),
    ('8011160', 'München Hbf', 'HBF', 2);

-- Fenster: 2026-06-15 00:00 bis 2026-06-16 00:00
INSERT INTO oltp_fdw.fahrten
    (fahrt_id, zug_nummer, eva_nummer, start_bahnhof, ziel_bahnhof,
     abfahrtszeit_plan, ankunftszeit_plan, abfahrtszeit_ist, ankunftszeit_ist, "timestamp")
VALUES
    -- Fahrt 1: 5 Min verspätet, im Fenster
    (1, 'ICE100', '8000001', 'Berlin Hbf', 'München Hbf',
     '2026-06-15 08:00:00', '2026-06-15 12:00:00',
     '2026-06-15 08:05:00', '2026-06-15 12:03:00',
     '2026-06-15 08:00:00'),
    -- Fahrt 2: pünktlich, im Fenster
    (2, 'RE7', '8011160', 'München Hbf', 'Berlin Hbf',
     '2026-06-15 10:00:00', '2026-06-15 14:00:00',
     '2026-06-15 10:00:00', NULL,
     '2026-06-15 10:00:00'),
    -- Fahrt 3: außerhalb des Fensters -> darf nicht geladen werden
    (3, 'ICE100', '8000001', 'Berlin Hbf', 'München Hbf',
     '2026-06-16 08:00:00', '2026-06-16 12:00:00',
     '2026-06-16 08:01:00', '2026-06-16 12:02:00',
     '2026-06-16 08:00:00');

-- ------------------------------------------------------------
-- Test 1: Ungültiges Zeitfenster (Start >= Ende) muss werfen
-- ------------------------------------------------------------
SELECT throws_ok(
    'CALL public.etl_lauf(''2026-06-16 00:00:00'', ''2026-06-15 00:00:00'')',
    'P0001',
    'Ungültiges Zeitfenster: Start >= Ende',
    'ETL wirft bei Start >= Ende'
);

-- ------------------------------------------------------------
-- Test 2: Leeres Fenster (keine Daten) muss werfen
-- ------------------------------------------------------------
SELECT throws_ok(
    'CALL public.etl_lauf(''2026-07-01 00:00:00'', ''2026-07-02 00:00:00'')',
    'P0001',
    NULL,
    'ETL wirft bei 0 Zeilen im Fenster'
);

-- ------------------------------------------------------------
-- Test 3-7: Happy Path – ETL läuft durch und lädt korrekt
-- ------------------------------------------------------------
CALL public.etl_lauf('2026-06-15 00:00:00', '2026-06-16 00:00:00');

SELECT ok(
    (SELECT count(*) FROM stg_timetables.stg_fahrten) = 2,
    'Staging enthält 2 Zeilen (Fahrt außerhalb Fenster ignoriert)'
);

SELECT ok(
    (SELECT count(*) FROM public.dim_zug) = 2,
    'dim_zug enthält 2 Züge'
);

SELECT ok(
    (SELECT count(*) FROM public.dim_bahnhof) = 2,
    'dim_bahnhof enthält 2 Bahnhöfe'
);

SELECT ok(
    (SELECT count(*) FROM public.fact_fahrt) = 2,
    'fact_fahrt enthält 2 Zeilen'
);

SELECT is(
    (SELECT f.verspaetung_abfahrt_min
     FROM public.fact_fahrt f
     JOIN public.dim_zug z ON z.zug_id = f.zug_id
     WHERE z.zug_nummer = 'ICE100' AND f.uhrzeit_id_plan = 8),
    5,
    'Verspätung Abfahrt ICE100 um 8 Uhr beträgt 5 Minuten'
);

-- ------------------------------------------------------------
-- Test 8-9: Fact-Upsert – Ist-Zeiten ändern sich (FCHG-Update),
--   zweiter Lauf aktualisiert den Fact per ON CONFLICT DO UPDATE
-- ------------------------------------------------------------
UPDATE oltp_fdw.fahrten
SET abfahrtszeit_ist = '2026-06-15 08:12:00',
    ankunftszeit_ist  = '2026-06-15 12:10:00'
WHERE fahrt_id = 1;

CALL public.etl_lauf('2026-06-15 00:00:00', '2026-06-16 00:00:00');

SELECT ok(
    (SELECT count(*) FROM public.fact_fahrt) = 2,
    'Nach Ist-Update weiterhin 2 Fact-Zeilen (idempotent, keine Duplikate)'
);

SELECT is(
    (SELECT f.verspaetung_abfahrt_min
     FROM public.fact_fahrt f
     JOIN public.dim_zug z ON z.zug_id = f.zug_id
     WHERE z.zug_nummer = 'ICE100' AND f.uhrzeit_id_plan = 8),
    12,
    'Verspätung Abfahrt nach Ist-Update auf 12 Minuten aktualisiert (Upsert)'
);

-- ------------------------------------------------------------
-- Test 10-11: DQ-Check 1 – zu viele fehlende Ist-Zeiten (>20%)
-- ------------------------------------------------------------
TRUNCATE oltp_fdw.fahrten, stg_timetables.stg_fahrten,
         public.fact_fahrt, public.dim_zug, public.dim_bahnhof;

INSERT INTO oltp_fdw.fahrten
    (fahrt_id, zug_nummer, eva_nummer, start_bahnhof, ziel_bahnhof,
     abfahrtszeit_plan, ankunftszeit_plan, abfahrtszeit_ist, ankunftszeit_ist, "timestamp")
VALUES
    (10, 'ICE100', '8000001', 'Berlin Hbf', 'München Hbf',
     '2026-06-15 08:00:00', '2026-06-15 12:00:00', NULL, NULL, '2026-06-15 08:00:00'),
    (11, 'ICE100', '8000001', 'Berlin Hbf', 'München Hbf',
     '2026-06-15 09:00:00', '2026-06-15 13:00:00', NULL, NULL, '2026-06-15 09:00:00'),
    (12, 'ICE100', '8000001', 'Berlin Hbf', 'München Hbf',
     '2026-06-15 10:00:00', '2026-06-15 14:00:00',
     '2026-06-15 10:02:00', '2026-06-15 14:01:00', '2026-06-15 10:00:00');

-- 2 von 3 Zeilen haben keine Ist-Zeiten = 66% > 20% -> DQ-Check 1 feuert
SELECT throws_ok(
    'CALL public.etl_lauf(''2026-06-15 00:00:00'', ''2026-06-16 00:00:00'')',
    'P0001',
    NULL,
    'DQ-Check 1 wirft bei >20% fehlenden Ist-Zeiten'
);

-- Nach dem Fehlschlag darf nichts im Fact gelandet sein
SELECT ok(
    (SELECT count(*) FROM public.fact_fahrt) = 0,
    'Nach DQ-Fehlschlag enthält fact_fahrt 0 Zeilen'
);

-- ------------------------------------------------------------
SELECT * FROM finish();

ROLLBACK;
