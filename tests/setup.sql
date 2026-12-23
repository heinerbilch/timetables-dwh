-- ============================================================
-- Test-Setup für timetables-dwh
-- Erzeugt in der Test-Datenbank (z.B. dwh_test):
--   - pgtap-Extension
--   - DWH-Schema (dim_*, fact_fahrt) aus ddl/dwh.sql
--   - Staging-Tabelle stg_timetables.stg_fahrten
--   - Mock-Tabelle oltp_fdw.* (statt FDW-Foreign-Tables)
--   - ETL-Prozedur public.etl_lauf aus procs/etl_lauf.sql
--
-- Aufruf:
--   psql -h localhost -U heiner -d dwh_test -f tests/setup.sql
-- ============================================================

CREATE EXTENSION IF NOT EXISTS pgtap;

-- ------------------------------------------------------------
-- Schemas
-- ------------------------------------------------------------
CREATE SCHEMA IF NOT EXISTS stg_timetables;
CREATE SCHEMA IF NOT EXISTS oltp_fdw;

-- ------------------------------------------------------------
-- Mock-Tabellen statt FDW (im Test lokal, ohne Remote-Server)
-- Spalten entsprechen den Foreign Tables aus ddl/dwh_tt.sql
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS oltp_fdw.zug (
    zug_nummer  VARCHAR(255) PRIMARY KEY,
    zug_typ     VARCHAR(255)
);

CREATE TABLE IF NOT EXISTS oltp_fdw.bahnhof (
    eva_nummer  VARCHAR(16) PRIMARY KEY,
    name        VARCHAR(255) NOT NULL,
    typ         VARCHAR(16),
    rang        INT
);

CREATE TABLE IF NOT EXISTS oltp_fdw.fahrten (
    fahrt_id            BIGINT PRIMARY KEY,
    abfahrtszeit_ist    TIMESTAMP,
    abfahrtszeit_plan   TIMESTAMP,
    ankunftszeit_ist    TIMESTAMP,
    ankunftszeit_plan   TIMESTAMP,
    start_bahnhof       VARCHAR(255),
    "timestamp"         TIMESTAMP,
    ziel_bahnhof        VARCHAR(255),
    zug_nummer          VARCHAR(255) NOT NULL,
    eva_nummer          VARCHAR(16)
);

-- ------------------------------------------------------------
-- DWH-Schema (aus ddl/dwh.sql)
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.dim_datum (
    datum_id       DATE PRIMARY KEY,
    jahr           INT  NOT NULL,
    monat          INT  NOT NULL,
    kalenderwoche  INT  NOT NULL,
    wochentag      INT  NOT NULL,
    ist_wochenende BOOLEAN NOT NULL,
    ist_feiertag   BOOLEAN NOT NULL DEFAULT FALSE,
    ferien_flag    BOOLEAN NOT NULL DEFAULT FALSE
);

CREATE TABLE IF NOT EXISTS public.dim_uhrzeit (
    uhrzeit_id   SMALLINT PRIMARY KEY,
    stunde       SMALLINT NOT NULL,
    tageszeit    VARCHAR(20) NOT NULL,
    ist_randzeit BOOLEAN NOT NULL
);

INSERT INTO public.dim_uhrzeit (uhrzeit_id, stunde, tageszeit, ist_randzeit)
SELECT h, h,
       CASE WHEN h BETWEEN 5  AND 9  THEN 'morgens'
            WHEN h BETWEEN 10 AND 15 THEN 'mittag'
            WHEN h BETWEEN 16 AND 20 THEN 'abend'
            ELSE 'nacht' END,
       (h < 6 OR h >= 21)
FROM generate_series(0, 23) AS h
ON CONFLICT (uhrzeit_id) DO NOTHING;

INSERT INTO public.dim_datum (datum_id, jahr, monat, kalenderwoche,
                              wochentag, ist_wochenende)
SELECT d::date,
       EXTRACT(YEAR  FROM d)::int,
       EXTRACT(MONTH FROM d)::int,
       EXTRACT(WEEK  FROM d)::int,
       EXTRACT(ISODOW FROM d)::int,
       EXTRACT(ISODOW FROM d) IN (6, 7)
FROM generate_series('2026-01-01'::date, '2026-12-31'::date, '1 day') AS d
ON CONFLICT (datum_id) DO NOTHING;

CREATE TABLE IF NOT EXISTS public.dim_zug (
    zug_id      SERIAL PRIMARY KEY,
    zug_nummer  VARCHAR(20) NOT NULL UNIQUE,
    zug_typ     VARCHAR(20),
    gueltig_ab  DATE NOT NULL
);

CREATE TABLE IF NOT EXISTS public.dim_bahnhof (
    bahnhof_id  SERIAL PRIMARY KEY,
    eva_nummer  VARCHAR(20) NOT NULL UNIQUE,
    name        VARCHAR(100) NOT NULL,
    typ         VARCHAR(10),
    rang        INT,
    gueltig_ab  DATE NOT NULL
);

