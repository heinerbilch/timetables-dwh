CREATE ROLE role_dm_puenktlichkeit;
GRANT USAGE ON SCHEMA dm_puenktlichkeit TO role_dm_puenktlichkeit;
GRANT SELECT ON ALL TABLES IN SCHEMA dm_puenktlichkeit TO role_dm_puenktlichkeit;
ALTER DEFAULT PRIVILEGES IN SCHEMA dm_puenktlichkeit
    GRANT SELECT ON TABLES TO role_dm_puenktlichkeit;
    
CREATE VIEW dm_puenktlichkeit.ml_features AS
SELECT f.datum_id, d.wochentag, d.ist_wochenende, d.ist_feiertag, d.ferien_flag,
       u.stunde, u.tageszeit, u.ist_randzeit,
       z.zug_typ, b.typ AS bahnhof_typ, b.rang,
       f.verspaetung_abfahrt_min AS label_verspaetung,
       f.ist_ausgefallen
FROM public.fact_fahrt f
JOIN public.dim_datum d ON d.datum_id = f.datum_id
JOIN public.dim_uhrzeit u ON u.uhrzeit_id = f.uhrzeit_id_plan
JOIN public.dim_zug z ON z.zug_id = f.zug_id
JOIN public.dim_bahnhof b ON b.bahnhof_id = f.bahnhof_id
WHERE NOT f.ist_ausgefallen;