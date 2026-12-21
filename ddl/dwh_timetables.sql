CREATE TABLE dim_datum (
    datum_id      DATE PRIMARY KEY,
    jahr          INT NOT NULL,
    monat         INT NOT NULL,
    kalenderwoche INT NOT NULL,
    wochentag     INT NOT NULL,      -- 1=Mo ... 7=So
    ist_wochenende BOOLEAN NOT NULL,
    ist_feiertag  BOOLEAN NOT NULL,
    ferien_flag   BOOLEAN NOT NULL   -- Schulferien, relevant für S-Bahn-Takt
);

CREATE TABLE dim_uhrzeit (
    uhrzeit_id    SMALLINT PRIMARY KEY,  -- 0..23 = Stunde
    stunde        SMALLINT NOT NULL,
    tageszeit     VARCHAR(20) NOT NULL,  -- 'morgens', 'mittag', 'av', 'nacht'
    ist_randzeit  BOOLEAN NOT NULL        -- außerhalb Kernzeit
);

CREATE TABLE dim_bahnhof (
    bahnhof_id    INT PRIMARY KEY,        -- surrogate key
    eva_nummer    BIGINT NOT NULL UNIQUE, -- natural key aus deiner Quelle
    name          VARCHAR(100) NOT NULL,
    typ           VARCHAR(10),            -- HBF / SBAHN, nullable
    rang          INT,                    -- 1..10, nullable
    ist_top10     BOOLEAN NOT NULL,
    gueltig_ab    DATE NOT NULL           -- nur zur Dokumentation des Ladestands
);

CREATE TABLE dim_zug (
    zug_id      INT PRIMARY KEY,          -- surrogate key
    zug_nummer  BIGINT NOT NULL UNIQUE,  -- natural key aus deiner Quelle
    zug_typ     VARCHAR(20) NOT NULL,
    gueltig_ab  DATE NOT NULL            -- Dokumentation des Ladestands
);

CREATE TABLE fact_fahrt (
    datum_id        DATE NOT NULL REFERENCES dim_datum,
    uhrzeit_id_plan SMALLINT NOT NULL REFERENCES dim_uhrzeit,
    uhrzeit_id_ist  SMALLINT NOT NULL REFERENCES dim_uhrzeit,
    bahnhof_id      INT NOT NULL REFERENCES dim_bahnhof,
    zug_id          INT NOT NULL REFERENCES dim_zug,
    verspaetung_abfahrt_min INT,
    verspaetung_ankunft_min INT,
    ist_ausgefallen BOOLEAN NOT NULL DEFAULT FALSE,
    PRIMARY KEY (datum_id, uhrzeit_id_plan, bahnhof_id, zug_id)
);

CREATE INDEX idx_fact_bahnhof ON fact_fahrt (bahnhof_id, datum_id);
CREATE INDEX idx_fact_zug ON fact_fahrt (zug_id, datum_id);
CREATE INDEX idx_fact_uhrzeit_ist ON fact_fahrt (uhrzeit_id_ist);