CREATE TABLE IF NOT EXISTS public.fact_fahrt (
    datum_id                DATE NOT NULL REFERENCES public.dim_datum,
    uhrzeit_id_plan         SMALLINT NOT NULL REFERENCES public.dim_uhrzeit,
    uhrzeit_id_ist          SMALLINT NOT NULL REFERENCES public.dim_uhrzeit,
    bahnhof_id              INT NOT NULL REFERENCES public.dim_bahnhof,
    zug_id                  INT NOT NULL REFERENCES public.dim_zug,
    verspaetung_abfahrt_min INT,
    verspaetung_ankunft_min INT,
    ist_ausgefallen         BOOLEAN NOT NULL DEFAULT FALSE,
    PRIMARY KEY (datum_id, uhrzeit_id_plan, bahnhof_id, zug_id)
);

-- ------------------------------------------------------------
-- Staging-Tabelle (aus ddl/dwh_tt.sql)
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS stg_timetables.stg_fahrten (
    fahrtid             BIGINT,
    zug_nummer          VARCHAR(20),
    eva_nummer          VARCHAR(20),
    startbahnhof        VARCHAR(100),
    zielbahnhof         VARCHAR(100),
    abfahrtszeitplan    TIMESTAMP,
    ankunftszeitplan    TIMESTAMP,
    abfahrtszeitist     TIMESTAMP,
    ankunftszeitist     TIMESTAMP,
    loaded_at           TIMESTAMP NOT NULL DEFAULT now(),
    interval_start      TIMESTAMP NOT NULL,
    interval_end        TIMESTAMP NOT NULL
);

