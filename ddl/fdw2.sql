-- HINWEIS (sanitized fuer Publikation): Passwort und OLTP-Host sind Platzhalter. Echte Werte lokal per Env-Variable/pgpass, nicht im Repo.
-- Auf der DWH-Instanz
CREATE EXTENSION IF NOT EXISTS postgres_fdw;

CREATE SERVER oltp_server
    FOREIGN DATA WRAPPER postgres_fdw
    OPTIONS (host '<oltp-host>', port '5432', dbname 'timetables');

CREATE USER MAPPING FOR etl_user
    SERVER oltp_server
    OPTIONS (user 'oltp_readonly', password '<oltp_readonly_password>');

-- Externe Tabellen: separates Schema, damit staging und quelle nicht verwechseln
CREATE SCHEMA oltp_fdw;
IMPORT FOREIGN SCHEMA public
    LIMIT TO (zug, fahrten, bahnhof)
    FROM SERVER oltp_server
    INTO oltp_fdw;
