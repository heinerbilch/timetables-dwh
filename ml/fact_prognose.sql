CREATE TABLE public.fact_prognose (
    datum_id date NOT NULL,
    uhrzeit_id_plan smallint NOT NULL,
    bahnhof_id int NOT NULL,
    zug_id int NOT NULL,
    prognose_verspaetung_min numeric,
    modell_version text,
    erstellt_am timestamp DEFAULT now(),
    PRIMARY KEY (datum_id, uhrzeit_id_plan, bahnhof_id, zug_id, modell_version)
);