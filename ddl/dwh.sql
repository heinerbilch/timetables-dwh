-- ============================================================
-- ETL-Prozedur: OLTP (via FDW) -> Staging -> Star Schema
-- Ausführen auf der DWH-Instanz als etl_user
-- ============================================================

CREATE SCHEMA IF NOT EXISTS dwh;

-- ------------------------------------------------------------
-- Vorbefüllte Dimensionen (einmalig, gehört nicht zum Lauf)
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.dim_datum (
    datum_id       DATE PRIMARY KEY,
    jahr           INT  NOT NULL,
    monat          INT  NOT NULL,
    kalenderwoche  INT  NOT NULL,
    wochentag      INT  NOT NULL,          -- 1=Mo ... 7=So
    ist_wochenende BOOLEAN NOT NULL,
    ist_feiertag   BOOLEAN NOT NULL DEFAULT FALSE,
    ferien_flag    BOOLEAN NOT NULL DEFAULT FALSE
);

CREATE TABLE IF NOT EXISTS public.dim_uhrzeit (
    uhrzeit_id   SMALLINT PRIMARY KEY,     -- 0..23
    stunde       SMALLINT NOT NULL,
    tageszeit    VARCHAR(20) NOT NULL,      -- 'nacht','morgens','mittag','abend'
    ist_randzeit BOOLEAN NOT NULL
);

-- dim_uhrzeit füllen
INSERT INTO public.dim_uhrzeit (uhrzeit_id, stunde, tageszeit, ist_randzeit)
SELECT h, h,
       CASE WHEN h BETWEEN 5  AND 9  THEN 'morgens'
            WHEN h BETWEEN 10 AND 15 THEN 'mittag'
            WHEN h BETWEEN 16 AND 20 THEN 'abend'
            ELSE 'nacht' END,
       (h < 6 OR h >= 21)
FROM generate_series(0, 23) AS h
ON CONFLICT (uhrzeit_id) DO NOTHING;

-- dim_datum füllen (z.B. 2026, Feiertage/Ferien manuell nachtragen)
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

-- ------------------------------------------------------------
-- Dimensions- und Fact-Tabellen (falls noch nicht vorhanden)
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.dim_zug (
    zug_id      SERIAL PRIMARY KEY,
    zug_nummer  BIGINT NOT NULL UNIQUE,
    zug_typ     VARCHAR(20) NOT NULL,
    gueltig_ab  DATE NOT NULL
);

CREATE TABLE IF NOT EXISTS public.dim_bahnhof (
    bahnhof_id  SERIAL PRIMARY KEY,
    eva_nummer  BIGINT NOT NULL UNIQUE,
    name        VARCHAR(100) NOT NULL,
    typ         VARCHAR(10),               -- HBF / SBAHN, nullable
    rang        INT,                       -- 1..10, nullable
    gueltig_ab  DATE NOT NULL
);

CREATE TABLE IF NOT EXISTS public.fact_fahrt (
    datum_id              DATE NOT NULL REFERENCES public.dim_datum,
    uhrzeit_id_plan       SMALLINT NOT NULL REFERENCES public.dim_uhrzeit,
    uhrzeit_id_ist        SMALLINT NOT NULL REFERENCES public.dim_uhrzeit,
    bahnhof_id            INT NOT NULL REFERENCES public.dim_bahnhof,
    zug_id                INT NOT NULL REFERENCES public.dim_zug,
    verspaetung_abfahrt_min INT,
    verspaetung_ankunft_min INT,
    ist_ausgefallen       BOOLEAN NOT NULL DEFAULT FALSE,
    PRIMARY KEY (datum_id, uhrzeit_id_plan, bahnhof_id, zug_id)
);
