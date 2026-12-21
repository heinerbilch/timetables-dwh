-- HINWEIS (sanitized fuer Publikation): Passwort und OLTP-Host sind Platzhalter. Echte Werte lokal per Env-Variable/pgpass, nicht im Repo.
-- Auf der OLTP-Instanz ausführen (als Superuser)

-- 1. Rolle anlegen
CREATE ROLE oltp_readonly WITH LOGIN PASSWORD '<oltp_readonly_password>';

-- 2. Leserechte auf die relevanten Schemas und Tabellen
GRANT USAGE ON SCHEMA public TO oltp_readonly;
GRANT SELECT ON public.zug, public.fahrten, public.bahnhof TO oltp_readonly;

-- 3. Optional, falls künftig Tabellen dazukommen:
ALTER DEFAULT PRIVILEGES IN SCHEMA public
    GRANT SELECT ON TABLES TO oltp_readonly;