-- ------------------------------------------------------------
-- ETL-Prozedur (aus procs/etl_lauf.sql)
-- ------------------------------------------------------------
CREATE OR REPLACE PROCEDURE public.etl_lauf(
    p_start TIMESTAMP,
    p_ende  TIMESTAMP
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_staging_zeilen   BIGINT;
    v_null_ist_zeilen  BIGINT;
    v_frueh_zeilen     BIGINT;
    v_ohne_dim_zeilen  BIGINT;
    v_fact_neu         BIGINT;
    v_beides_null      BIGINT;
    v_stg_gesamt       BIGINT;
    v_fact_ist         BIGINT;
BEGIN
    -- 0. Parameter-Prüfung
    IF p_start >= p_ende THEN
        RAISE EXCEPTION 'Ungültiges Zeitfenster: Start >= Ende';
    END IF;

    -- 1. Staging: Fenster leeren, dann laden (idempotent)
    DELETE FROM stg_timetables.stg_fahrten
    WHERE interval_start >= p_start AND interval_end <= p_ende;

    INSERT INTO stg_timetables.stg_fahrten (
        fahrtId, zug_nummer, eva_nummer,
        startBahnhof, zielBahnhof,
        abfahrtszeitPlan, ankunftszeitPlan,
        abfahrtszeitIst, ankunftszeitIst,
        interval_start, interval_end
    )
    SELECT f."fahrt_id",
        f.zug_nummer,
        f.eva_nummer,
        f."start_bahnhof",
        f."ziel_bahnhof",
        f."abfahrtszeit_plan",
        f."ankunftszeit_plan",
        f."abfahrtszeit_ist",
        f."ankunftszeit_ist",
        p_start, p_ende
    FROM oltp_fdw.fahrten f
    WHERE f."timestamp" >= p_start
    AND f."timestamp" <  p_ende;

    GET DIAGNOSTICS v_staging_zeilen = ROW_COUNT;

    IF v_staging_zeilen = 0 THEN
        RAISE EXCEPTION 'Staging: 0 Zeilen im Fenster % bis %', p_start, p_ende;
    END IF;

    -- 2. Datenqualitäts-Checks
    SELECT count(*) INTO v_null_ist_zeilen
    FROM stg_timetables.stg_fahrten
    WHERE abfahrtszeitIst IS NULL AND ankunftszeitIst IS NULL;

    IF v_null_ist_zeilen > v_staging_zeilen * 0.2 THEN
        RAISE EXCEPTION 'DQ-Check 1: % %% fehlende Ist-Zeiten (% von %)',
            round(100.0 * v_null_ist_zeilen / v_staging_zeilen, 1),
            v_null_ist_zeilen, v_staging_zeilen;
    END IF;

    SELECT count(*) INTO v_frueh_zeilen
    FROM stg_timetables.stg_fahrten
    WHERE abfahrtszeitIst - abfahrtszeitPlan < interval '-10 minutes';

    IF v_frueh_zeilen > v_staging_zeilen * 0.05 THEN
        RAISE EXCEPTION 'DQ-Check 2: % %% Zeilen >10 Min zu früh (% von %)',
            round(100.0 * v_frueh_zeilen / v_staging_zeilen, 1),
            v_frueh_zeilen, v_staging_zeilen;
    END IF;

    -- 3. Dimensionen laden (SCD Typ 1, Upsert per Natural Key)
    INSERT INTO public.dim_zug (zug_nummer, zug_typ, gueltig_ab)
    SELECT DISTINCT s.zug_nummer, z.zug_typ, CURRENT_DATE
    FROM stg_timetables.stg_fahrten s
    JOIN oltp_fdw.zug z ON z."zug_nummer" = s.zug_nummer
    ON CONFLICT (zug_nummer) DO UPDATE
    SET zug_typ    = EXCLUDED.zug_typ,
        gueltig_ab = EXCLUDED.gueltig_ab;

    INSERT INTO public.dim_bahnhof (eva_nummer, name, typ, rang, gueltig_ab)
    SELECT b."eva_nummer", b.name, b.typ, b.rang, CURRENT_DATE
    FROM (SELECT DISTINCT eva_nummer FROM stg_timetables.stg_fahrten) s
    JOIN oltp_fdw.bahnhof b ON b."eva_nummer" = s.eva_nummer
    ON CONFLICT (eva_nummer) DO UPDATE
    SET name       = EXCLUDED.name,
        typ        = EXCLUDED.typ,
        rang       = EXCLUDED.rang,
        gueltig_ab = EXCLUDED.gueltig_ab;

    SELECT count(*) INTO v_stg_gesamt
    FROM stg_timetables.stg_fahrten;

    SELECT count(*) INTO v_beides_null
    FROM stg_timetables.stg_fahrten
    WHERE abfahrtszeitplan IS NULL AND ankunftszeitplan IS NULL;

    IF v_beides_null > 0 THEN
        RAISE NOTICE 'DQ-Hinweis: % Fahrten ohne Plan-Abfahrt und -Ankunft (%)',
            v_beides_null, round(v_beides_null * 100.0 / v_stg_gesamt, 2) || '%';
    END IF;

    -- Datums-Abdeckung prüfen
    SELECT count(*) INTO v_ohne_dim_zeilen
    FROM (SELECT DISTINCT COALESCE(s.abfahrtszeitplan, s.ankunftszeitplan)::date AS tag
        FROM stg_timetables.stg_fahrten s) t
    LEFT JOIN public.dim_datum d ON d.datum_id = t.tag
    WHERE t.tag IS NOT NULL
    AND d.datum_id IS NULL;

    IF v_ohne_dim_zeilen > 0 THEN
        RAISE EXCEPTION 'DQ-Check 3: % Datumswerte ohne dim_datum-Key', v_ohne_dim_zeilen;
    END IF;

    -- 4. Fact laden
    INSERT INTO public.fact_fahrt (
        datum_id, uhrzeit_id_plan, uhrzeit_id_ist,
        bahnhof_id, zug_id,
        verspaetung_abfahrt_min, verspaetung_ankunft_min,
        ist_ausgefallen
    )
    SELECT d.datum_id,
        EXTRACT(hour FROM s.abfahrtszeitPlan)::smallint,
        COALESCE(EXTRACT(hour FROM s.abfahrtszeitIst),
            EXTRACT(hour FROM s.abfahrtszeitPlan))::smallint,
        b.bahnhof_id,
        z.zug_id,
        CASE WHEN s.abfahrtszeitIst IS NOT NULL
            THEN (EXTRACT(epoch FROM (s.abfahrtszeitIst - s.abfahrtszeitPlan)) / 60)::int
        END,
        CASE WHEN s.ankunftszeitIst IS NOT NULL
            THEN (EXTRACT(epoch FROM (s.ankunftszeitIst - s.ankunftszeitPlan)) / 60)::int
        END,
        (s.abfahrtszeitIst IS NULL AND s.ankunftszeitIst IS NULL)
    FROM stg_timetables.stg_fahrten s
    JOIN public.dim_bahnhof b ON b.eva_nummer = s.eva_nummer
    JOIN public.dim_zug      z ON z.zug_nummer = s.zug_nummer
    JOIN public.dim_datum    d ON d.datum_id = s.abfahrtszeitPlan::date
    ON CONFLICT (datum_id, uhrzeit_id_plan, bahnhof_id, zug_id) DO UPDATE
    SET uhrzeit_id_ist          = EXCLUDED.uhrzeit_id_ist,
        verspaetung_abfahrt_min = EXCLUDED.verspaetung_abfahrt_min,
        verspaetung_ankunft_min = EXCLUDED.verspaetung_ankunft_min,
        ist_ausgefallen         = EXCLUDED.ist_ausgefallen;

    GET DIAGNOSTICS v_fact_neu = ROW_COUNT;

    -- 5. Abschlussprüfung
    SELECT count(*) INTO v_fact_ist
    FROM public.fact_fahrt f
    WHERE f.datum_id >= (p_start)::date
    AND f.datum_id <  (p_ende)::date;

    SELECT count(*) INTO v_stg_gesamt FROM stg_timetables.stg_fahrten;
    RAISE NOTICE 'PoC-Bilanz: % Staging-Zeilen, % Fact-Bestand im Fenster',
        v_stg_gesamt, v_fact_ist;
    RAISE NOTICE 'ETL-Lauf % bis %: % Staging-Zeilen, % neue Fact-Zeilen, % Ausfälle',
        p_start, p_ende, v_staging_zeilen, v_fact_neu, v_null_ist_zeilen;
END;
$$;
